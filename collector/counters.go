package main

import (
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

type counters struct {
	root              string
	lastCPU, lastIdle uint64
}

func fields(text, prefix string) []string {
	for _, line := range strings.Split(text, "\n") {
		if strings.HasPrefix(line, prefix) {
			return strings.Fields(line)
		}
	}
	return nil
}

func uintAt(cols []string, i int) (uint64, bool) {
	if i >= len(cols) {
		return 0, false
	}
	n, err := strconv.ParseUint(cols[i], 10, 64)
	return n, err == nil
}

func (c *counters) text(path string) string {
	b, _ := os.ReadFile(filepath.Join(c.root, path))
	return string(b)
}

func (c *counters) read() sample {
	v := make(map[string]float64)
	ts := now()
	cpu := fields(c.text("proc/stat"), "cpu ")
	if len(cpu) >= 9 {
		var total, idle uint64
		for i := 1; i <= 8; i++ {
			n, ok := uintAt(cpu, i)
			if !ok {
				total = 0
				break
			}
			total += n
			if i == 4 || i == 5 {
				idle += n
			}
		}
		if c.lastCPU > 0 && total > c.lastCPU && idle >= c.lastIdle && idle-c.lastIdle <= total-c.lastCPU {
			v["cpu"] = 100 * (1 - float64(idle-c.lastIdle)/float64(total-c.lastCPU))
		}
		c.lastCPU, c.lastIdle = total, idle
	}
	mem := c.text("proc/meminfo")
	total, ok := uintAt(fields(mem, "MemTotal:"), 1)
	available, availOK := uintAt(fields(mem, "MemAvailable:"), 1)
	if ok && availOK && total > 0 && available <= total {
		v["memory"] = 100 * (1 - float64(available)/float64(total))
	}
	up := strings.Fields(c.text("proc/uptime"))
	if len(up) > 0 {
		if seconds, err := strconv.ParseFloat(up[0], 64); err == nil && seconds >= 0 && seconds < 1e12 {
			v["uptime"] = seconds
		}
	}
	for _, line := range strings.Split(c.text("proc/net/dev"), "\n") {
		iface, rest, ok := strings.Cut(line, ":")
		if !ok || strings.TrimSpace(iface) == "lo" {
			continue
		}
		f := strings.Fields(rest)
		rx, rok := uintAt(f, 0)
		tx, tok := uintAt(f, 8)
		if rok && tok {
			v["rx"] += float64(rx)
			v["tx"] += float64(tx)
		}
	}
	for _, line := range strings.Split(c.text("proc/diskstats"), "\n") {
		f := strings.Fields(line)
		if len(f) < 14 {
			continue
		}
		name := f[2]
		// Use whole devices only. Skip partitions, RAM disks and virtual
		// mappings to avoid counting a physical transfer twice.
		if strings.Contains(name, "/") || strings.HasPrefix(name, "loop") || strings.HasPrefix(name, "ram") || strings.HasPrefix(name, "zram") || strings.HasPrefix(name, "dm-") || strings.HasPrefix(name, "md") {
			continue
		}
		if _, err := os.Stat(filepath.Join(c.root, "sys/block", name)); err != nil {
			continue
		}
		r, rok := uintAt(f, 5)
		w, wok := uintAt(f, 9)
		if rok && wok {
			v["disk_read"] += float64(r) * 512
			v["disk_write"] += float64(w) * 512
		}
	}
	zones, _ := os.ReadDir(filepath.Join(c.root, "sys/class/thermal"))
	for _, zone := range zones {
		id, ok := strings.CutPrefix(zone.Name(), "thermal_zone")
		if !ok {
			continue
		}
		if _, err := strconv.ParseUint(id, 10, 16); err != nil {
			continue
		}
		raw, err := strconv.ParseInt(strings.TrimSpace(c.text("sys/class/thermal/"+zone.Name()+"/temp")), 10, 32)
		if err != nil || raw < -273150 || raw > 1000000 {
			continue
		}
		value := float64(raw) / 1000
		v["thermal_"+id] = value
		if peak, ok := v["temperature"]; !ok || value > peak {
			v["temperature"] = value
		}
	}
	var missing []string
	for _, key := range []string{"cpu", "memory", "uptime", "rx", "tx", "disk_read", "disk_write", "temperature"} {
		if _, ok := v[key]; !ok {
			missing = append(missing, key)
		}
	}
	sort.Strings(missing)
	return sample{Type: "sample", UTC: ts, Values: v, Unavailable: missing}
}
