package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/curve25519"
	"golang.org/x/sys/unix"
)

func keys() (secret, public [32]byte) {
	rand.Read(secret[:])
	curve25519.ScalarBaseMult(&public, &secret)
	return
}

func TestRouterImport(t *testing.T) {
	a, _ := keys()
	_, b := keys()
	s := fmt.Sprintf("[Interface]\r\nPrivateKey = %s\r\nAddress = 10.34.56.4/32\r\nDNS = 10.34.56.1\r\n\r\n[Peer]\r\nPublicKey=%s\r\nAllowedIPs = 0.0.0.0/0, ::/0\r\nEndpoint = home.example.org:12345\r\nPersistentKeepalive = 25\r\n", base64.StdEncoding.EncodeToString(a[:]), base64.StdEncoding.EncodeToString(b[:]))
	dest := netip.MustParseAddr("192.168.80.109")
	c, ok := parse([]byte(s), dest)
	if !ok || c.console != dest || c.private != a || c.peer != b {
		t.Fatal("valid router export rejected")
	}
	check, ok := parseExport([]byte(s), netip.Addr{})
	if !ok || check.console.IsValid() || strings.Contains(check.settings(netip.MustParseAddrPort("[::1]:1")), "allowed_ip") {
		t.Fatal("router check must have no inner route")
	}
	conf := c.settings(netip.MustParseAddrPort("127.0.0.1:1111"))
	if strings.Count(conf, "allowed_ip=") != 1 || !strings.Contains(conf, "allowed_ip="+dest.String()+"/32\n") {
		t.Fatal("must restrict to one console")
	}
	for _, bad := range []string{
		s + "[Peer]\n", s + "PostUp=anything\n", s + "Endpoint=other.example.org:80",
		strings.Replace(s, "0.0.0.0/0", "172.16.0.0/16", 1),
		strings.Replace(s, "home.example.org", "127.0.0.1", 1),
		strings.Replace(s, "home.example.org", "100.64.2.2", 1),
		strings.Replace(s, "home.example.org", "10.23.4.5", 1),
		strings.Replace(s, "home.example.org", "bad name", 1),
		strings.Replace(s, "PrivateKey", "Unknown", 1),
		strings.Replace(s, base64.StdEncoding.EncodeToString(a[:]), strings.Repeat("A", 44), 1),
		s + strings.Repeat(" ", 16384),
	} {
		if _, ok := parse([]byte(bad), dest); ok {
			t.Fatal("invalid configuration accepted")
		}
	}
}

func TestEndpointSelection(t *testing.T) {
	var addresses []netip.Addr
	for _, s := range []string{"100.64.1.2", "127.0.0.1", "fd00::1", "10.0.0.1", "::1", "::ffff:100.64.1.2"} {
		addresses = append(addresses, netip.MustParseAddr(s))
	}
	if len(candidates(addresses, 42)) != 0 {
		t.Fatal("ineligible DNS results")
	}
	for _, s := range []string{"192.0.2.1", "::ffff:192.0.2.1", "192.0.2.2", "192.0.2.3", "2001:db8::1", "2001:db8::2"} {
		addresses = append(addresses, netip.MustParseAddr(s))
	}
	want := []netip.AddrPort{
		netip.MustParseAddrPort("192.0.2.1:42"), netip.MustParseAddrPort("[2001:db8::1]:42"),
		netip.MustParseAddrPort("192.0.2.2:42"), netip.MustParseAddrPort("[2001:db8::2]:42"),
	}
	if !slices.Equal(candidates(addresses, 42), want) {
		t.Fatal("unexpected endpoint order, duplicate or limit")
	}
}

// Ephemeral keys and two synthetic peers in this process. Only the encrypted
// outer UDP packets touch localhost. No host routes or real console traffic.
func TestLocalEncryptedPlaybackSockets(t *testing.T) {
	t.Run("IPv4", func(t *testing.T) { encryptedSockets(t, "127.0.0.1", "::1", 4) })
	t.Run("IPv6", func(t *testing.T) { encryptedSockets(t, "::1", "127.0.0.1", 6) })
}

func encryptedSockets(t *testing.T, live, silent string, family int) {
	a, apub := keys()
	b, bpub := keys()
	shared, _ := keys()
	mac := netip.MustParseAddr("10.34.56.4")
	console := netip.MustParseAddr("192.168.80.109")
	loop := netip.MustParseAddr(live)
	// Give the peer an ephemeral port. It learns the other end on handshake.
	server := connect(config{private: b, peer: apub, shared: shared, local: console, console: mac, mtu: 1380}, netip.AddrPortFrom(loop, 1))
	if server == nil {
		t.Fatal("peer setup")
	}
	defer server.close()
	// Only inspect the test peer's generated ephemeral listen port.
	var port uint16
	text, err := server.dev.IpcGet()
	if err != nil {
		t.Fatal("peer port")
	}
	for _, line := range strings.Split(text, "\n") {
		if strings.HasPrefix(line, "listen_port=") {
			fmt.Sscanf(line, "listen_port=%d", &port)
		}
	}
	if port == 0 {
		t.Fatal("missing port")
	}
	blackhole, err := net.ListenUDP("udp", &net.UDPAddr{IP: net.ParseIP(silent)})
	if err != nil {
		t.Fatal("silent endpoint setup")
	}
	defer blackhole.Close()
	cfg := config{private: a, peer: bpub, shared: shared, local: mac, console: console, mtu: 1380}
	working := netip.AddrPortFrom(loop, port)
	check := cfg
	check.console = netip.Addr{}
	probe := &router{cfg: check, pending: []netip.AddrPort{working}}
	defer probe.close()
	for probe.step() == 0 {
		time.Sleep(10 * time.Millisecond)
	}
	if probe.step() != family || probe.active.discovery != nil || probe.active.console.IsValid() {
		t.Fatal("expected a handshake without any console route")
	}
	probe.close()
	// Test only. Bypass the public endpoint filter for both loopback peers.
	r := &router{cfg: cfg, pending: []netip.AddrPort{blackhole.LocalAddr().(*net.UDPAddr).AddrPort(), working}}
	defer r.close()
	if r.step() != 0 || r.active == nil {
		t.Fatal("first attempt should be pending")
	}
	first := r.active
	blackhole.SetReadDeadline(time.Now().Add(time.Second))
	var packet [2048]byte
	if _, _, err = blackhole.ReadFrom(packet[:]); err != nil {
		t.Fatal("no handshake initiation")
	}
	if r.step() != 0 || first != r.active {
		t.Fatal("a successful send must not complete a handshake")
	}
	for r.step() == 0 {
		time.Sleep(10 * time.Millisecond)
	}
	if r.step() != family || first == r.active || first.ctx.Err() == nil || r.active.discovery != nil {
		t.Fatal("router fallback, retirement or discovery isolation failed")
	}
	client := r.active
	if r.step() != family || r.active != client {
		t.Fatal("winner changed")
	}
	// An unrelated peer on the right address must never count as success.
	_, cfg.peer = keys()
	other := &router{cfg: cfg, pending: []netip.AddrPort{working}}
	defer other.close()
	for other.step() == 0 {
		time.Sleep(10 * time.Millisecond)
	}
	if other.step() != -1 || other.active != nil {
		t.Fatal("unexpected authentication")
	}
	if client.dial(443) != -1 {
		t.Fatal("unexpected service")
	}
	for _, port := range []uint16{9302, 9296, 9297} {
		socket, e := server.stack.ListenUDPAddrPort(netip.AddrPortFrom(console, port))
		if e != nil {
			t.Fatal("UDP listen")
		}
		defer socket.Close()
		go func() {
			var buf [8192]byte
			for {
				n, addr, e := socket.ReadFrom(buf[:])
				if e != nil {
					return
				}
				if _, e = socket.WriteTo(buf[:n], addr); e != nil {
					return
				}
			}
		}()
	}
	buf := make([]byte, 4096)
	// Instrumented builds can exceed one probe deadline even on loopback.
	for attempt := 0; ; attempt++ {
		n := client.discover([]byte("probe"), buf)
		if n == 5 && string(buf[:5]) == "probe" {
			break
		}
		if n >= 0 || attempt == 6 {
			t.Fatal("encrypted round trip")
		}
	}
	listener, e := server.stack.ListenTCPAddrPort(netip.AddrPortFrom(console, 9295))
	if e != nil {
		t.Fatal("TCP listen")
	}
	defer listener.Close()
	go func() {
		for {
			conn, e := listener.Accept()
			if e != nil {
				return
			}
			go func(c net.Conn) { defer c.Close(); io.Copy(c, c) }(conn)
		}
	}()
	for i, port := range []int{9295, 9295, 9297, 9296} {
		fd := client.dial(port)
		if fd < 0 {
			t.Fatalf("socket for %d", port)
		}
		f := os.NewFile(uintptr(fd), "test")
		conn, err := net.FileConn(f)
		f.Close()
		if err != nil {
			t.Fatal("socketpair")
		}
		conn.SetDeadline(time.Now().Add(20 * time.Second))
		if i == 1 {
			// Interrupting a pending dial must leave an established
			// control connection available for its final writes.
			client.cancelDials()
		}
		for _, n := range []int{5, 1280, 1333, 1420, 64} {
			data := make([]byte, n)
			rand.Read(data)
			if _, err = conn.Write(data); err != nil {
				t.Fatal("outbound transport")
			}
			var got int
			if port == 9295 {
				got, err = io.ReadFull(conn, buf[:n])
			} else {
				got, err = conn.Read(buf)
			}
			if err != nil || n != got || !bytes.Equal(buf[:n], data) {
				t.Fatalf("roundtrip on %d, expected %d bytes, got %d, %v", port, n, got, err)
			}
		}
		conn.Close()
	}
}

func TestCancelPendingControlDial(t *testing.T) {
	sink, err := net.ListenUDP("udp4", &net.UDPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal("silent peer")
	}
	defer sink.Close()
	a, _ := keys()
	_, b := keys()
	l := connect(config{private: a, peer: b, mtu: 1380, local: netip.MustParseAddr("10.0.0.1"),
		console: netip.MustParseAddr("10.0.0.2")}, sink.LocalAddr().(*net.UDPAddr).AddrPort())
	if l == nil {
		t.Fatal("device setup")
	}
	defer l.close()
	done := make(chan int, 1)
	go func() { done <- l.dial(9295) }()
	sink.SetReadDeadline(time.Now().Add(2 * time.Second))
	var buf [2048]byte
	_, _, err = sink.ReadFrom(buf[:])
	l.cancelDials()
	select {
	case fd := <-done:
		if fd != -1 || err != nil || l.ctx.Err() != nil {
			t.Fatal("dial cancellation failed or stopped active forwarding")
		}
	case <-time.After(time.Second):
		t.Error("pending dial did not stop")
		<-done
	}
}

type packetReader func([]byte) (int, error)

func (f packetReader) Read(p []byte) (int, error) { return f(p) }

func TestFullDatagramQueueRecovers(t *testing.T) {
	pair, err := unix.Socketpair(unix.AF_UNIX, unix.SOCK_DGRAM, 0)
	if err != nil {
		t.Fatal("socket pair")
	}
	defer unix.Close(pair[0])
	f := os.NewFile(uintptr(pair[1]), "test")
	local, err := net.FileConn(f)
	f.Close()
	if err != nil {
		t.Fatal("local socket")
	}
	defer local.Close()
	local.SetWriteDeadline(time.Now().Add(2 * time.Second))
	if unix.SetsockoptInt(pair[0], unix.SOL_SOCKET, unix.SO_RCVBUF, 8192) != nil || unix.SetNonblock(pair[0], true) != nil {
		t.Fatal("receive queue setup")
	}
	var packet [1350]byte
	for {
		_, err := local.Write(packet[:])
		if errors.Is(err, unix.ENOBUFS) {
			break
		}
		if err != nil {
			t.Fatal("expected Darwin queue exhaustion")
		}
	}
	read := 0
	forwardDatagrams(local, packetReader(func(p []byte) (int, error) {
		read++
		switch read {
		case 1:
			return len(packet), nil // still full
		case 2:
			for {
				_, e := unix.Read(pair[0], packet[:])
				if errors.Is(e, unix.EAGAIN) {
					break
				}
				if e != nil {
					t.Fatal("queue drain")
				}
			}
			return copy(p, "after"), nil
		default:
			return 0, io.EOF
		}
	}))
	n, err := unix.Read(pair[0], packet[:])
	if err != nil || n != 5 || string(packet[:5]) != "after" {
		t.Fatal("datagram forwarding stopped after one full queue")
	}
}
