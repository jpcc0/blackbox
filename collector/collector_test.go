package main

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"
)

func write(t *testing.T, root, name, contents string) {
	t.Helper()
	path := filepath.Join(root, name)
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(path, []byte(contents), 0600); err != nil {
		t.Fatal(err)
	}
}

func fixture(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	write(t, dir, "proc/stat", "cpu  5 10 15 20 5 30 10 5 10 10\n")
	write(t, dir, "proc/meminfo", "MemAvailable:   500 kB\nMemTotal:  2000 kB\n")
	write(t, dir, "proc/uptime", "120.87 221\n")
	write(t, dir, "proc/net/dev", "lo: 25 0 0 0 0 0 0 0 26\neth0: 206 0 0 0 0 0 0 0 22\n")
	write(t, dir, "proc/diskstats", "179 0 mmcblk0 0 0 15 0 0 0 42 0 0 0 0\n179 0 mmcblk0p1 0 0 15 0 0 0 42 0 0 0 0\n")
	write(t, dir, "sys/block/mmcblk0/diskseq", "1")
	write(t, dir, "sys/class/thermal/thermal_zone0/temp", "43125")
	write(t, dir, "sys/class/thermal/thermal_zone1/temp", "38500")
	return dir
}

func TestCounters(t *testing.T) {
	c := counters{root: fixture(t)}
	a := c.read()
	if !slices.Equal(a.Unavailable, []string{"cpu"}) {
		t.Fatal(a)
	}
	write(t, c.root, "proc/stat", "cpu  30 10 15 95 5 30 10 5 10 10\n")
	b := c.read()
	want := map[string]float64{"cpu": 25, "memory": 75, "uptime": 120.87, "rx": 206, "tx": 22, "disk_read": 15 * 512, "disk_write": 42 * 512, "temperature": 43.125, "thermal_0": 43.125, "thermal_1": 38.5}
	if !reflect.DeepEqual(b.Values, want) || len(b.Unavailable) > 0 {
		t.Fatal(b)
	}
	c.root = t.TempDir()
	if v := c.read(); len(v.Values) != 0 || len(v.Unavailable) != 8 {
		t.Fatal(v)
	}
}

func TestSerial(t *testing.T) {
	for _, path := range []string{"/dev/random", "/dev/ttyUSB1/../../etc", "/dev/ttyUSB0;whoami"} {
		if validateSerial(path, 9600) == nil {
			t.Fatal("unsafe path accepted")
		}
	}
	if validateSerial("/dev/ttyACM0", 115200) != nil || validateSerial("/dev/ttyUSB0", 12) == nil {
		t.Fatal("serial validation")
	}
	var lines lineReader
	var rows []sample
	emit := func(s sample) { rows = append(rows, s) }
	lines.feed([]byte("1,2"), emit)
	lines.feed([]byte(",3\r\n"+strings.Repeat("x", maxLine+1)+"\nnext\n\xff\n"), emit)
	if len(rows) != 4 || rows[0].Line != "1,2,3" || rows[1].Error != "line too long" || rows[2].Line != "next" || rows[3].Error != "invalid UTF-8" {
		t.Fatal(rows)
	}
}

func TestSpool(t *testing.T) {
	dir := t.TempDir()
	s, err := openSpool(dir)
	if err != nil {
		t.Fatal(err)
	}
	reader, err := openSpool(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer reader.close()
	if !s.owner || reader.owner || reader.append([]sample{{Seq: 1}}) == nil {
		t.Fatal("writer exclusion")
	}
	rows := make([]sample, segments*recordsPerSegment+3)
	for i := range rows {
		rows[i] = sample{Type: "sample", Seq: uint64(i + 1), UTC: 123.5}
	}
	if err := s.append(rows); err != nil {
		t.Fatal(err)
	}
	files, err := reader.files()
	if err != nil || len(files) != segments {
		t.Fatal(files, err)
	}
	block, err := reader.after(1)
	if err != nil || len(block) != batchSize || block[0].seq != recordsPerSegment+1 {
		t.Fatal("retention", err)
	}
	end := uint64(len(rows))
	block, err = reader.after(end - 5)
	if err != nil || len(block) != 5 || block[4].seq != end {
		t.Fatal("replay", err)
	}
	s.close()
	// Simulate a crash between writes, then reopen under a new writer.
	path := s.name(segmentOf(end))
	f, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0600)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.WriteString(f, `{"seq":`); err != nil {
		t.Fatal(err)
	}
	f.Close()
	if err := reader.claim(); err != nil || !reader.owner {
		t.Fatal("writer failover", err)
	}
	if last, err := reader.last(); err != nil || last.Seq != end {
		t.Fatal(last, err)
	}
	if err := reader.append([]sample{{Type: "sample", Seq: end + 1}}); err != nil {
		t.Fatal(err)
	}
	if block, err := reader.after(end); err != nil || len(block) != 1 || block[0].seq != end+1 {
		t.Fatal("resume", err)
	}
	if err := os.WriteFile(path, []byte("{broken}\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := reader.last(); err == nil {
		t.Fatal("complete corrupt record ignored")
	}
}

// Launch the same CLI code in separate OS processes, including real stdin
// and stdout framing and a forced termination with a live spool.
func TestChild(t *testing.T) {
	if os.Getenv("BLACKBOX_TEST_CHILD") != "1" {
		t.Skip("child process helper")
	}
	args := os.Args[slices.Index(os.Args, "--")+1:]
	if err := run(context.Background(), args, os.Stdin, os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
	os.Exit(0)
}

func TestCLI(t *testing.T) {
	root, dir := fixture(t), t.TempDir()
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()
	child := func(mode string, args ...string) *exec.Cmd {
		command := []string{"-test.run=^TestChild$", "--", mode, "--state", dir, "--root", root, "--interval", "100ms"}
		cmd := exec.CommandContext(ctx, os.Args[0], append(command, args...)...)
		cmd.Env = append(os.Environ(), "BLACKBOX_TEST_CHILD=1")
		cmd.Stderr = os.Stderr
		return cmd
	}
	start := func(mode string, args ...string) (*bufio.Scanner, func()) {
		cmd := child(mode, args...)
		cmd.Stdin = strings.NewReader("not json\n{\"ping\":42.5}\n")
		stdout, err := cmd.StdoutPipe()
		if err != nil {
			t.Fatal(err)
		}
		if err := cmd.Start(); err != nil {
			t.Fatal(err)
		}
		stop := func() { cmd.Process.Kill(); cmd.Wait() }
		return bufio.NewScanner(stdout), stop
	}
	read := func(scanner *bufio.Scanner) sample {
		t.Helper()
		for scanner.Scan() {
			var row sample
			if err := json.Unmarshal(scanner.Bytes(), &row); err != nil {
				t.Fatal(err)
			}
			if row.Type == "sample" {
				return row
			}
		}
		t.Fatalf("no row: %v", scanner.Err())
		return sample{}
	}
	scan, stop := start("stream")
	if !scan.Scan() || !bytes.Contains(scan.Bytes(), []byte(`"ping":42.5`)) || !bytes.Contains(scan.Bytes(), []byte(`"type":"pong"`)) {
		t.Fatal("timing exchange")
	}
	first := read(scan)
	if first.Seq != 1 || first.Values["temperature"] != 43.125 || first.UTC <= 0 {
		t.Fatal(first)
	}
	stop()
	_, endService := start("serve")
	defer endService()
	var status struct {
		Running bool   `json:"collector_running"`
		Seq     uint64 `json:"last_seq"`
	}
	for status.Seq < 5 {
		time.Sleep(100 * time.Millisecond)
		raw, err := child("health").Output()
		if err != nil || json.Unmarshal(raw, &status) != nil {
			t.Fatal(err, string(raw))
		}
	}
	if !status.Running {
		t.Fatal(status)
	}
	scan, stop = start("stream", "--after", "1")
	defer stop()
	for seq := uint64(2); seq <= status.Seq+1; seq++ {
		if s := read(scan); s.Seq != seq {
			t.Fatalf("wanted %d, got %d", seq, s.Seq)
		}
	}
	scan, stop = start("stream", "--after", "0")
	defer stop()
	if s := read(scan); s.Seq <= status.Seq {
		t.Fatal("old sample in new session")
	}
	if err := run(ctx, []string{"stream", "--state", dir, "--after", "999999"}, bytes.NewReader(nil), io.Discard); err == nil {
		t.Fatal("accepted future cursor")
	}
}
