// LumaDeck uses one peer and only the paired console. Never execute wg-quick
// extensions or apply the file's DNS or routes to the user's Mac.
package main

import (
	"encoding/base64"
	"fmt"
	"net"
	"net/netip"
	"strconv"
	"strings"
	"unicode/utf8"

	"golang.org/x/crypto/curve25519"
)

type config struct {
	local, console        netip.Addr
	host                  string
	port                  uint16
	private, peer, shared [32]byte
	mtu                   int
}

func key(s string) (k [32]byte, ok bool) {
	// 44 bytes without padding may decode to 33 bytes. Reject the
	// wrong width before copying into the fixed-length key.
	decoded, err := base64.StdEncoding.Strict().DecodeString(s)
	if err != nil || len(decoded) != len(k) {
		return k, false
	}
	copy(k[:], decoded)
	return k, k != [32]byte{}
}

func parse(data []byte, console netip.Addr) (c config, ok bool) {
	if !console.Is4() || !console.IsPrivate() {
		return
	}
	return parseExport(data, console)
}

// The standalone router check has no registration, console or inner route.
// Saving requires a second validation against the actual paired destination.
func parseExport(data []byte, console netip.Addr) (c config, ok bool) {
	if len(data) == 0 || len(data) > 16384 || !utf8.Valid(data) {
		return
	}
	section := ""
	seen := make(map[string]bool)
	var allowed bool
	c.console, c.mtu = console, 1380
	for _, line := range strings.Split(strings.TrimPrefix(string(data), "\ufeff"), "\n") {
		line, _, _ = strings.Cut(line, "#")
		line = strings.TrimSpace(line)
		if line == "" {
			continue
		}
		if line == "[Interface]" && section == "" {
			section = "i"
			continue
		}
		if line == "[Peer]" && section == "i" {
			section = "p"
			continue
		}
		field, val, found := strings.Cut(line, "=")
		name := section + strings.ToLower(strings.TrimSpace(field))
		val = strings.TrimSpace(val)
		if !found || seen[name] || val == "" || strings.ContainsAny(val, "\x00\r") {
			return
		}
		seen[name] = true
		switch name {
		case "iaddress":
			for _, addr := range strings.Split(val, ",") {
				addr = strings.TrimSpace(addr)
				if !strings.Contains(addr, "/") {
					addr += "/32"
				}
				p, e := netip.ParsePrefix(addr)
				if e != nil {
					return
				}
				if p.Addr().Is4() {
					if c.local.IsValid() || !p.Addr().IsPrivate() || p.Addr() == console {
						return
					}
					c.local = p.Addr()
				}
			}
		case "iprivatekey", "ppublickey", "ppresharedkey":
			if len(val) != 44 {
				return
			}
			k, valid := key(val)
			if !valid {
				return
			}
			switch name {
			case "iprivatekey":
				c.private = k
			case "ppublickey":
				c.peer = k
			default:
				c.shared = k
			}
		case "pallowedips":
			for _, subnet := range strings.Split(val, ",") {
				prefix, e := netip.ParsePrefix(strings.TrimSpace(subnet))
				if e != nil {
					return
				}
				allowed = allowed || prefix.Contains(console) || (!console.IsValid() && prefix.Addr().Is4())
			}
		case "pendpoint":
			host, port, e := net.SplitHostPort(val)
			if e != nil || !validHost(host) {
				if ip, err := netip.ParseAddr(host); err == nil && !publicEndpoint(ip) {
					c.host = host
				}
				return
			}
			number, e := strconv.ParseUint(port, 10, 16)
			if e != nil || number == 0 {
				return
			}
			c.host, c.port = host, uint16(number)
		case "imtu":
			n, e := strconv.Atoi(val)
			if e != nil || n < 1280 || n > 1500 {
				return
			}
			c.mtu = min(n, c.mtu)
		case "idns", "ilistenport", "ppersistentkeepalive":
			// No local listener configuration, DNS change or idle keepalive.
		default:
			return
		}
	}
	if !allowed || !c.local.IsValid() || c.host == "" || !seen["iprivatekey"] || !seen["ppublickey"] {
		return
	}
	public, e := curve25519.X25519(c.private[:], curve25519.Basepoint)
	if e != nil || string(public) == string(c.peer[:]) {
		return
	}
	_, e = curve25519.X25519(c.private[:], c.peer[:])
	return c, e == nil
}

func validHost(s string) bool {
	if ip, err := netip.ParseAddr(s); err == nil {
		return publicEndpoint(ip)
	}
	if len(s) > 253 || !strings.Contains(s, ".") || strings.HasSuffix(strings.ToLower(s), ".local") {
		return false
	}
	for _, label := range strings.Split(s, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return false
		}
		for _, v := range label {
			if !(v >= 'A' && v <= 'Z' || v >= 'a' && v <= 'z' || v >= '0' && v <= '9' || v == '-') {
				return false
			}
		}
	}
	suffix := s[strings.LastIndexByte(s, '.')+1:]
	return strings.ContainsAny(strings.ToLower(suffix), "abcdefghijklmnopqrstuvwxyz")
}

var carrierShared = netip.MustParsePrefix("100.64.0.0/10")

func publicEndpoint(ip netip.Addr) bool {
	return ip.Zone() == "" && !ip.Is4In6() && ip.IsGlobalUnicast() && !ip.IsPrivate() &&
		!carrierShared.Contains(ip) && !netip.MustParsePrefix("0.0.0.0/8").Contains(ip) &&
		!netip.MustParsePrefix("240.0.0.0/4").Contains(ip)
}

func (c config) settings(endpoint netip.AddrPort) string {
	s := fmt.Sprintf("private_key=%x\npublic_key=%x\nendpoint=%s\n", c.private, c.peer, endpoint)
	if c.console.IsValid() {
		s += fmt.Sprintf("allowed_ip=%s/32\n", c.console)
	}
	if c.shared != [32]byte{} {
		s += fmt.Sprintf("preshared_key=%x\n", c.shared)
	}
	return s
}
