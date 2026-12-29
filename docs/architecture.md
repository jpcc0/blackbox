# Recording architecture

Blackbox is an Apple-framework Mac app. SwiftUI builds the window, source form, route and inspector. AppKit supplies the window lifecycle, menu bar, panels, keyboard routing and timeline drawing. The build uses swiftc directly and links system SQLite. The Mac executable has no third-party runtime or package dependencies. The optional Go collector has a separate build.

## From input to evidence

1. A named profile owns a transport, parser and field map. Serial enumeration reads device names. Only a user-selected preview or recording opens equipment. Each adapter has an independent queue and reconnect epoch. Stale callbacks from an old connection cannot claim the new stream.
2. A parser creates a frame with one sequence for all channels in that message. Names, types, units and calibration identify the channel schema. Type or calibration changes produce distinct channels. The [source guide](sources.md) lists framing limits and timing domains.
3. The writer accepts at most 8,192 queued frames without waiting on disk. Overflow counts appear as loss events. The incident buffer holds at most 100,000 frames and uses an approximate 32 MiB budget, separate from the live queue. It trims old frames by event time. Buffering alone leaves rolling samples in memory. A trigger drains pre-roll, records each cause and extends the current group's post-roll deadline on overlap. Stopping an armed session without an incident can save an empty recording.
4. SQLite commits up to 2,048 frames per batch. The capture timer also requests a flush about every 400 ms. The reader uses a different, read-only connection. The UI receives health and duration updates at 10 Hz and advances replay at up to 30 Hz. The display can trail the most recent live samples until the next commit.
5. On stop, the app checkpoints the WAL, calculates the database SHA-256 and atomically replaces the manifest. Import and reopen run away from the main UI via Swift concurrency. A sealed or recovered recording opens for read-only sample access. Manual alignment, markers and notes update a separate sidecar.
6. Replay and exports query the same data. No playback path is connected to a transport. Redacted exports project a bounded vocabulary and new aliases. See [sharing](export.md).

## Clocks and uncertainty

Elapsed seconds use the host continuous monotonic clock relative to the start anchor. A paired UTC value supplies the label at zero. Live serial and network feeds default to receive time. Device stamps are kept as supplied alongside their units. Sequence gaps and clock discontinuities remain observable. Consecutive observations give an estimate of relative drift and transit variation. A host UTC change greater than 0.5 s is annotated, without rewriting elapsed time. A capture timer interruption longer than two seconds marks an uncertain interval, including possible sleep. A fresh process starts a new session. Previously committed data remain accessible.

The Pi uses repeated SSH midpoint observations when available. Uncertainty is an estimate and includes transport effects. With no recent timing exchange it falls back to arrival time. Files use source-relative time where possible and configured cadence otherwise. NMEA time-of-day uses midnight rollover and RMC date. The simulator uses an artificial UTC origin and a nominal ±5 ms envelope. The demo's USB rows have millisecond labels and unknown clock uncertainty. Resolution in storage or on the ruler does not establish measurement accuracy.

A source offset changes displayed sample times and events for that source. A USB offset changes only imported USB events. Both are reversible translations. A range comparison uses the first matching marker or bookmark title. Matching channels prefer the same source and otherwise require an unambiguous name, type and unit match. Lane ranges scale independently. Check the numeric labels before comparing amplitudes.

## Plots and boundaries

The writer maintains one-second and one-minute min/max summaries for live data. File imports and fixtures build summaries at seal. The reader chooses a level according to seconds per pixel. It re-reads partial edge bins and bins containing a break at full resolution. Summaries preserve excursions, but do not preserve their exact sub-bin order. Zoom in or step individual samples to inspect timing. The plot cache keeps only the current window and overview. During dense replay the view reuses trace pixels until the window, data, size or appearance changes. Report rendering uses vector paths.

Explicit invalid fixes, disconnects, pauses, sequence gaps and field omissions interrupt traces. A recorded gap duration is the union of known missing intervals for that lane. Silence without a loss signal is only recognized after a timeout. Missing duration is therefore evidence-based and may underestimate physical downtime. The offline route uses a local tangent approximation in metres, skips invalid positions, breaks at known gaps and excludes the jump across a gap from distance. Very long or global routes and crossings of the date line are outside its intended scale.
