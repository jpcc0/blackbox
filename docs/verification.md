# Verification checklist

Use a disposable workspace for test and demo data. The commands below isolate everything under the checkout. For a normal install omit the environment override.

```sh
export BLACKBOX_HOME="$PWD/.build/verification"
./scripts/setup
./scripts/demo
./scripts/test
./scripts/test --benchmark
./scripts/test --collector
./scripts/media
./scripts/package
```

## Local checks

- [ ] Launch offline. Open **Bench test 07**, play, scrub both directions, step a sample, scroll and fit. Resize between a laptop window and a wide desktop. Check that the inspector yields space before the plots and that a long name truncates without displacing a value.
- [ ] Select the +42 s gap. Verify no speed or position from +42 inclusive to +45 exclusive. Check 300 readings on each motion axis, 30 on each power channel and 3 on each Pi channel. Verify the voltage dip at +41.7 s and recovery at +45 s.
- [ ] Import the [USB fixture](../Tests/Fixtures/portpilot.events.ndjson) twice. Check that the second review has two duplicates. Test a +0.75 s USB offset, then reset it. Verify the UTC values and database hash are unchanged.
- [ ] Use **Run live simulator**. Record, pause, resume, mark with **M** and test the menu bar. Try quitting while recording and cancel. Stop, quit, relaunch and open the saved item in the library. Check elapsed time and marker placement.
- [ ] Switch on incident-only recording with short pre-roll and post-roll. Trigger twice within post-roll. Confirm two causes and an extended window. Stop and return to continuous recording.
- [ ] Pin, reorder and hide lanes. Set A and B, bookmark the interval and give a second run a matching bookmark. Compare and confirm both playheads meet at the common bookmark.
- [ ] Export the gap as CSV, JSONL, chart, PDF and portable session. Inspect units, time basis, events and uncertainty. Reopen the portable session. Confirm raw text, coordinates and free-form identifiers are absent. Check a private backup separately.
- [ ] Use keyboard navigation and VoiceOver with light, dark and increased contrast appearances. Check Reduce Motion. Playback moves only after an explicit action. Check alerts and shortcuts with a text field focused.
- [ ] Follow the [release verification steps](release.md). The packaged executable also accepts `--smoke` to open its native demo window, check its fixture and incident and exit. Run it with a fresh `BLACKBOX_HOME`.
- [ ] Review the generated PNGs and GIFs, including first, middle and last frames. The harness drives the shipping views in dedicated AppKit windows and captures their content only. It uses the genuine parser preview, simulator and sealed archive. The simulator's live refresh phase and measured write latency can differ between runs.

## Scope of the recorded checks

The local Swift suite tests split and malformed frames, NMEA checksums and rollover, invalid positions, calibration, missing fields, pseudo-terminal busy/disconnect/reconnect, loopback UDP and HTTP retry, WebSocket and MQTT protocol peers. It kills an isolated child writer, verifies committed data, exercises a damaged checksum, simulates low space and backpressure and checks trigger overlap. A second pair of processes verifies record, mark, exit, reopen, compare, export and readback. The export tests check chart dimensions, PDF text, portable samples, redaction and backup fidelity.

The optional Go checks include fixture counters, bounded spool rotation, recovery, interruption, a test SSH command substitute, a native collector subprocess feeding the Swift adapter and a Linux ARM64 cross-build. All test listeners use loopback and kernel-assigned ports. The load test is separate from the normal suite.

## Equipment and OS checks still requiring a bench

- [ ] Confirm control-line reset behavior, alternative parity, flow control, hardware baud support and permission-denied recovery on each actual board.
- [ ] Test GGA and RMC from a receiver with obstructed sky, reacquisition and measured clock offsets. Compare against a reference clock before relying on uncertainty.
- [ ] Use a verified Pi 5 alias, then two Pi nodes, over LAN and Tailscale. Test SSH interruption, systemd user service restart, thermal counters, attached UART and spool rotation.
- [ ] Exercise a deployed MQTT broker, remote TLS chains, bearer authentication, Keychain prompts and macOS Local Network denial on the intended deployment system.
- [ ] Exercise physical sleep, full-volume behavior on a disposable volume, accessibility with assistive technology, and longer field sessions. Never fill a primary drive to test the low-space path.
