# PortPilot events v1

PortPilot and Blackbox work independently. The only handoff is a UTF-8 file selected by the user. There is no watched directory, shared database, account, service or background link.

## Try it offline

1. Open **Bench test 07**. Choose **Session → Try bundled USB events…**. To use another export, choose **File → Import PortPilot events…** and select `portpilot.events.ndjson`.
2. Check the number of rows that overlap, the range and the counts of invalid, unsupported and duplicate rows. Leave the offset at zero for this fixture. If an independently measured USB clock offset exists, enter it in seconds. Enter the estimated uncertainty in seconds, or leave it blank for unknown.
3. Review the adjusted overlap, then choose **Import**. Jump to **GPS stream missing**. The USB lane shows a disconnect at +42.000 s and a reconnect at +45.000 s. The receiver has no position during that interval. The motion sensor still has 300 frames. The timing is consistent with a USB interruption. The events alone cannot identify its cause or prove that this alias is the receiver.
4. Import the same file again. The preview counts two duplicates and zero new events. **Session → Align USB events…** moves the whole USB lane. Set the offset back to zero to undo the change. Off-screen events stay in the event log. The session duration never changes.

## Exact example

The [fixture](../Tests/Fixtures/portpilot.events.ndjson) is copied into the app bundle at build time.

```ndjson
{"v":1,"id":"0dc0ffbb-4dcd-403a-b4f9-9528a0641861","utc":"2026-01-15T12:00:42.000Z","source":"portpilot","event":"disconnected","device":"device-01","classes":["serial"]}
{"v":1,"id":"7c29c847-e827-44e0-9616-70e6aa29017d","utc":"2026-01-15T12:00:45.000Z","source":"portpilot","event":"connected","device":"device-01","classes":["serial"]}
```

## Contract

Each nonblank line contains one JSON object. LF and CRLF are accepted. Blank lines are skipped. The importer processes 64 KiB chunks and discards an oversized line through its next newline. A line may contain at most 16,384 bytes before LF. A single import accepts up to 100,000 new events. Extra optional keys are ignored and never persisted.

| Key | Value |
| --- | --- |
| `v` | Integer 1 |
| `id` | UUID string unique per event, stable across repeated imports |
| `utc` | UTC string with milliseconds in the form `YYYY-MM-DDTHH:mm:ss.sssZ` |
| `source` | Literal string `portpilot` |
| `event` | `connected`, `disconnected` or `interfaces_changed` |
| `device` | Opaque per-export alias. This reader accepts `device-` followed by 2–12 decimal digits. |
| `classes` | Nonempty sorted unique string list drawn from `audio`, `camera`, `hid`, `hub`, `network`, `other`, `serial`, `storage` |

A disconnect carries the last observed class set. Do not include serial numbers, locations, OS identifiers, port paths, volume names, IP addresses, usernames or arbitrary device strings. An alias has meaning only within that export. A later file can reuse an alias for different hardware.

Malformed rows, bad types, invalid timestamps, aliases and unsorted or repeated classes count as invalid. Unknown versions, event names and classes count as unsupported. UUID checks cover both earlier lines and stored events. Original UTC is preserved in annotations. The displayed time is event UTC minus the recording UTC anchor plus a single signed offset. Positive means later. USB alignment is independent of sample alignment and never stretches either timeline.
