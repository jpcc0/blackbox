# Recording benchmark

Run `./scripts/test --benchmark` from the repository root with at least 250 MiB free. The workload lives in [Tests/Core.swift](../Tests/Core.swift). It creates a temporary recording, verifies it and removes it. No external hardware or network is involved.

## Workload

The test compresses 9,000 seconds of source time into an unpaced write. It produces 900,000 acceleration frames at 100 Hz, 90,000 voltage frames at 10 Hz, 9,000 CPU frames at 1 Hz and 9,000 GPS speed frames at 1 Hz. Every frame contains exactly one numeric sample plus sequence, source timestamp, normalized time, receive time and uncertainty. A single acceleration spike at +42.17 seconds must survive downsampling.

The generator runs on a background thread directly against the production SQLite writer. The timed write includes generation, batched WAL commits and the final flush. Sealing builds summaries, checkpoints and hashes the evidence. The reader verifies the checksum, then performs indexed seeks at deterministic positions in the session. The test checks the spike and bounds the number of returned plot points. Separate recorder tests exercise bounded queue loss. The throughput figure excludes device I/O, protocol parsing, raw payloads and UI drawing.

## Local measurement

One optimized arm64 run on an Apple M3 Pro with 18 GiB of memory, internal storage, macOS 26.5, SQLite 3.51.0, Swift 5.8.1 and macOS SDK 13.3. This measurement used the clean-checkout test executable with an AppKit event loop, in a fresh process, with the OS file cache enabled. Other workloads and toolchain versions can change the results.

| Measurement | Result |
| --- | ---: |
| Stored samples | 1,008,000 |
| Dropped, skipped or duplicate samples | 0 |
| Generation and write | 2.545 s |
| Throughput through final flush | 395,999 samples/s |
| Longest observed batch commit | 7.057 ms |
| Summary generation, checkpoint and seal | 0.444 s |
| Recording directory, sum of logical file sizes at seal | 82,846,861 bytes |
| Process high-water RSS from `getrusage` | 65,683,456 bytes |
| Reopen and checksum verification | 38.734 ms |

| Operation | Runs | Median | 95th percentile | Maximum |
| --- | ---: | ---: | ---: | ---: |
| Main queue response during ingestion | 90 | 0.018 ms | 0.025 ms | 0.029 ms |
| Seek to last sample at or before cursor | 1,000 | 0.014 ms | 0.017 ms | 0.245 ms |
| Read four 1,200 px plot series, full 150 minutes | 20 | 6.952 ms | 7.104 ms | 7.228 ms |
| Read four 1,200 px plot series, 10-second window | 100 | 0.537 ms | 0.581 ms | 0.621 ms |

The main queue measurement dispatches one synchronous timestamp request from the writer every 10,000 acceleration frames. The plot measurements include SQL and point selection. Neither measurement establishes display frame rate or input-to-screen latency.

## Redrawing a moving playhead

The same command also draws the native four-lane timeline into a 1,200 × 720 bitmap on the main thread. The first draw primes the full-session view. Each of the next 60 draws advances the cursor by 150 seconds. The median was 1.585 ms and the 95th percentile was 1.681 ms. The RSS value above is measured before this separate drawing phase.

An earlier run took 77.461 ms at the 95th percentile. The view now keeps dense trace pixels while the playhead moves. A window, size, appearance or data change invalidates them. This test isolates repeated AppKit plot drawing. It excludes full-window SwiftUI layout, initial rasterization, display compositing and user input latency.

## Memory fix

An instrumented comparison exposed a large increase in resident memory during checksum verification. The system retained temporary file buffers across the hash loop. Draining an autorelease pool for each 1 MiB chunk reduced peak RSS from 221,659,136 to 65,060,864 bytes in paired runs. The table records a subsequent run with that change integrated. Peak RSS measures the entire process, so running other tests in the same process also affects that value.
