# Blackbox

Blackbox records sensors, GPS and network feeds on one Mac timeline so you can see what kept working when a signal disappeared.

![Blackbox playing Bench test 07, zooming into a three-second GPS gap and revealing matching USB markers above an uninterrupted IMU trace](docs/media/blackbox.gif)

## Run on a Mac

```sh
git clone https://github.com/jpcc0/blackbox.git
cd blackbox
./scripts/setup
```

Already in the checkout? Run **`./scripts/setup`**. It builds, signs locally, verifies and opens `.build/Blackbox.app`. You can rerun it after updating the source. No administrator password, account, package manager, Pi or internet connection is needed to build once the repository and Apple tools are present.

The deployment target is macOS 13. The oldest system tested here is **macOS 26.5 on Apple Silicon** with Swift 5.8.1 and the macOS 13.3 SDK from Apple Command Line Tools. Earlier macOS releases and Intel Macs have not been verified. The local build has an ad-hoc signature and has not been notarized.

## Investigate a three-second outage

Choose **Try a sample recording**, or start a separate instance with an isolated library.

```sh
./scripts/demo
```

**Bench test 07** is a fictional 90-second run starting at 2026-01-15 12:00:00.000 UTC. Press Space to play. On a narrow screen use the inspector button at the upper right. Select **GPS stream missing** in the event log to zoom and place cursors at +42 and +45 seconds.

| Signal | Rate | Readings from +42 s up to +45 s |
| --- | ---: | ---: |
| Serial GPS | 1 Hz | 0 |
| Six-axis IMU | 100 Hz | 300 per axis |
| Voltage and temperature | 10 Hz | 30 each |
| Pi CPU and memory | 1 Hz | 3 each |

Choose **Session → Try bundled USB events…**, review the overlap, then import at zero offset. The separate USB lane shows a serial-class disconnect at +42 s and a reconnect at +45 s. Voltage dipped at +41.7 s. The GPS position vanishes during the gap while the motion trace continues. The sampled signals have a simulated ±5 ms timing estimate. The USB clock uncertainty is unknown. Neither the dip nor the matching USB timestamps prove what caused the outage.

![Dark incident view with zero speed readings, 300 acceleration samples and three Pi samples during the selected interval](docs/media/incident.png)

The [PortPilot file handoff](docs/portpilot-events.md) is optional. It works with a file you choose and adds no background connection. The [exact fixture](Tests/Fixtures/portpilot.events.ndjson) is included in this repository and the app.

## Make a recording

For a hardware-free run, choose **Run live simulator** and press **Record**. It goes through the writer, incident controls and library. Press **M** to mark a moment. Press **Stop** to finalize and reopen the recording for playback.

![A real simulator preview accumulating acceleration samples, then the first seconds of recording in the main window](docs/media/connect.gif)

For equipment, choose **Connect a source** or **+**. Give each instrument a distinct name, select its device or endpoint, and use **Preview** to check the values and units. Add one profile at a time, then start recording. Opening a serial device can reset a board through control lines. Close other serial monitors first.

| Equipment or data | Start here |
| --- | --- |
| USB GPS, CSV, JSON Lines or binary sensor | Choose a serial preset, matching baud and framing. Map fields and calibration in [source setup](docs/sources.md). |
| Existing files | Use **Open recording** for CSV, JSONL and NMEA. Use **Import file** in source setup for custom mapping. |
| HTTP, WebSocket, UDP or MQTT | Enter a specific endpoint. Prefer TLS. A non-loopback UDP bind requires explicit consent. See [network inputs](docs/sources.md#network-inputs). |
| Raspberry Pi 5 | Use the optional [Linux ARM64 collector](docs/pi.md) with a verified SSH alias. Repeat with a separate name for each Pi. |

![Add source window with the fictional motion sensor preview, sample count, rates and channel units](docs/media/setup.png)

**Incident capture only** in Settings keeps a rolling buffer, then saves pre-roll and post-roll around manual capture, source loss, invalid fixes, low voltage or acceleration spikes. Adjust duration, hysteresis and cooldown before recording. Use **Capture incident** to save a window on demand. Without a trigger, an armed recording may contain no samples. Ordinary recording is the default.

![Live simulated GPS, acceleration, supply voltage and CPU readings with the recording indicator, route and inspector](docs/media/live.png)

## Read the timeline

- Click the ruler or drag along it to scrub. Drag across a plot to zoom. Scroll vertically to zoom or horizontally to pan. Click the overview to jump. **F** fits the run.
- **Space** plays or pauses. During recording it pauses or resumes acquisition. Paused time stays visible. Left and right step the selected channel, **N** jumps to the next event, and the speed menu spans 0.1× to 16×.
- Select a channel name to inspect its latest sample at the playhead. Expand a source to show more channels. Right-click a channel in the rail to pin, move or hide it. **⌘F** toggles focus mode.
- Press **A** and **B** at the two ends of an interval, or Shift-click and Option-click. Read the sample count, mean, extremes and known missing duration in the inspector. Bookmark the interval to keep a note.
- Give a bookmark the same title in two runs, then choose **Session → Compare runs…** and open the other recording. The first common marker or bookmark aligns the views. Check each plot’s scale.
- Use **Session → Recording details…** to edit the title, tags and notes. **⌘L** opens the searchable local library. The menu bar control can reopen the window and add a marker.

![Light replay window with direct channel labels, shared cursor, local coordinate grid, event list and overview](docs/media/replay.png)

Time on the ruler is elapsed seconds from the session start. The inspector separates source timestamps and local receipt. Check its uncertainty before drawing conclusions. The local GPS grid requires no map service. Replay never sends measurements to equipment.

## Storage and sharing

Recordings stay under `~/Library/Application Support/Blackbox/Recordings`. The app keeps simulations in `Examples`. The demo script uses `.build/demo`. Authentication secrets use the login Keychain. Raw payloads are opt-in. Exact GPS can be present in the recording even while hidden on screen.

**⌘E** opens the [export preview](docs/export.md) for CSV, JSONL, chart PNG, incident PDF and a reopenable session. Shareable files omit recognized locations, device and network details, free-form text and raw payloads. Review numeric fields and UTC before sharing. A custom measurement can itself reveal private information. **Private backup** is a separate full-fidelity action. Keep it private.

## Build and verify

```sh
./scripts/test
./scripts/test --benchmark
./scripts/package
(cd dist && shasum -a 256 -c Blackbox-1.0.0.zip.sha256)
```

Optional checks use separate tools.

```sh
./scripts/test --collector  # Go 1.22+ with race support
./scripts/media             # ffmpeg with palette filters
```

The [benchmark](docs/benchmark.md) covers 1,008,000 generated samples, storage, indexed seeking, queue latency and native drawing. The [release guide](docs/release.md) covers local verification, manual GitHub Actions packaging, Developer ID signing and notarization. [Manual checks](docs/verification.md) separate local fixtures from physical equipment.

```mermaid
flowchart LR
    A[Serial · files · network · Pi over SSH] --> B[Per-source parser and clocks]
    B --> C[Bounded capture queue and incident buffer]
    C --> D[(SQLite WAL and summaries)]
    D --> E[Read-only timeline]
    F[Notes and optional USB file] --> G[Annotations]
    G --> E
    E --> H[Selected exports]
```

See the [architecture](docs/architecture.md) and [recording format and recovery](docs/format.md) for details.

## Support and limits

- **Build fails** — Check `swiftc --version` and `xcrun --sdk macosx --show-sdk-version`. If missing, install Apple Command Line Tools with `xcode-select --install` and rerun setup. Swift 5.8+ and a macOS 13+ SDK are required.
- **No data** — Check the selected port, serial settings, line ending and mapping. Inspect the source warning. For LAN feeds check macOS Local Network permission. For SSH verify the alias and host key outside the app.
- **Unsure about a time** — An arrival timestamp includes transport delay. Silence takes time to detect. Use a measured reference before applying a manual offset. A recovered tail or failed checksum warrants review of the original.
- **Testing scope** — Serial and network tests use a pseudo-terminal, recorded NMEA and loopback protocol fixtures. The Go collector was cross-built and run locally against fictional counters. Physical boards, a live GPS receiver, Pi hardware, deployed brokers and remote TLS services remain bench checks.
- **Report a problem** — Use [GitHub issues](https://github.com/jpcc0/blackbox/issues) with a synthetic reproduction. Follow [security reporting guidance](SECURITY.md) for sensitive findings.

To uninstall, stop recording and quit. Remove saved profiles in the source window first if you want their credentials removed. Delete the local app or checkout after copying out any wanted demo data and ZIPs. Keep the Application Support folder to retain recordings, or back it up before removing it. Remove remaining **Blackbox source** entries in Keychain Access only if you no longer need them. The optional collector has [separate removal instructions](docs/pi.md#operate-and-remove).
