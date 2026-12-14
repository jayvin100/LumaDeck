package main

// #include <stdint.h>
import "C"
import (
	"net/netip"
	"runtime/cgo"
	"unsafe"
)

func main() {}

//export ldwg_open
func ldwg_open(data *C.uchar, n C.size_t, host *C.char, validate C.int) C.uintptr_t {
	if data == nil || n > 16384 {
		return 0
	}
	file := unsafe.Slice((*byte)(unsafe.Pointer(data)), int(n))
	var c config
	var ok bool
	if host == nil {
		c, ok = parseExport(file, netip.Addr{})
	} else {
		ip, err := netip.ParseAddr(C.GoString(host))
		if err != nil {
			return 0
		}
		c, ok = parse(file, ip)
	}
	if !ok {
		if ip, err := netip.ParseAddr(c.host); validate != 0 && err == nil && !publicEndpoint(ip) {
			if carrierShared.Contains(ip) {
				return 3
			}
			return 2
		}
		return 0
	}
	if validate != 0 {
		return 1
	}
	r := open(c)
	if r == nil {
		return 0
	}
	return C.uintptr_t(cgo.NewHandle(r))
}

//export ldwg_step
func ldwg_step(id C.uintptr_t) C.int {
	return C.int(cgo.Handle(id).Value().(*router).step())
}

//export ldwg_close
func ldwg_close(id C.uintptr_t) {
	h := cgo.Handle(id)
	h.Value().(*router).close()
	h.Delete()
}

//export ldwg_cancel_dials
func ldwg_cancel_dials(id C.uintptr_t) {
	r := cgo.Handle(id).Value().(*router)
	if r.family != 0 {
		r.active.cancelDials()
	}
}

//export ldwg_discover
func ldwg_discover(id C.uintptr_t, out *C.char, n C.int, in *C.char, limit C.int) C.int {
	r := cgo.Handle(id).Value().(*router)
	if r.family == 0 || !r.active.console.IsValid() {
		return -1
	}
	return C.int(r.active.discover(unsafe.Slice((*byte)(unsafe.Pointer(out)), int(n)), unsafe.Slice((*byte)(unsafe.Pointer(in)), int(limit))))
}

//export ldwg_dial
func ldwg_dial(id C.uintptr_t, port C.int) C.int {
	r := cgo.Handle(id).Value().(*router)
	if r.family == 0 || !r.active.console.IsValid() {
		return -1
	}
	return C.int(r.active.dial(int(port)))
}
