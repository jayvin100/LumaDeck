package main

import (
	"context"
	"net"
	"net/netip"
	"time"

	"golang.zx2c4.com/wireguard/device"
)

// Resolve once per connection. Preserve resolver preference within each
// family, but give both families a turn before trying a second address.
func candidates(addresses []netip.Addr, port uint16) []netip.AddrPort {
	var families [2][]netip.AddrPort
	var firstIs4 bool
	for _, ip := range addresses {
		ip = ip.Unmap()
		if !publicEndpoint(ip) {
			continue
		}
		if len(families[0]) == 0 {
			firstIs4 = ip.Is4()
		}
		i := 0
		if ip.Is4() != firstIs4 {
			i = 1
		}
		group := families[i]
		if len(group) < 2 && (len(group) == 0 || group[0].Addr() != ip) {
			families[i] = append(group, netip.AddrPortFrom(ip, port))
		}
	}
	var result []netip.AddrPort
	for i := 0; i < 2; i++ {
		for _, group := range families {
			if i < len(group) {
				result = append(result, group[i])
			}
		}
	}
	return result
}

// Only the serial setup worker advances this search. Never race two devices
// using the same peer identity. A successful device is kept for discovery,
// wake and the entire session. Close after all libchiaki workers have joined.
type router struct {
	cfg      config
	pending  []netip.AddrPort
	active   *link
	deadline time.Time
	family   int
}

func open(c config) *router {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	addresses, err := net.DefaultResolver.LookupNetIP(ctx, "ip", c.host)
	if err != nil {
		return nil
	}
	endpoints := candidates(addresses, c.port)
	if len(endpoints) == 0 {
		return nil
	}
	// Give the first choice in each family one more chance after packet loss.
	retry := endpoints[:1]
	if len(endpoints) > 1 && endpoints[1].Addr().Is4() != endpoints[0].Addr().Is4() {
		retry = endpoints[:2]
	}
	return &router{cfg: c, pending: append(endpoints, retry...)}
}

func (r *router) close() {
	if r.active != nil {
		r.active.close()
		r.active = nil
	}
	r.cfg = config{}
	r.pending = nil
	r.family = 0
}

// No inner traffic. Swift checks cancellation between steps. A local bind
// or a successful UDP send supplies no evidence of a reachable router.
func (r *router) step() int {
	if r.family != 0 {
		return r.family
	}
	if r.active != nil {
		peer := r.active.dev.LookupPeer(device.NoisePublicKey(r.cfg.peer))
		if peer != nil && peer.LumaDeckHandshakeComplete() {
			r.family = 6
			if r.pending[0].Addr().Is4() {
				r.family = 4
			}
			r.cfg = config{}
			r.pending = nil
			return r.family
		}
		if time.Now().Before(r.deadline) {
			return 0
		}
		r.active.close()
		r.active = nil
		r.pending = r.pending[1:]
	}
	for len(r.pending) != 0 {
		l := connect(r.cfg, r.pending[0])
		if l != nil {
			peer := l.dev.LookupPeer(device.NoisePublicKey(r.cfg.peer))
			if peer != nil && peer.SendHandshakeInitiation(false) == nil {
				r.active = l
				r.deadline = time.Now().Add(1500 * time.Millisecond)
				return 0
			}
			l.close()
		}
		r.pending = r.pending[1:]
	}
	return -1
}
