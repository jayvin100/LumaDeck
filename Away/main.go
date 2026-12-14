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
	if data == nil || n > 16384 || host == nil {
		return 0
	}
	ip, err := netip.ParseAddr(C.GoString(host))
	if err != nil {
		return 0
	}
	c, ok := parse(unsafe.Slice((*byte)(unsafe.Pointer(data)), int(n)), ip)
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
	l := open(c)
	if l == nil {
		return 0
	}
	return C.uintptr_t(cgo.NewHandle(l))
}

//export ldwg_close
func ldwg_close(id C.uintptr_t) {
	h := cgo.Handle(id)
	h.Value().(*link).close()
	h.Delete()
}

//export ldwg_discover
func ldwg_discover(id C.uintptr_t, out *C.char, n C.int, in *C.char, limit C.int) C.int {
	l := cgo.Handle(id).Value().(*link)
	return C.int(l.discover(unsafe.Slice((*byte)(unsafe.Pointer(out)), int(n)), unsafe.Slice((*byte)(unsafe.Pointer(in)), int(limit))))
}

//export ldwg_dial
func ldwg_dial(id C.uintptr_t, port C.int) C.int {
	return C.int(cgo.Handle(id).Value().(*link).dial(int(port)))
}
