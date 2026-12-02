package main

import "testing"

func jumboNet(t *testing.T) *pvNet {
	n := newPVNet(t, 1, 2, 3)
	for _, pv := range n.nodes {
		pv.node.mtu.Store(8916)
	}
	for _, k := range [][2]uint32{{1, 2}, {2, 1}, {2, 3}, {3, 2}} {
		n.peer(k[0], k[1]).measuredMTU.Store(8916)
	}
	return n
}

func (n *pvNet) setLinkMTU(owner, nbr, mtu uint32) {
	p := n.peer(owner, nbr)
	p.measuredMTU.Store(mtu)
	n.nodes[owner].OnLinkMTU(p)
	n.drain()
}

func (n *pvNet) pathMTU(node, dest uint32) uint32 {
	pv := n.nodes[node]
	pv.mu.Lock()
	defer pv.mu.Unlock()
	return pv.best[dest].mtu
}

func TestPathMTUIsTheSmallestLink(t *testing.T) {
	n := jumboNet(t)
	n.peer(2, 3).measuredMTU.Store(1416)
	n.peer(3, 2).measuredMTU.Store(1416)
	n.linkUp(1, 2)
	n.linkUp(2, 3)

	if got := n.pathMTU(1, 2); got != 8916 {
		t.Errorf("1 -> 2: mtu %d, want 8916 (one jumbo link)", got)
	}
	if got := n.pathMTU(1, 3); got != 1416 {
		t.Errorf("1 -> 3: mtu %d, want 1416 (2 - 3 is not jumbo)", got)
	}
	if got := n.pathMTU(3, 1); got != 1416 {
		t.Errorf("3 -> 1: mtu %d, want 1416", got)
	}

	n.setLinkMTU(2, 3, 8916)
	n.setLinkMTU(3, 2, 8916)
	if got := n.pathMTU(1, 3); got != 8916 {
		t.Errorf("after 2 - 3 goes jumbo, 1 -> 3: mtu %d, want 8916", got)
	}

	n.setLinkMTU(2, 1, 1400)
	if got := n.pathMTU(3, 1); got != 1400 {
		t.Errorf("after 2's end of 1 - 2 drops to 1400, 3 -> 1: mtu %d, want 1400", got)
	}
}

func TestOneEndCapsTheLink(t *testing.T) {
	n := jumboNet(t)
	n.peer(2, 1).measuredMTU.Store(1416)
	n.linkUp(1, 2)
	n.linkUp(2, 3)

	if got := n.pathMTU(1, 2); got != 1416 {
		t.Errorf("1 -> 2: mtu %d, want 1416 (2's end)", got)
	}
	if got := n.pathMTU(1, 3); got != 1416 {
		t.Errorf("1 -> 3: mtu %d, want 1416 (through 2's end)", got)
	}
	if got := n.pathMTU(2, 1); got != 1416 {
		t.Errorf("2 -> 1: mtu %d, want 1416 (its own end)", got)
	}
	if got := n.pathMTU(3, 2); got != 8916 {
		t.Errorf("3 -> 2: mtu %d, want 8916 (2 - 3 is jumbo)", got)
	}
}

func TestDeviceMTUCapsLinks(t *testing.T) {
	n := jumboNet(t)
	n.nodes[2].node.mtu.Store(1416)
	n.linkUp(1, 2)
	n.linkUp(2, 3)
	if got := n.pathMTU(1, 3); got != 1416 {
		t.Errorf("1 -> 3 through a 1416 device: mtu %d, want 1416", got)
	}
}

func TestKernelRouteCarriesPathMTU(t *testing.T) {
	n := jumboNet(t)
	p := mustPrefix(t, "10.9.0.3/32")
	n.nodes[3].AdvertisePrefix(p)
	n.peer(2, 3).measuredMTU.Store(1416)
	n.peer(3, 2).measuredMTU.Store(1416)
	n.linkUp(1, 2)
	n.linkUp(2, 3)

	h := n.host(1)
	if h.routes[p] != "t-3" || h.routeMTU[p] != 1416 {
		t.Fatalf("route %v: %q mtu %d, want t-3 mtu 1416", p, h.routes[p], h.routeMTU[p])
	}
	n.setLinkMTU(2, 3, 8916)
	n.setLinkMTU(3, 2, 8916)
	if h.routeMTU[p] != 8916 {
		t.Fatalf("route %v: mtu %d after the path went jumbo, want 8916", p, h.routeMTU[p])
	}
}

func TestNeighbourWithoutMTUs(t *testing.T) {
	n := jumboNet(t)
	var sentToOld []pvHeader
	orig := n.nodes[1].sendHook
	n.nodes[1].sendHook = func(p *Link, wire []byte) {
		if p.id == 2 {
			h, _, _, _ := decodePVPacket(wire)
			sentToOld = append(sentToOld, h)
			wire = append([]byte(nil), wire...)
			wire[1] = 0
		}
		orig(p, wire)
	}
	orig2 := n.nodes[2].sendHook
	n.nodes[2].sendHook = func(p *Link, wire []byte) {
		wire = append([]byte(nil), wire...)
		wire[1] = 0
		orig2(p, wire)
	}
	n.linkUp(1, 2)

	for _, h := range sentToOld {
		if h.flags&pvFlagMTUs != 0 {
			t.Fatalf("sent MTUs to a neighbour that never said it reads them: %+v", h)
		}
	}
	if got := n.pathMTU(1, 2); got != defaultMTU {
		t.Errorf("1 -> 2 learned from an old node: mtu %d, want %d", got, defaultMTU)
	}
}

func TestPVCodecCarriesMTU(t *testing.T) {
	a := []pvAnnouncement{{dest: 3, path: []uint32{3, 2}, prefixes: []pvPrefix{{addr: 0x0a000003, len: 32}}, mtu: 8916}}
	h, got, _, ok := decodePVPacket(encodePVPacket(pvHeader{flags: pvFlagMTUs | pvFlagMTUCapable, sendSess: 1}, a, []uint32{7}))
	if !ok || len(got) != 1 || got[0].mtu != 8916 || h.flags != pvFlagMTUs|pvFlagMTUCapable {
		t.Fatalf("round trip with mtu: ok=%v flags=%x %+v", ok, h.flags, got)
	}
	_, got, _, ok = decodePVPacket(encodePVPacket(pvHeader{sendSess: 1}, a, nil))
	if !ok || len(got) != 1 || got[0].mtu != 0 || len(got[0].prefixes) != 1 {
		t.Fatalf("round trip without mtu: ok=%v %+v", ok, got)
	}
}
