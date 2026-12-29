# Raspberry Pi collector

Blackbox runs without this component. The optional collector is a single Linux ARM64 executable for a Raspberry Pi 5 running a 64-bit OS. It reads local counters and, when requested, one line-oriented serial sensor. It opens no network listener. SSH carries the stream.

## Deploy to a Pi you control

On the Mac, use Go 1.22 or newer and an existing SSH alias such as `bench-pi` on your LAN or Tailscale. Verify the host key against a trusted source and configure key-based login first. The scripts use batch SSH with strict host verification and disable forwarding. They cannot accept a password or register a host key. Use an unprivileged account. Disconnect active collector streams before updating.

From the repository root, choose one command.

```sh
# Collect while the Mac is connected
./collector/setup bench-pi

# Or keep collecting in the background with a systemd user service
./collector/setup bench-pi --service

# Or include a dedicated line-oriented serial device in that service
./collector/setup bench-pi --service --serial /dev/ttyUSB0 --baud 115200
```

Setup builds on the Mac, checks the remote OS and architecture, verifies the executable can run, and installs it at `~/.local/bin/blackbox-pi`. The service option also writes `~/.config/systemd/user/blackbox-pi.service`, enables it and restarts it. A running user systemd manager is required for that option. Its lifetime depends on the Pi's login and lingering policy. Binary-only setup leaves any existing service configuration in place.

In **Add source**, choose **Raspberry Pi**, enter the alias, give it a unique name and preview. Repeat for each node. For serial input, choose the corresponding payload format and mapping. The Pi supports 8N1 at 4800, 9600, 19200, 38400, 57600, 115200 or 230400 baud. Use a free port with read permission under `/dev/ttyUSB*`, `/dev/ttyACM*` or `/dev/ttyAMA*`. Opening a port can reset a board. The collector requests an exclusive lock, sends no commands, and retries unavailable ports every five seconds. Exclusivity cannot detect a preexisting reader that ignores advisory locks. Lines must be UTF-8, end with CR or LF and fit 4096 bytes. **Opting into Pi serial stores those lines in the Pi spool**, independently of the Mac's raw payload setting.

## Operate and remove

```sh
./collector/control bench-pi health
./collector/control bench-pi stop
./collector/control bench-pi start
./collector/control bench-pi uninstall
```

Health returns the writer status, version and most recent sequence and UTC. Compare twice to check progress. Start and stop apply to the optional service. Close active Mac streams first, since a connected reader can take over collection if the service stops. For service failures, check `journalctl --user -u blackbox-pi.service` on the Pi. Uninstall removes the service and executable. It preserves the private spool in `~/.local/state/blackbox-pi`. Remove that directory manually on the Pi only after backing up any needed data. Deleting it resets sequence IDs, so begin a fresh recording afterward.

## What the data means

| Field | Meaning |
| --- | --- |
| `cpu` | Busy percent across all cores between reads of `/proc/stat`. Idle and I/O wait count as idle. First reading unavailable. |
| `memory` | Percent used, derived from MemAvailable and MemTotal. |
| `temperature`, `thermal_N` | Hottest readable zone and individual Linux thermal zones in °C. |
| `disk_read`, `disk_write` | Cumulative bytes from whole-device sector counters. Excludes partitions, loop, RAM and mapped devices. |
| `rx`, `tx` | Cumulative bytes across non-loopback interfaces. Virtual interfaces may count a transfer again. |
| `uptime` | Seconds since boot. |

Missing readings appear in `unavailable`. Counters can reset after a reboot or device change. Health defaults to one sample per second. The Pi records its wall clock in Unix seconds. A serial timestamp means receipt of a complete line on the Pi. Paired JSONL timing messages echo a numeric `ping` with server `utc` in a `pong`. Transport delay, buffering and clock changes limit alignment. This is an estimate even when the clock displays fractional seconds.

Each SSH invocation uses `.local/bin/blackbox-pi stream --after N`. A zero cursor starts live. A positive cursor resumes retained samples and serial records with higher sequence numbers. The writer persists the sequence across process restarts. Readers detect rotation loss by sequence gaps. A future cursor is rejected. Start a new recording if the spool was reset. Service mode can bridge a disconnection. On-demand collection ends with its last stream, so no measurements exist for the offline interval.

The rotating JSONL spool retains 16 segments of 128 records each, about 32–34 minutes for health alone. Serial traffic shortens that window. Each encoded row is bounded at 25 KiB. The maximum steady-state file data is 50 MiB. The collector syncs batches every 100 ms or 64 rows and exposes complete rows only. A crash can lose pending rows or a partial serial line. The next writer discards an incomplete trailing spool row and reports it on stderr. A complete corrupt record stops reading the affected segment. Preserve the spool for investigation and switch to a clean recording if recovery is necessary.

## Reproduce the build and exercise locally

```sh
./collector/build
file .build/pi/bin/blackbox-pi
shasum -a 256 .build/pi/bin/blackbox-pi
./collector/test
./collector/test -race
```

The build uses the Go standard library, no cgo, `GOOS=linux`, `GOARCH=arm64`, stripped paths, no VCS stamp and an empty build ID. Match the Go version when comparing hashes. Go 1.25.5 on Apple Silicon produced identical binaries on two successive builds. Tests use temporary synthetic proc/sys trees, serial framing fixtures and separate native CLI processes. They force an interruption, recover a partial tail, resume from a sequence cursor, exercise service and concurrent reader behavior and check rotation. Setup and uninstall also run against a simulated SSH shell and service manager in a temporary home. No physical Pi, live systemd deployment, remote login or physical UART was used for this verification.
