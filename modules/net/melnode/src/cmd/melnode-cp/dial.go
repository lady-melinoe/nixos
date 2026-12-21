package main

import (
	"melnode/dpproto"
	"melnode/kmoddp"
)

func (n *Node) dialDataplane(onPunt func(dpproto.Punt), onLiveness func(dpproto.LivenessEvent)) (dpproto.Datapath, error) {
	if n.dial != nil {
		return n.dial(onPunt, onLiveness)
	}
	return kmoddp.Open(kmoddp.Config{OnPunt: onPunt, OnLiveness: onLiveness, Logf: n.log.Verbosef})
}
