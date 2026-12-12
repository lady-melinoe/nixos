package main

import (
	"fmt"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/google/nftables"
	"github.com/google/nftables/binaryutil"
)

const nftMonitorRetry = time.Second

type nftPlan struct {
	addMarks, delMarks []uint32
	putIDs             map[uint32]uint32
	delIDs             []uint32
}

type nftSets struct {
	table          *nftables.Table
	markSet, idMap string

	mu      sync.Mutex
	conn    *nftables.Conn
	markObj *nftables.Set
	idObj   *nftables.Set
	marks   map[uint32]bool
	ids     map[uint32]uint32
	dirty   atomic.Bool
	watch   sync.Once
}

var nftFamilies = map[string]nftables.TableFamily{
	"inet":   nftables.TableFamilyINet,
	"ip":     nftables.TableFamilyIPv4,
	"ip6":    nftables.TableFamilyIPv6,
	"arp":    nftables.TableFamilyARP,
	"bridge": nftables.TableFamilyBridge,
	"netdev": nftables.TableFamilyNetdev,
}

func newNftSets(table, markSet, idMap string) *nftSets {
	f := strings.Fields(table)
	s := &nftSets{
		table:   &nftables.Table{Family: nftFamilies[f[0]], Name: f[1]},
		markSet: markSet,
		idMap:   idMap,
	}
	s.dirty.Store(true)
	return s
}

func (s *nftSets) monitor() {
	for {
		s.dirty.Store(true)
		if c, err := nftables.New(); err == nil {
			mon := nftables.NewMonitor()
			if events, err := c.AddMonitor(mon); err == nil {
				s.dirty.Store(true)
				for range events {
					s.dirty.Store(true)
				}
			}
			_ = mon.Close()
		}
		s.dirty.Store(true)
		time.Sleep(nftMonitorRetry)
	}
}

func nftKey(v uint32, width uint32) ([]byte, error) {
	switch width {
	case 1:
		return []byte{byte(v)}, nil
	case 4:
		return binaryutil.NativeEndian.PutUint32(v), nil
	}
	return nil, fmt.Errorf("unsupported nft key width %d", width)
}

func nftValue(b []byte) (uint32, bool) {
	switch len(b) {
	case 1:
		return uint32(b[0]), true
	case 4:
		return binaryutil.NativeEndian.Uint32(b), true
	}
	return 0, false
}

func (s *nftSets) sets() (*nftables.Set, *nftables.Set, error) {
	marks, err := s.conn.GetSetByName(s.table, s.markSet)
	if err != nil {
		return nil, nil, fmt.Errorf("nft set %s: %w", s.markSet, err)
	}
	ids, err := s.conn.GetSetByName(s.table, s.idMap)
	if err != nil {
		return nil, nil, fmt.Errorf("nft map %s: %w", s.idMap, err)
	}
	return marks, ids, nil
}

func (s *nftSets) load() error {
	markSet, idMap, err := s.sets()
	if err != nil {
		return err
	}
	markElems, err := s.conn.GetSetElements(markSet)
	if err != nil {
		return fmt.Errorf("nft set %s elements: %w", s.markSet, err)
	}
	idElems, err := s.conn.GetSetElements(idMap)
	if err != nil {
		return fmt.Errorf("nft map %s elements: %w", s.idMap, err)
	}
	s.markObj, s.idObj = markSet, idMap
	s.marks = make(map[uint32]bool, len(markElems))
	for _, e := range markElems {
		if m, ok := nftValue(e.Key); ok {
			s.marks[m] = true
		}
	}
	s.ids = make(map[uint32]uint32, len(idElems))
	for _, e := range idElems {
		id, okID := nftValue(e.Key)
		mark, okMark := nftValue(e.Val)
		if okID && okMark {
			s.ids[id] = mark
		}
	}
	return nil
}

func (s *nftSets) update(reload bool, plan func(marks map[uint32]bool, ids map[uint32]uint32) nftPlan) error {
	s.watch.Do(func() { go s.monitor() })
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.conn == nil {
		c, err := nftables.New(nftables.AsLasting())
		if err != nil {
			return fmt.Errorf("nftables netlink: %w", err)
		}
		s.conn = c
	}
	if reload || s.dirty.Load() || s.marks == nil {
		s.dirty.Store(false)
		if err := s.load(); err != nil {
			s.dirty.Store(true)
			return err
		}
	}
	return s.apply(plan(s.marks, s.ids))
}

func (s *nftSets) apply(p nftPlan) error {
	var delMarks, addMarks, delIDs, addIDs []nftables.SetElement
	var err error
	markSet, idMap := s.markObj, s.idObj
	key := func(v uint32, set *nftables.Set) []byte {
		b, kerr := nftKey(v, set.KeyType.Bytes)
		if kerr != nil && err == nil {
			err = kerr
		}
		return b
	}
	gone := map[uint32]bool{}
	for _, id := range p.delIDs {
		if _, ok := s.ids[id]; ok && !gone[id] {
			gone[id] = true
			delIDs = append(delIDs, nftables.SetElement{Key: key(id, idMap)})
		}
	}
	for id, mark := range p.putIDs {
		if cur, ok := s.ids[id]; ok && !gone[id] {
			if cur == mark {
				continue
			}
			gone[id] = true
			delIDs = append(delIDs, nftables.SetElement{Key: key(id, idMap)})
		}
		addIDs = append(addIDs, nftables.SetElement{Key: key(id, idMap), Val: binaryutil.NativeEndian.PutUint32(mark)})
	}
	for _, m := range p.delMarks {
		if s.marks[m] {
			delMarks = append(delMarks, nftables.SetElement{Key: key(m, markSet)})
		}
	}
	for _, m := range p.addMarks {
		if !s.marks[m] {
			addMarks = append(addMarks, nftables.SetElement{Key: key(m, markSet)})
		}
	}
	if err != nil {
		return err
	}
	if len(delMarks)+len(addMarks)+len(delIDs)+len(addIDs) == 0 {
		return nil
	}
	for _, op := range []struct {
		set   *nftables.Set
		elems []nftables.SetElement
		add   bool
	}{{idMap, delIDs, false}, {markSet, delMarks, false}, {markSet, addMarks, true}, {idMap, addIDs, true}} {
		if len(op.elems) == 0 {
			continue
		}
		if op.add {
			err = s.conn.SetAddElements(op.set, op.elems)
		} else {
			err = s.conn.SetDeleteElements(op.set, op.elems)
		}
		if err != nil {
			s.dirty.Store(true)
			return fmt.Errorf("nft elements: %w", err)
		}
	}
	if err := s.conn.Flush(); err != nil {
		s.dirty.Store(true)
		return fmt.Errorf("nft flush: %w", err)
	}
	for id := range gone {
		delete(s.ids, id)
	}
	for _, m := range p.delMarks {
		delete(s.marks, m)
	}
	for _, m := range p.addMarks {
		s.marks[m] = true
	}
	for id, mark := range p.putIDs {
		s.ids[id] = mark
	}
	return nil
}
