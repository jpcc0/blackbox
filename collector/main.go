// blackbox-pi records local counters and optionally a selected serial line.
// The only transport is stdin/stdout of a user-initiated SSH session.
package main

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"math"
	"os"
	"os/signal"
	"path/filepath"
	"sync"
	"syscall"
	"time"
)

const version = "1.0.0"

type sample struct {
	Type        string             `json:"type"`
	Seq         uint64             `json:"seq"`
	UTC         float64            `json:"utc"`
	Values      map[string]float64 `json:"values"`
	Unavailable []string           `json:"unavailable,omitempty"`
	Line        string             `json:"line,omitempty"`
	Error       string             `json:"error,omitempty"`
}

func now() float64 {
	return float64(time.Now().UnixNano()) / 1e9
}

type options struct {
	dir, serial, root string
	baud              int
	after             uint64
	period            time.Duration
}

func main() {
	ctx, cancel := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer cancel()
	if err := run(ctx, os.Args[1:], os.Stdin, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "blackbox-pi:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string, in io.Reader, out io.Writer) error {
	if len(args) == 0 {
		return errors.New("expected stream, serve, health or version")
	}
	if args[0] == "version" {
		_, err := fmt.Fprintln(out, version)
		return err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return err
	}
	var opt options
	flags := flag.NewFlagSet(args[0], flag.ContinueOnError)
	flags.StringVar(&opt.dir, "state", filepath.Join(home, ".local", "state", "blackbox-pi"), "private spool directory")
	flags.StringVar(&opt.root, "root", "/", "root of local Linux proc/sys files for tests")
	flags.DurationVar(&opt.period, "interval", time.Second, "health sample interval, 100ms to 60s")
	flags.StringVar(&opt.serial, "serial", "", "optional selected /dev/ttyUSB*, ttyACM* or ttyAMA*")
	flags.IntVar(&opt.baud, "baud", 115200, "serial baud rate (8N1)")
	if args[0] == "stream" {
		flags.Uint64Var(&opt.after, "after", 0, "last delivered sequence, 0 for live only")
	}
	if err := flags.Parse(args[1:]); err != nil {
		return err
	}
	if flags.NArg() != 0 || opt.period < 100*time.Millisecond || opt.period > time.Minute {
		return errors.New("invalid arguments or interval")
	}
	if args[0] != "stream" && args[0] != "serve" && args[0] != "health" {
		return errors.New("unknown command")
	}
	if opt.serial != "" {
		if err := validateSerial(opt.serial, opt.baud); err != nil {
			return err
		}
	}
	if err := os.MkdirAll(opt.dir, 0700); err != nil {
		return err
	}
	s, err := openSpool(opt.dir)
	if err != nil {
		return err
	}
	defer s.close()
	switch args[0] {
	case "health":
		last, err := s.last()
		if err != nil {
			return err
		}
		return json.NewEncoder(out).Encode(map[string]any{"version": version, "collector_running": !s.owner, "last_seq": last.Seq, "last_utc": last.UTC})
	case "serve":
		if !s.owner {
			return errors.New("collector already running, stop the active stream first")
		}
		return collect(ctx, opt, s)
	}

	last, err := s.last()
	if err != nil {
		return err
	}
	if opt.after > last.Seq {
		return errors.New("resume cursor exceeds spool history, check host and start a new recording")
	}
	if opt.after == 0 {
		opt.after = last.Seq
	}
	if !s.owner && opt.serial != "" {
		return errors.New("configure serial on the running collector")
	}
	return stream(ctx, opt, s, in, out)
}

// A reader may become the writer when an earlier SSH owner goes away. The
// same lock excludes a user service and other streams from writing twice.
func stream(ctx context.Context, opt options, s *spool, in io.Reader, out io.Writer) error {
	ctx, cancel := context.WithCancel(ctx)
	var worker sync.WaitGroup
	defer func() { cancel(); worker.Wait() }()
	var write sync.Mutex
	send := func(data []byte) error {
		write.Lock()
		defer write.Unlock()
		_, err := out.Write(data)
		return err
	}
	go answerPings(ctx, in, send)
	done := make(chan error, 1)
	start := func() {
		worker.Add(1)
		go func() { defer worker.Done(); done <- collect(ctx, opt, s) }()
	}
	if s.owner {
		start()
	}
	ticker := time.NewTicker(100 * time.Millisecond)
	defer ticker.Stop()
	for {
		rows, err := s.after(opt.after)
		if err != nil {
			return err
		}
		for _, row := range rows {
			if err := send(row.bytes); err != nil {
				return err
			}
			opt.after = row.seq
		}
		if len(rows) == batchSize && ctx.Err() == nil {
			continue
		}
		select {
		case <-ctx.Done():
			return nil
		case err := <-done:
			return err
		case <-ticker.C:
			if !s.owner {
				if err := s.claim(); err != nil {
					return err
				}
				if s.owner {
					start()
				}
			}
		}
	}
}

// EOF on stdin is allowed (e.g. ssh -n). A broken stdout ends the stream.
func answerPings(ctx context.Context, in io.Reader, send func([]byte) error) {
	scanner := bufio.NewScanner(in)
	scanner.Buffer(make([]byte, 256), 1024)
	for scanner.Scan() && ctx.Err() == nil {
		var req struct {
			Ping *float64 `json:"ping"`
		}
		if json.Unmarshal(scanner.Bytes(), &req) != nil || req.Ping == nil || math.Abs(*req.Ping) > 1e12 {
			continue
		}
		b, _ := json.Marshal(map[string]any{"type": "pong", "ping": *req.Ping, "utc": now()})
		if send(append(b, '\n')) != nil {
			return
		}
	}
}

func collect(ctx context.Context, opt options, s *spool) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	last, err := s.last()
	if err != nil {
		return err
	}
	next := last.Seq + 1
	stats := &counters{root: opt.root}
	queue := make(chan sample, 64)
	if opt.serial != "" {
		go readSerial(ctx, opt, queue)
	}
	health := time.NewTicker(opt.period)
	defer health.Stop()
	flush := time.NewTicker(100 * time.Millisecond)
	defer flush.Stop()
	pending := make([]sample, 0, batchSize)
	add := func(row sample) {
		row.Seq = next
		next++
		pending = append(pending, row)
	}
	add(stats.read())
	for {
		select {
		case <-ctx.Done():
			return s.append(pending)
		case <-health.C:
			add(stats.read())
		case row := <-queue:
			add(row)
		case <-flush.C:
			if len(pending) == 0 {
				continue
			}
			if err := s.append(pending); err != nil {
				return err
			}
			pending = pending[:0]
		}
		if len(pending) == batchSize {
			if err := s.append(pending); err != nil {
				return err
			}
			pending = pending[:0]
		}
	}
}
