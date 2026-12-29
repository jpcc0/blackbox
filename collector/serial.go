package main

import (
	"context"
	"errors"
	"regexp"
	"time"
	"unicode/utf8"
)

func validateSerial(path string, baud int) error {
	if !regexp.MustCompile(`^/dev/tty(USB|ACM|AMA)[0-9]{1,5}$`).MatchString(path) {
		return errors.New("select one /dev/ttyUSB*, /dev/ttyACM* or /dev/ttyAMA* port")
	}
	switch baud {
	case 4800, 9600, 19200, 38400, 57600, 115200, 230400:
		return nil
	default:
		return errors.New("unsupported serial baud rate")
	}
}

const maxLine = 4096

type lineReader struct {
	buf  []byte
	over bool
}

func (r *lineReader) feed(chunk []byte, emit func(sample)) {
	for _, b := range chunk {
		if b == '\n' || b == '\r' {
			switch {
			case r.over:
				emit(sample{Type: "serial", UTC: now(), Error: "line too long"})
			case !utf8.Valid(r.buf):
				emit(sample{Type: "serial", UTC: now(), Error: "invalid UTF-8"})
			case len(r.buf) > 0:
				emit(sample{Type: "serial", UTC: now(), Line: string(r.buf)})
			}
			r.buf = r.buf[:0]
			r.over = false
		} else if len(r.buf) < maxLine {
			r.buf = append(r.buf, b)
		} else {
			r.over = true
		}
	}
}

func readSerial(ctx context.Context, opt options, out chan<- sample) {
	put := func(s sample) bool {
		select {
		case out <- s:
			return true
		case <-ctx.Done():
			return false
		}
	}
	for ctx.Err() == nil {
		err := serialOnce(ctx, opt, func(row sample) {
			if ctx.Err() != nil {
				return
			}
			select {
			case out <- row:
			default:
				put(sample{Type: "serial", UTC: now(), Error: "serial queue full"})
			}
		})
		if err != nil && !put(sample{Type: "serial", UTC: now(), Error: err.Error()}) {
			return
		}
		select {
		case <-ctx.Done():
			return
		case <-time.After(5 * time.Second):
		}
	}
}
