# Blackbox recording v1

A `.blackbox` package is a directory. Copy it after stopping the recording, or use **Private backup** for a complete independent copy. Keep all files together during recovery.

| File | Purpose |
| --- | --- |
| `manifest.json` | Format version, UUID, name, UTC and monotonic anchors, duration, channel schemas, evidence markers, counts, state and sealed SQLite SHA-256 |
| `samples.sqlite` | Evidence, time index, summaries and last transactional snapshot |
| `samples.sqlite-wal`, `samples.sqlite-shm` | SQLite transaction log and transient index while open. A crash may leave committed bytes in the WAL. |
| `annotations.json` | Optional display title, notes, tags, bookmarks, PortPilot UUIDs and UTC, offsets and USB uncertainty |

JSON dates in the native manifest use Swift Codable's standard seconds since 2001-01-01 00:00:00 UTC. The host anchor is a floating-point continuous uptime reading in seconds, meaningful only on that boot. USB event UTC and public export anchors use ISO 8601. Elapsed sample times are floating-point seconds. A portable redacted selection has a new identity and UTC origin, a synthetic receive clock and its original interval in `originRange`.

## Tables

- `readings(c,t,seq,y,label,stamp,unit,rx,error,flags,raw)` stores a scalar measurement or category. The package identifies the session, the channel descriptor identifies the named source stream, and `c` references its schema. A channel carries a measurement unit, type and calibration description. `seq` is the integer source sequence or the local subscription sequence. The primary key is `(c,seq)`. Equal values at different sequences are retained. A secondary index on `(c,t)` supports seeking in both directions.
- `t` is normalized time before user offsets. `stamp` and `unit` store the original timestamp representation and its time unit when supplied. `rx` is local monotonic receive time. `error` is an optional timing estimate in seconds. Null means unknown. `flags` holds quality information. Optional `raw` contains accepted payload bytes repeated on readings from that message. Do not assume raw capture includes rejected or partially received bytes.
- `levels(c,step,bin,low,high,first,last)` retains extrema and time bounds per interval. `snapshot` carries the latest committed in-progress manifest in the same transaction as its readings.

The library normally stores recordings in `~/Library/Application Support/Blackbox/Recordings`. Examples and simulations live under `Examples`. Profiles and incident settings are separate. The scripts use `BLACKBOX_HOME` to isolate test and demo data. Removing a profile never deletes an archive.

## Recovery

An unfinished manifest opens the most recent transactional snapshot and labels the tail uncertain. A crash can lose uncommitted frames. A checksum mismatch marks the whole recording uncertain. The reader can still present accessible SQLite pages. Severe damage to a database header, required index, manifest or sidecar may prevent opening it. Work from a duplicate, retain any WAL and preserve the original. There is no automatic repair or deletion.

The checksum covers the sealed database. Mutable annotations are outside that checksum. The manifest is unsigned, so the check detects accidental data changes and cannot authenticate a sender. Keep originals and a separately verified private backup for important evidence.

The recorder warns below 1 GiB available and attempts to stop and checkpoint below 128 MiB. Other writers or a disconnected volume can exhaust storage between checks. If finalization fails, reopen the unfinished recording to inspect the last committed batch.
