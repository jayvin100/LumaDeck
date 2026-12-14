// LumaDeck addition to the pinned wireguard-go device package, 2026-12-14.
// Isolated build copy only. Never serialize the UAPI configuration or keys just
// to inspect one completion bit on a new device.
package device

func (peer *Peer) LumaDeckHandshakeComplete() bool {
	return peer.lastHandshakeNano.Load() != 0
}
