package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"os/exec"
	"sort"
	"strings"
	"time"

	"github.com/vishvananda/netlink"
	"golang.org/x/sys/unix"

	"melnode/dpproto"
)

const (
	maxPeerID  = 255
	nftTimeout = 10 * time.Second
)

type peerPolicy struct {
	tableBase uint32
	nftTable  string
	markSet   string
	idMap     string
}

func newPeerPolicy(cfg *Config) *peerPolicy {
	if cfg.PeerTableBase == 0 {
		return nil
	}
	return &peerPolicy{
		tableBase: uint32(cfg.PeerTableBase),
		nftTable:  cfg.NftTable,
		markSet:   cfg.NftPeerMarkSet,
		idMap:     cfg.NftPeerIDMap,
	}
}

func (p *peerPolicy) table(id uint32) uint32 { return p.tableBase + id }

func (p *peerPolicy) owns(table uint32) bool {
	return table >= p.tableBase && table <= p.tableBase+maxPeerID
}

func (p *peerPolicy) nftEnabled() bool { return p.nftTable != "" }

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
	return p.nft(p.addElements([]uint32{id}))
}

func (p *peerPolicy) teardown(id uint32) error {
	var first error
	keep := func(err error) {
		if err != nil && first == nil {
			first = err
		}
	}
	keep(p.dropTable(p.table(id)))
	keep(p.nft(p.destroyElements([]uint32{p.table(id)}, []uint32{id})))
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
	if !p.nftEnabled() {
		return nil
	}
	marks, ids, err := p.nftState()
	if err != nil {
		return err
	}
	var staleMarks, staleIDs, missing []uint32
	for id, mark := range ids {
		if _, ok := want[id]; ok && mark != p.table(id) || !ok && gc {
			staleIDs = append(staleIDs, id)
		}
	}
	if gc {
		for mark := range marks {
			if _, ok := want[mark-p.tableBase]; p.owns(mark) && !ok {
				staleMarks = append(staleMarks, mark)
			}
		}
	}
	for id := range want {
		if !marks[p.table(id)] || ids[id] != p.table(id) {
			missing = append(missing, id)
		}
	}
	if len(staleMarks)+len(staleIDs)+len(missing) == 0 {
		return nil
	}
	return p.nft(p.destroyElements(staleMarks, staleIDs) + p.addElements(missing))
}

func (p *peerPolicy) addElements(ids []uint32) string {
	if !p.nftEnabled() || len(ids) == 0 {
		return ""
	}
	marks := make([]string, 0, len(ids))
	pairs := make([]string, 0, len(ids))
	for _, id := range ids {
		marks = append(marks, fmt.Sprint(p.table(id)))
		pairs = append(pairs, fmt.Sprintf("%d : %d", id, p.table(id)))
	}
	return fmt.Sprintf("add element %s %s { %s }\nadd element %s %s { %s }\n",
		p.nftTable, p.markSet, strings.Join(marks, ", "), p.nftTable, p.idMap, strings.Join(pairs, ", "))
}

func (p *peerPolicy) destroyElements(marks, ids []uint32) string {
	if !p.nftEnabled() {
		return ""
	}
	var b strings.Builder
	for _, id := range ids {
		fmt.Fprintf(&b, "destroy element %s %s { %d }\n", p.nftTable, p.idMap, id)
	}
	for _, mark := range marks {
		fmt.Fprintf(&b, "destroy element %s %s { %d }\n", p.nftTable, p.markSet, mark)
	}
	return b.String()
}

func (p *peerPolicy) nft(script string) error {
	if script == "" {
		return nil
	}
	_, err := runNft([]string{"-f", "-"}, script)
	return err
}

func (p *peerPolicy) nftState() (marks map[uint32]bool, ids map[uint32]uint32, err error) {
	var set, idMap []json.RawMessage
	if set, err = p.nftElems("set", p.markSet); err != nil {
		return nil, nil, err
	}
	if idMap, err = p.nftElems("map", p.idMap); err != nil {
		return nil, nil, err
	}
	marks = make(map[uint32]bool, len(set))
	for _, e := range set {
		var m uint32
		if json.Unmarshal(e, &m) == nil {
			marks[m] = true
		}
	}
	ids = make(map[uint32]uint32, len(idMap))
	for _, e := range idMap {
		var kv []uint32
		if json.Unmarshal(e, &kv) == nil && len(kv) == 2 {
			ids[kv[0]] = kv[1]
		}
	}
	return marks, ids, nil
}

func (p *peerPolicy) nftElems(kind, name string) ([]json.RawMessage, error) {
	args := append([]string{"-j", "list", kind}, strings.Fields(p.nftTable)...)
	out, err := runNft(append(args, name), "")
	if err != nil {
		return nil, err
	}
	var doc struct {
		Nftables []map[string]struct {
			Elem []json.RawMessage `json:"elem"`
		} `json:"nftables"`
	}
	if err := json.Unmarshal(out, &doc); err != nil {
		return nil, fmt.Errorf("nft %s %s: bad JSON: %w", kind, name, err)
	}
	for _, item := range doc.Nftables {
		if obj, ok := item[kind]; ok {
			return obj.Elem, nil
		}
	}
	return nil, nil
}

func runNft(args []string, stdin string) ([]byte, error) {
	ctx, cancel := context.WithTimeout(context.Background(), nftTimeout)
	defer cancel()
	cmd := exec.CommandContext(ctx, "nft", args...)
	cmd.Stdin = strings.NewReader(stdin)
	var stdout, stderr bytes.Buffer
	cmd.Stdout, cmd.Stderr = &stdout, &stderr
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("nft %s: %w: %s", strings.Join(args, " "), err, strings.TrimSpace(stderr.String()))
	}
	return stdout.Bytes(), nil
}

func sortedIDs[V any](m map[uint32]V) []uint32 {
	out := make([]uint32, 0, len(m))
	for id := range m {
		out = append(out, id)
	}
	sort.Slice(out, func(i, j int) bool { return out[i] < out[j] })
	return out
}
