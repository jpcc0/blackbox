# Sharing selected evidence

Stop recording, position the two cursors and choose **File → Export** (⌘E). Choose the visible range, the A–B interval, custom seconds or the entire run. Check the channel list and the redaction preview. Any selected numeric measurements and the recording's UTC anchor will leave the app. If a measurement encodes a location, account number or identifier under a custom field name, clear that channel.

Samples use a half-open interval, starting at A and ending just before B. Exporting through the end of a recording includes its last sample. Timed annotations include both boundaries. For the bench fixture, select 42–45 seconds to retain all 300 IMU samples per axis and the recovery marker at +45 s. The Speed lane remains empty over that interval.

## Privacy choices

Suggested channels use recognized measurement names and units. Blackbox hides recognized coordinate and identifier fields and gives unknown names neutral aliases. It strips original source names, file paths, device identifiers, credentials, source sequences, raw payloads, original sample timestamps, arbitrary units, free-form flags and note text. Categories become per-channel state aliases in order of appearance, up to 512 distinct states and an overflow group. Notes keep their times and kind. USB events retain their event type and UTC without hardware detail. A redacted export can still identify a run through its time, values or patterns.

**Private backup** is a separate, confirmed action. It copies the complete recording, regardless of selected interval and channels. This includes raw payloads when originally enabled, locations and annotations. Keep this copy private. The app does not copy device profiles, Keychain entries or unrelated files in the recording directory. Choose a fresh destination name for any export.

## Formats

| Output | How to use it |
| --- | --- |
| CSV or JSON Lines | Inspect the range record first, then timed events and the selected channels. Each channel definition precedes its chronological samples. |
| Chart PNG | A 2400-pixel-wide timeline with up to 16 selected lanes, gaps, event markers and a statistics table. |
| Incident PDF | A vector report with six channels per page. The chart uses the same renderer as playback. The footer summarizes up to five events. Use CSV or JSON Lines for the full event list. |
| Portable session | Reopen the exported `.blackbox` directory. Its UTC anchor advances to the start of the selection. Its elapsed time starts at zero. The original selected range appears in the manifest's `originRange`. |

Rows in CSV and JSON Lines use `record` values of `range`, `event`, `channel` and `sample`. The range gives the original session's `start_utc` and the selection in `elapsed_s` and `end_s`. All elapsed values use aligned seconds from that original anchor. For USB event rows, `start_utc` is the original event UTC. The channel or USB offset in `alignment_s` is already applied. Read numeric `value` in the indicated `unit`, or use `category` for a state. Quality labels are generalized. Unknown `uncertainty_s` is empty in CSV and omitted in JSON. It does not mean zero.

The portable session stores applied calibration and alignment. It regenerates local sample sequences and uses elapsed time for its synthetic receive clock. It cannot reconstruct original transport timing. Use a private backup for forensic work that needs the original timing, fields and evidence checksum.
