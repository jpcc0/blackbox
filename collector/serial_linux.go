package main

import (
	"context"
	"errors"
	"syscall"
	"time"
	"unsafe"
)

func serialOnce(ctx context.Context, opt options, emit func(sample)) error {
	unavailable := errors.New("serial unavailable")
	speeds := map[int]uint32{4800: syscall.B4800, 9600: syscall.B9600, 19200: syscall.B19200, 38400: syscall.B38400, 57600: syscall.B57600, 115200: syscall.B115200, 230400: syscall.B230400}
	fd, err := syscall.Open(opt.serial, syscall.O_RDONLY|syscall.O_NONBLOCK|syscall.O_NOCTTY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC, 0)
	if err != nil {
		return unavailable
	}
	defer syscall.Close(fd)
	if err := syscall.Flock(fd, syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return unavailable
	}
	ioctl := func(op uintptr, arg *syscall.Termios) bool {
		_, _, err := syscall.Syscall(syscall.SYS_IOCTL, uintptr(fd), op, uintptr(unsafe.Pointer(arg)))
		return err == 0
	}
	var old syscall.Termios
	if !ioctl(syscall.TCGETS, &old) || !ioctl(syscall.TIOCEXCL, nil) {
		return unavailable
	}
	defer ioctl(syscall.TIOCNXCL, nil)
	config := syscall.Termios{Cflag: speeds[opt.baud] | syscall.CLOCAL | syscall.CREAD | syscall.CS8}
	config.Cc[syscall.VMIN] = 1
	if !ioctl(syscall.TCSETS, &config) {
		return unavailable
	}
	defer ioctl(syscall.TCSETS, &old)
	var lines lineReader
	var buf [2048]byte
	for ctx.Err() == nil {
		n, err := syscall.Read(fd, buf[:])
		if err == syscall.EINTR {
			continue
		}
		if err == syscall.EAGAIN {
			time.Sleep(10 * time.Millisecond)
			continue
		}
		if err != nil || n == 0 {
			return errors.New("serial disconnected")
		}
		lines.feed(buf[:n], emit)
	}
	return nil
}
