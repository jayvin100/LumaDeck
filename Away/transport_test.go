package main

import (
	"bytes"
	"crypto/rand"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/netip"
	"os"
	"strings"
	"testing"
	"time"

	"golang.org/x/crypto/curve25519"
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

// Ephemeral keys and two synthetic peers in this process. Only the encrypted
// outer UDP packets touch localhost. No host routes or real console traffic.
func TestLocalEncryptedPlaybackSockets(t *testing.T) {
	a, apub := keys()
	b, bpub := keys()
	shared, _ := keys()
	mac := netip.MustParseAddr("10.34.56.4")
	console := netip.MustParseAddr("192.168.80.109")
	loop := netip.MustParseAddr("127.0.0.1")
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
	client := connect(config{private: a, peer: bpub, shared: shared, local: mac, console: console, mtu: 1380}, netip.AddrPortFrom(loop, port))
	if client == nil {
		t.Fatal("client setup")
	}
	defer client.close()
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
	// The app repeats the status probe during handshake. Instrumented
	// builds can exceed one probe deadline even on loopback.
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
	for _, port := range []int{9295, 9295, 9297, 9296} {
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
