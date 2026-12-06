package main

import (
	"net"
	"strings"
	"time"

	"github.com/vishvananda/netlink"
)

const localPrefixInterval = 2 * time.Second

type localPrefixes struct {
	static      []pvPrefix
	ifacePrefix string
	exclude     *pvPrefix
	current     map[pvPrefix]bool
}

func maskedPrefix(s string) (pvPrefix, bool) {
	if !strings.Contains(s, "/") {
		s += "/32"
	}
	_, ipnet, err := net.ParseCIDR(s)
	if err != nil {
		return pvPrefix{}, false
	}
	return parsePrefix(ipnet.String())
}

func (l *localPrefixes) desired() (map[pvPrefix]bool, error) {
	out := make(map[pvPrefix]bool, len(l.static))
	for _, p := range l.static {
		out[p] = true
	}
	if l.ifacePrefix != "" {
		links, err := netlink.LinkList()
		if err != nil {
			return nil, err
		}
		match := make(map[int]bool)
		for _, link := range links {
			if strings.HasPrefix(link.Attrs().Name, l.ifacePrefix) {
				match[link.Attrs().Index] = true
			}
		}
		if len(match) > 0 {
			routes, err := netlink.RouteList(nil, netlink.FAMILY_V4)
			if err != nil {
				return nil, err
			}
			for _, rt := range routes {
				if rt.Dst == nil || !match[rt.LinkIndex] {
					continue
				}
				if ones, _ := rt.Dst.Mask.Size(); ones == 0 {
					continue
				}
				if p, ok := maskedPrefix(rt.Dst.String()); ok {
					out[p] = true
				}
			}
		}
	}
	if l.exclude != nil {
		delete(out, *l.exclude)
	}
	return out, nil
}

func (pv *PathVector) syncLocalPrefixes() {
	l := pv.node.localPrefixes
	want, err := l.desired()
	if err != nil {
		pv.node.log.Errorf("advertise: listing local routes: %v", err)
		return
	}
	for p := range want {
		if !l.current[p] {
			pv.AdvertisePrefix(p)
			l.current[p] = true
		}
	}
	for p := range l.current {
		if !want[p] {
			pv.WithdrawPrefix(p)
			delete(l.current, p)
		}
	}
}

func (pv *PathVector) localPrefixLoop() {
	defer pv.wg.Done()
	tick := time.NewTicker(localPrefixInterval)
	defer tick.Stop()
	for {
		pv.syncLocalPrefixes()
		select {
		case <-pv.stopCh:
			return
		case <-tick.C:
		}
	}
}
