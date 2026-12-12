package main

import (
	"errors"
	"fmt"
	"net"
	"sort"

	"github.com/vishvananda/netlink"
	"golang.org/x/sys/unix"

	"melnode/dpproto"
)

const maxPeerID = 255

type peerPolicy struct {
	tableBase uint32
	sets      *nftSets
}

func newPeerPolicy(cfg *Config) *peerPolicy {
	if cfg.PeerTableBase == 0 {
		return nil
	}
	p := &peerPolicy{tableBase: uint32(cfg.PeerTableBase)}
	if cfg.NftTable != "" {
		p.sets = newNftSets(cfg.NftTable, cfg.NftPeerMarkSet, cfg.NftPeerIDMap)
	}
	return p
}

func (p *peerPolicy) table(id uint32) uint32 { return p.tableBase + id }

func (p *peerPolicy) owns(table uint32) bool {
	return table >= p.tableBase && table <= p.tableBase+maxPeerID
}

func (p *peerPolicy) defaultRoute(dev dpproto.DeviceInfo, id, mtu uint32) *netlink.Route {
	return &netlink.Route{
		LinkIndex: int(dev.IfIndex),
		Dst:       &net.IPNet{IP: net.IPv4zero.To4(), Mask: net.CIDRMask(0, 32)},
		Via:       &netlink.Via{AddrFamily: netlink.FAMILY_V6, Addr: net.ParseIP(nodeNexthop(id))},
		Table:     int(p.table(id)),
		Protocol:  routeProtocolMelnode,
		MTU:       int(mtu),
	}
}

func (p *peerPolicy) rule(table uint32) *netlink.Rule {
	r := netlink.NewRule()
	r.Family = netlink.FAMILY_V4
	r.Priority = 0
	r.Mark = table
	r.Table = int(table)
	return r
}

func (p *peerPolicy) setup(dev dpproto.DeviceInfo, id, mtu uint32) error {
	if err := netlink.RouteReplace(p.defaultRoute(dev, id, mtu)); err != nil {
		return fmt.Errorf("default route in table %d: %w", p.table(id), err)
	}
	rules, err := p.ruleTables()
	if err != nil {
		return err
	}
	if !rules[p.table(id)] {
		if err := netlink.RuleAdd(p.rule(p.table(id))); err != nil {
			return fmt.Errorf("rule for table %d: %w", p.table(id), err)
		}
	}
	return p.nftAdd(id)
}

func (p *peerPolicy) teardown(id uint32) error {
	var first error
	keep := func(err error) {
		if err != nil && first == nil {
			first = err
		}
	}
	keep(p.dropTable(p.table(id)))
	keep(p.nftDel(id))
	return first
}

func (p *peerPolicy) dropTable(table uint32) error {
	for {
		if err := netlink.RuleDel(p.rule(table)); err != nil {
			break
		}
	}
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_V4, &netlink.Route{Table: int(table)}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return fmt.Errorf("listing table %d: %w", table, err)
	}
	for i := range routes {
		if err := netlink.RouteDel(&routes[i]); err != nil && !errors.Is(err, unix.ESRCH) {
			return fmt.Errorf("flushing table %d: %w", table, err)
		}
	}
	return nil
}

func (p *peerPolicy) ruleTables() (map[uint32]bool, error) {
	rules, err := netlink.RuleList(netlink.FAMILY_V4)
	if err != nil {
		return nil, fmt.Errorf("listing rules: %w", err)
	}
	out := make(map[uint32]bool)
	for _, r := range rules {
		if r.Table > 0 && uint32(r.Table) == r.Mark && p.owns(r.Mark) {
			out[r.Mark] = true
		}
	}
	return out, nil
}

func (p *peerPolicy) routeCurrent(dev dpproto.DeviceInfo, id, mtu uint32) (bool, error) {
	routes, err := netlink.RouteListFiltered(netlink.FAMILY_V4, &netlink.Route{Table: int(p.table(id))}, netlink.RT_FILTER_TABLE)
	if err != nil {
		return false, err
	}
	want := net.ParseIP(nodeNexthop(id))
	for _, rt := range routes {
		if rt.Dst != nil {
			if ones, _ := rt.Dst.Mask.Size(); ones != 0 {
				continue
			}
		}
		v, ok := rt.Via.(*netlink.Via)
		return ok && v.Addr.Equal(want) && rt.LinkIndex == int(dev.IfIndex) && uint32(rt.MTU) == mtu, nil
	}
	return false, nil
}

func (p *peerPolicy) sync(dev dpproto.DeviceInfo, want map[uint32]uint32, gc bool) error {
	var first error
	keep := func(err error) {
		if err != nil && first == nil {
			first = err
		}
	}
	rules, err := p.ruleTables()
	if err != nil {
		return err
	}
	for _, id := range sortedIDs(want) {
		ok, err := p.routeCurrent(dev, id, want[id])
		if err != nil {
			keep(fmt.Errorf("listing table %d: %w", p.table(id), err))
		} else if !ok {
			keep(netlink.RouteReplace(p.defaultRoute(dev, id, want[id])))
		}
		if !rules[p.table(id)] {
			keep(netlink.RuleAdd(p.rule(p.table(id))))
		}
	}
	if gc {
		for table := range rules {
			if _, ok := want[table-p.tableBase]; !ok {
				keep(p.dropTable(table))
			}
		}
	}
	keep(p.syncNft(want, gc))
	return first
}

func (p *peerPolicy) syncNft(want map[uint32]uint32, gc bool) error {
	if p.sets == nil {
		return nil
	}
	return p.sets.update(gc, func(marks map[uint32]bool, ids map[uint32]uint32) nftPlan {
		plan := nftPlan{putIDs: map[uint32]uint32{}}
		for id := range ids {
			if _, ok := want[id]; !ok && gc {
				plan.delIDs = append(plan.delIDs, id)
			}
		}
		if gc {
			for mark := range marks {
				if _, ok := want[mark-p.tableBase]; p.owns(mark) && !ok {
					plan.delMarks = append(plan.delMarks, mark)
				}
			}
		}
		for id := range want {
			plan.addMarks = append(plan.addMarks, p.table(id))
			plan.putIDs[id] = p.table(id)
		}
		return plan
	})
}

func (p *peerPolicy) nftAdd(id uint32) error {
	if p.sets == nil {
		return nil
	}
	return p.sets.update(false, func(map[uint32]bool, map[uint32]uint32) nftPlan {
		return nftPlan{addMarks: []uint32{p.table(id)}, putIDs: map[uint32]uint32{id: p.table(id)}}
	})
}

func (p *peerPolicy) nftDel(id uint32) error {
	if p.sets == nil {
		return nil
	}
	return p.sets.update(false, func(map[uint32]bool, map[uint32]uint32) nftPlan {
		return nftPlan{delMarks: []uint32{p.table(id)}, delIDs: []uint32{id}}
	})
}

func sortedIDs[V any](m map[uint32]V) []uint32 {
	out := make([]uint32, 0, len(m))
	for id := range m {
		out = append(out, id)
	}
	sort.Slice(out, func(i, j int) bool { return out[i] < out[j] })
	return out
}
