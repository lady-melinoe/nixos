package main

import (
	"fmt"
	"net"
	"os"
	"strings"
)

func sdNotify(state ...string) error {
	path := os.Getenv("NOTIFY_SOCKET")
	if path == "" {
		return nil
	}
	c, err := net.DialUnix("unixgram", nil, &net.UnixAddr{Name: path, Net: "unixgram"})
	if err != nil {
		return fmt.Errorf("sd_notify: %w", err)
	}
	defer c.Close()
	if _, err := c.Write([]byte(strings.Join(state, "\n"))); err != nil {
		return fmt.Errorf("sd_notify: %w", err)
	}
	return nil
}

func (n *Node) notify(state ...string) {
	if err := sdNotify(state...); err != nil {
		n.log.Errorf("%v", err)
	}
}

func (r *Router) announceDevice() {
	r.hostMu.Lock()
	dev := r.dev
	r.hostMu.Unlock()
	if r.announced == dev.IfIndex {
		return
	}
	status := fmt.Sprintf("STATUS=%s is set up", dev.Name)
	if r.identityPrefix != nil {
		status += fmt.Sprintf(" with %v", *r.identityPrefix)
	}
	if err := sdNotify("READY=1", status); err != nil {
		r.node.log.Errorf("%v (will retry)", err)
		return
	}
	r.announced = dev.IfIndex
}
