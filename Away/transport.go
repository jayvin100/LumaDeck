// An in-process, console-only WireGuard network. No OS tunnel, external
// service, loopback listener, routing change or generic proxy.
package main

import (
	"context"
	"errors"
	"io"
	"net"
	"net/netip"
	"os"
	"sync"
	"time"

	"golang.org/x/sys/unix"
	"golang.zx2c4.com/wireguard/conn"
	"golang.zx2c4.com/wireguard/device"
	"golang.zx2c4.com/wireguard/tun/netstack"
)

type link struct {
	dev         *device.Device
	stack       *netstack.Net
	console     netip.Addr
	ctx         context.Context
	cancel      context.CancelFunc
	dials       context.Context
	cancelDials context.CancelFunc
	workers     sync.WaitGroup
	discovery   net.Conn // serial setup worker, never used during playback
}

func connect(c config, endpoint netip.AddrPort) *link {
	tun, stack, err := netstack.CreateNetTUN([]netip.Addr{c.local}, nil, c.mtu)
	if err != nil {
		return nil
	}
	dev := device.NewDevice(tun, conn.NewDefaultBind(), device.NewLogger(device.LogLevelSilent, ""))
	if dev.IpcSet(c.settings(endpoint)) != nil || dev.Up() != nil {
		dev.Close()
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	dials, cancelDials := context.WithCancel(ctx)
	return &link{dev: dev, stack: stack, console: c.console, ctx: ctx, cancel: cancel,
		dials: dials, cancelDials: cancelDials}
}

// The C owner has joined all session workers before calling close.
func (l *link) close() {
	l.cancel()
	if l.discovery != nil {
		l.discovery.Close()
	}
	l.workers.Wait()
	l.dev.Close()
}

func (l *link) discover(out, in []byte) int {
	if l.discovery == nil {
		udp, err := l.stack.DialUDPAddrPort(netip.AddrPort{}, netip.AddrPortFrom(l.console, 9302))
		if err != nil {
			return -1
		}
		l.discovery = udp
	}
	d := l.discovery
	d.SetDeadline(time.Now().Add(850 * time.Millisecond))
	if _, err := d.Write(out); err != nil {
		return -1
	}
	if len(in) == 0 {
		return 0
	}
	n, err := d.Read(in)
	if err != nil {
		return -1
	}
	return n
}

// Every socket pair is private to the process. Stream writes are forwarded
// in order. Each datagram is read and written exactly once, with its boundary.
func (l *link) dial(port int) int {
	dest := netip.AddrPortFrom(l.console, uint16(port))
	kind := unix.SOCK_DGRAM
	var remote net.Conn
	var err error
	switch port {
	case 9295:
		kind = unix.SOCK_STREAM
		ctx, cancel := context.WithTimeout(l.dials, 4*time.Second)
		defer cancel()
		remote, err = l.stack.DialContextTCPAddrPort(ctx, dest)
	case 9296, 9297:
		remote, err = l.stack.DialUDPAddrPort(netip.AddrPort{}, dest)
	default:
		return -1
	}
	if err != nil {
		return -1
	}
	pair, err := unix.Socketpair(unix.AF_UNIX, kind, 0)
	if err != nil {
		remote.Close()
		return -1
	}
	for _, fd := range pair {
		unix.CloseOnExec(fd)
		if kind == unix.SOCK_DGRAM {
			// Allow a receive burst at the libchiaki end, independent of
			// the advertised window. Keep the input direction unchanged.
			if fd != pair[0] || unix.SetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_RCVBUF, 2*1024*1024) != nil {
				_ = unix.SetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_RCVBUF, 256*1024)
			}
			_ = unix.SetsockoptInt(fd, unix.SOL_SOCKET, unix.SO_SNDBUF, 8192)
		}
	}
	f := os.NewFile(uintptr(pair[1]), "remote-play")
	local, err := net.FileConn(f)
	f.Close()
	if err != nil {
		unix.Close(pair[0])
		remote.Close()
		return -1
	}
	var once sync.Once
	stop := func() { once.Do(func() { local.Close(); remote.Close() }) }
	done := context.AfterFunc(l.ctx, stop)
	l.workers.Add(2)
	pump := func(dst, src net.Conn) {
		defer l.workers.Done()
		defer stop()
		defer done()
		if kind == unix.SOCK_STREAM {
			_, _ = io.Copy(dst, src)
			return
		}
		forwardDatagrams(dst, src)
	}
	go pump(local, remote)
	go pump(remote, local)
	return pair[0]
}

func forwardDatagrams(dst io.Writer, src io.Reader) {
	buf := make([]byte, 65536)
	for {
		n, err := src.Read(buf)
		if err != nil || n == 0 {
			return
		}
		written, err := dst.Write(buf[:n])
		// Darwin reports a full Unix datagram queue as ENOBUFS. Discard
		// only that datagram. Never retry stale input or split a packet.
		if errors.Is(err, unix.ENOBUFS) {
			continue
		}
		if err != nil || written != n {
			return
		}
	}
}
