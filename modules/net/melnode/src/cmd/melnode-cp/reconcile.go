package main

import (
	"errors"
	"fmt"
	"net"
	"sort"
	"sync"
	"sync/atomic"
	"time"

	"github.com/vishvananda/netlink"

	"melnode/dpproto"
)

const (
	reconcileInterval   = 30 * time.Second
	reconcileBackoffMin = time.Second
	reconcileBackoffMax = 30 * time.Second

	rtTableMain = 254
)

// hostOps is what the router does to the host: the device, the data plane's routes and the
// kernel's.
type hostOps interface {
	Ready() bool
	EnsureDevice() error
	Peers() ([]uint32, error)
	// PeerNexthop is the link-local address routes to a node go via.
	PeerNexthop(peerID uint32) (string, bool)
	EnsurePeer(peerID, mtu uint32) error
	DestroyPeer(peerID uint32)
	SyncPeers(mtus map[uint32]uint32, gc bool) error
	ProgramRoutes(routes map[uint32]uint32) error
	ListRoutes() (map[pvPrefix]kernelRoute, error)
	ReplaceRoute(p pvPrefix, r kernelRoute) error
	DelRoute(p pvPrefix) error
}

type prefixTarget struct {
	owner uint32
	mtu   uint32
}

type kernelRoute struct {
	nexthop string
	mtu     uint32
}

const attachHold = 10 * time.Second

type reconcilerState struct {
	host            hostOps
	desiredPrefixes func() map[pvPrefix]prefixTarget
	kickCh          chan struct{}
	reconMu         sync.Mutex
	holdUntil       atomic.Int64
	peerErr         map[uint32]string // why each node last failed to set up, under reconMu
	deviceErr       string            // why the device last failed to set up, under reconMu
}

func (s *reconcilerState) holding() bool { return time.Now().UnixNano() < s.holdUntil.Load() }

func (r *Router) startHold() {
	r.holdUntil.Store(time.Now().Add(attachHold).UnixNano())
	time.AfterFunc(attachHold+50*time.Millisecond, r.Kick)
}

func (s *reconcilerState) init(r *Router) {
	s.host = &realHost{r: r}
	s.kickCh = make(chan struct{}, 1)
	s.peerErr = make(map[uint32]string)
}

func (r *Router) Kick() {
	select {
	case r.kickCh <- struct{}{}:
	default:
	}
}

func (r *Router) SetRoutes(routes map[uint32]uint32) {
	r.mu.Lock()
	old := r.routeTable
	r.routeTable = routes
	r.mu.Unlock()

	for dst, nh := range routes {
		if o, had := old[dst]; !had {
			r.node.log.Verbosef("router: new route to peerid %d via nhid %d", dst, nh)
		} else if o != nh {
			r.node.log.Verbosef("router: route to peerid %d updated, now via nhid %d", dst, nh)
		}
	}
	for dst := range old {
		if _, still := routes[dst]; !still {
			r.node.log.Verbosef("router: route to peerid %d withdrawn", dst)
		}
	}
	r.Kick()
}

func (r *Router) StartReconciler(stop <-chan struct{}, wg *sync.WaitGroup) {
	wg.Add(1)
	go func() {
		defer wg.Done()
		tick := time.NewTicker(reconcileInterval)
		defer tick.Stop()
		backoff := reconcileBackoffMin
		var retry <-chan time.Time
		r.Kick()
		for {
			select {
			case <-stop:
				return
			case <-r.kickCh:
			case <-tick.C:
			case <-retry:
			}
			retry = nil
			if r.reconcileOnce() {
				retry = time.After(backoff)
				if backoff *= 2; backoff > reconcileBackoffMax {
					backoff = reconcileBackoffMax
				}
			} else {
				backoff = reconcileBackoffMin
			}
		}
	}()
}

func (r *Router) reconcileOnce() (retry bool) {
	r.reconMu.Lock()
	defer r.reconMu.Unlock()
	h := r.host
	if !h.Ready() {
		return false
	}

	r.mu.RLock()
	wantDests := make([]uint32, 0, len(r.routeTable))
	inTable := make(map[uint32]bool, len(r.routeTable))
	for d := range r.routeTable {
		wantDests = append(wantDests, d)
		inTable[d] = true
	}
	r.mu.RUnlock()
	sort.Slice(wantDests, func(i, j int) bool { return wantDests[i] < wantDests[j] })

	if err := h.EnsureDevice(); err != nil {
		if msg := err.Error(); r.deviceErr != msg {
			r.deviceErr = msg
			r.node.log.Errorf("router: setting up the device (will retry): %v", err)
		}
		retry = true
	} else {
		r.deviceErr = ""
	}

	havePeer := make(map[uint32]bool)
	peers, err := h.Peers()
	if err != nil {
		r.node.log.Errorf("router: listing the nodes set up (will retry): %v", err)
		return true
	}
	for _, id := range peers {
		havePeer[id] = true
	}
	var mtus map[uint32]uint32
	if r.peerMTUs != nil {
		mtus = r.peerMTUs()
	}
	for _, d := range wantDests {
		if err := h.EnsurePeer(d, mtus[d]); err != nil {
			// Retried with a growing backoff; a cause that keeps failing is logged once.
			if msg := err.Error(); r.peerErr[d] != msg {
				r.peerErr[d] = msg
				r.node.log.Errorf("router: can't set up peerid %d (will retry): %v", d, err)
			}
			retry = true
		} else if _, failed := r.peerErr[d]; failed {
			delete(r.peerErr, d)
			r.node.log.Verbosef("router: peerid %d is set up now", d)
		}
	}

	r.mu.RLock()
	routes := make(map[uint32]uint32, len(r.routeTable))
	for d, nh := range r.routeTable {
		routes[d] = nh
	}
	r.mu.RUnlock()
	hold := r.holding()
	if err := h.ProgramRoutes(routes); err != nil {
		r.node.log.Errorf("router: programming data plane routes (will retry): %v", err)
		retry = true
	}

	for id := range havePeer {
		if !inTable[id] {
			h.DestroyPeer(id)
		}
	}
	if err := h.SyncPeers(mtus, !hold); err != nil {
		r.node.log.Errorf("router: healing per-node policy routing (will retry): %v", err)
		retry = true
	}

	var want map[pvPrefix]prefixTarget
	if r.desiredPrefixes != nil {
		want = r.desiredPrefixes()
	}
	have, err := h.ListRoutes()
	if err != nil {
		r.node.log.Errorf("router: listing kernel routes (will retry): %v", err)
		return true
	}
	for p, t := range want {
		owner := t.owner
		if owner == r.localID {
			if _, ok := have[p]; ok {
				if err := h.DelRoute(p); err != nil {
					r.node.log.Errorf("router: removing stale kernel route %v: %v", p, err)
					retry = true
				} else {
					r.node.log.Verbosef("router: removed stale kernel route for %v (now locally owned)", p)
				}
			}
			continue
		}
		name, ok := h.PeerNexthop(owner)
		if !ok {
			retry = true
			continue
		}
		kr := kernelRoute{nexthop: name, mtu: t.mtu}
		if have[p] == kr {
			continue
		}
		if err := h.ReplaceRoute(p, kr); err != nil {
			r.node.log.Errorf("router: failed to install kernel route %v via peerid %d (%s, mtu %d): %v", p, owner, name, t.mtu, err)
			retry = true
			continue
		}
		r.node.log.Verbosef("router: kernel route %v -> peerid %d (via %s, mtu %d)", p, owner, name, t.mtu)
	}
	for p := range have {
		if _, ok := want[p]; ok || hold {
			continue
		}
		if err := h.DelRoute(p); err != nil {
			r.node.log.Errorf("router: removing kernel route %v: %v", p, err)
			retry = true
		} else {
			r.node.log.Verbosef("router: kernel route for %v removed (no longer owned)", p)
		}
	}
	return retry
}

var errNoDataplane = errors.New("no data plane attached")

type realHost struct{ r *Router }

func (h *realHost) client() (dpproto.Datapath, error) {
	if cl := h.r.node.dp(); cl != nil {
		return cl, nil
	}
	return nil, errNoDataplane
}

func (h *realHost) Ready() bool { return h.r.node.dp() != nil }

func (h *realHost) EnsureDevice() error {
	cl, err := h.client()
	if err != nil {
		return err
	}
	dev, err := cl.Device()
	if err != nil {
		return err
	}
	h.r.hostMu.Lock()
	h.r.dev = dev
	done := h.r.devConfigured == dev.IfIndex
	h.r.hostMu.Unlock()
	if done {
		return nil
	}
	if err := h.r.configureDevice(dev); err != nil {
		return err
	}
	h.r.hostMu.Lock()
	h.r.devConfigured = dev.IfIndex
	h.r.hostMu.Unlock()
	return nil
}

func (h *realHost) device() (dpproto.DeviceInfo, error) {
	h.r.hostMu.Lock()
	defer h.r.hostMu.Unlock()
	if h.r.dev.IfIndex == 0 {
		return dpproto.DeviceInfo{}, errors.New("the device is not set up yet")
	}
	return h.r.dev, nil
}

// Peers lists the nodes set up on the device.
func (h *realHost) Peers() ([]uint32, error) {
	h.r.hostMu.Lock()
	defer h.r.hostMu.Unlock()
	nexthops := make(map[uint32]string, len(h.r.setUp))
	ids := make([]uint32, 0, len(h.r.setUp))
	for id := range h.r.setUp {
		nexthops[id] = nodeNexthop(id)
		ids = append(ids, id)
	}
	h.r.nexthops = nexthops
	return ids, nil
}

func (h *realHost) PeerNexthop(peerID uint32) (string, bool) {
	h.r.hostMu.Lock()
	defer h.r.hostMu.Unlock()
	n, ok := h.r.nexthops[peerID]
	return n, ok
}

func (h *realHost) EnsurePeer(peerID, mtu uint32) error {
	h.r.hostMu.Lock()
	_, exists := h.r.nexthops[peerID]
	ready := exists && h.r.setUp[peerID]
	h.r.hostMu.Unlock()
	if ready {
		return nil
	}
	dev, err := h.device()
	if err != nil {
		return err
	}
	gw := nodeNexthop(peerID)
	h.r.hostMu.Lock()
	h.r.nexthops[peerID] = gw
	h.r.hostMu.Unlock()

	if p := h.r.policy; p != nil {
		if err := p.setup(dev, peerID, mtu); err != nil {
			return fmt.Errorf("setting up node %d: %w", peerID, err)
		}
		h.r.node.log.Verbosef("router: set up peerid %d (via %s, table/mark %d)", peerID, gw, p.table(peerID))
	}
	h.r.hostMu.Lock()
	h.r.setUp[peerID] = true
	h.r.hostMu.Unlock()
	return nil
}

func (h *realHost) DestroyPeer(peerID uint32) {
	h.r.hostMu.Lock()
	_, had := h.r.nexthops[peerID]
	delete(h.r.nexthops, peerID)
	delete(h.r.setUp, peerID)
	h.r.hostMu.Unlock()

	if had {
		h.r.teardownPeer(peerID)
	}
}

func (h *realHost) SyncPeers(mtus map[uint32]uint32, gc bool) error {
	if h.r.policy == nil {
		return nil
	}
	dev, err := h.device()
	if err != nil {
		return err
	}
	h.r.hostMu.Lock()
	want := make(map[uint32]uint32, len(h.r.setUp))
	for id := range h.r.setUp {
		want[id] = mtus[id]
	}
	h.r.hostMu.Unlock()
	return h.r.policy.sync(dev, want, gc)
}

func (h *realHost) ProgramRoutes(want map[uint32]uint32) error {
	cl, err := h.client()
	if err != nil {
		return err
	}
	have, err := cl.RouteList()
	if err != nil {
		return err
	}
	cur := make(map[uint32]uint32, len(have))
	for _, rt := range have {
		cur[rt.Dst] = rt.NextHop
	}
	if len(cur) == len(want) {
		same := true
		for d, nh := range want {
			if old, ok := cur[d]; !ok || old != nh {
				same = false
				break
			}
		}
		if same {
			return nil
		}
	}
	routes := make([]dpproto.Route, 0, len(want))
	for d, nh := range want {
		routes = append(routes, dpproto.Route{Dst: d, NextHop: nh})
	}
	sort.Slice(routes, func(i, j int) bool { return routes[i].Dst < routes[j].Dst })
	return cl.RouteSet(routes)
}

func (h *realHost) ListRoutes() (map[pvPrefix]kernelRoute, error) {
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_V4,
		&netlink.Route{Protocol: routeProtocolMelnode, Table: rtTableMain},
		netlink.RT_FILTER_PROTOCOL|netlink.RT_FILTER_TABLE)
	if err != nil {
		return nil, err
	}
	out := make(map[pvPrefix]kernelRoute, len(routes))
	for _, rt := range routes {
		if rt.Dst == nil || rt.Priority != routePriorityMelnode {
			continue
		}
		p, ok := parsePrefix(rt.Dst.String())
		if !ok {
			continue
		}
		v, ok := rt.Via.(*netlink.Via)
		if !ok || v.AddrFamily != netlink.FAMILY_V6 {
			continue
		}
		out[p] = kernelRoute{nexthop: v.Addr.String(), mtu: uint32(rt.MTU)}
	}
	return out, nil
}

func (h *realHost) ReplaceRoute(p pvPrefix, r kernelRoute) error {
	dev, err := h.device()
	if err != nil {
		return err
	}
	gw := net.ParseIP(r.nexthop)
	if gw == nil || gw.To4() != nil {
		return fmt.Errorf("bad next hop %q", r.nexthop)
	}
	return netlink.RouteReplace(&netlink.Route{
		LinkIndex: int(dev.IfIndex),
		Dst:       p.ipNet(),
		Via:       &netlink.Via{AddrFamily: netlink.FAMILY_V6, Addr: gw},
		Protocol:  routeProtocolMelnode,
		Priority:  routePriorityMelnode,
		MTU:       int(r.mtu),
	})
}

func (h *realHost) DelRoute(p pvPrefix) error {
	return netlink.RouteDel(&netlink.Route{Dst: p.ipNet(), Protocol: routeProtocolMelnode, Priority: routePriorityMelnode})
}
