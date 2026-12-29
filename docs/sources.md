# Bringing equipment into Blackbox

Choose **Add source**, select a transport and preview it. The preview opens the actual input and stops when the sheet closes. Save a profile for each instrument, using a distinct name. Use **Save & Record** on the last one. Preview subscriptions are separate from the recording. Equipment that resets on open may reset twice.

## Serial and GPS

The list comes from local `/dev/cu.*` names. Refresh it after plugging in a board. Only Preview and Record open the selected port. Opening a port can reset a board through its control lines. Close other serial monitors first. Blackbox checks visible owners of the chosen device and its dial-in twin with `lsof`, then requests exclusive use. An unobservable owner or a simultaneous open can still race this check. Blackbox opens the descriptor read-only and sends no application commands. Selecting flow control can cause the driver to change control lines or emit flow-control bytes.

Choose the board's actual baud and framing. The NMEA preset starts at 9600 8N1 and the other serial templates at 115200 8N1. Advanced settings cover 5–8 data bits, parity, one or two stop bits, RTS/CTS and XON/XOFF. LF accepts either LF or CRLF. Strict CRLF and CR are also available. If the driver rejects the baud or framing, check the equipment manual.

NMEA reads checksummed GGA and RMC sentences from any talker. Other checksummed sentences are ignored. RMC supplies UTC date, speed in m/s converted from knots and course in degrees. GGA supplies quality, satellite count, HDOP, altitude in metres and correction age when present. HDOP is dimensionless. A quality of zero or a void fix has no position. RMC Fix denotes validity, while GGA Fix carries the receiver's quality code. Time-of-day rolls forward at midnight and a later RMC can establish the date for earlier GGA readings. The two-digit date uses a 1980–2079 window.

## Mapping a measurement

Each mapping line has the form `key,name,unit,scale,offset`. Only the key is required. Names must be distinct. Numeric measurements use `input × scale + offset`, defaulting to 1 and 0. For example, given JSON Lines containing `{"seq":1,"time":1.2,"supply":{"mv":5010},"temperature":23,"state":"ok"}`, use these mappings.

```text
supply.mv,Voltage,V,0.001,0
temperature,Temperature,°C
state,Status
```

Set Sequence to `seq` for retransmission detection. Use a stable nonnegative integer unique within that stream for the duration of a recording. Without it, repeated equal samples are retained and the app assigns a per-subscription sequence. Start a fresh recording when resetting a device's own sequence counter. Timestamps and sequence keys can be nested JSON paths or CSV column names. Numeric values, including numeric strings, produce numeric channels. Text and booleans produce categorical channels. Type changes are flagged. Null, blank, NA and non-finite entries have no value. Rows with no usable fields are rejected.

- JSON uses one object per line. Map nested members with dot paths and zero-based array indexes. Automatic mapping reads up to 128 top-level scalar fields.
- CSV uses one row per line. Quotes, doubled quotes and quoted commas work. Embedded newlines do not. Keys are one-based positions or names from a unique header. With automatic mapping, a first row of letter-led nonnumeric values is treated as a header. The CSV sensor template expects temperature then voltage.
- The temperature, voltage and vibration templates expect `temperature`, `voltage` and `vibration`. Six-axis motion expects `ax, ay, az` in g and `gx, gy, gz` in degrees/s. Update the units and calibration for the hardware.
- Binary frames begin with hex `AA 55`, a two-byte unsigned big-endian payload length from 1 to 4096, then the payload. Each key selects one unsigned byte by one-based position. Invalid lengths discard the header and restart synchronization. The format has no payload checksum.
- Text records have a 64 KiB limit. NMEA sentences have a 1024-byte limit. Oversized lines are discarded through the next delimiter. **Keep raw payloads** includes accepted payload bytes without their transport framing, or the whole Pi record. This can include private data.
- **Import file** uses the same parsers. Preview reads up to 5000 records. Import streams the file to a new recording and counts malformed records, including incomplete final records that fail parsing. A valid final line may omit its newline.

## Network inputs

Configure only equipment you have permission to read. All endpoints are explicit. No service discovery runs. If macOS asks for local network access, the recorder needs it for LAN equipment. Check System Settings → Privacy & Security → Local Network if blocked.

| Input | Example | Behaviour |
|---|---|---|
| HTTP | `https://meter.example/data` | One read-only GET per interval after the previous response. One JSON object, up to 64 KiB. No redirects or cookie storage. Failures use exponential retry from 1 to 64 s, extended by Retry-After up to one day. |
| WebSocket | `wss://meter.example/stream` | Server push only. Text or data messages up to 64 KiB, with one or more records in each message. |
| UDP | `127.0.0.1:8010` | Local IPv4 bind, one or more records per datagram. A non-loopback bind requires explicit consent. Anyone who can reach that port can send unauthenticated measurements. |
| MQTT | `mqtts://broker.example` | MQTT 3.1.1 clean session, literal topic such as `bench/temperature`, QoS 0, no publishing. Port 8883 with TLS or 1883 for plaintext. Up to 64 KiB remaining packet length. Retained values may arrive again on reconnect. |
| SSH | `instrument-pi` | One named profile per SSH alias. Uses the [optional collector](pi.md). No new public port. |

Use HTTPS, WSS and MQTTS. System trust validation stays on. macOS transport policy can restrict plaintext HTTP and WS. Only use plaintext on trusted test networks. The app permits bearer tokens or MQTT passwords over TLS or loopback. They are stored in the login Keychain. Endpoint, MQTT username and mapping text are ordinary local profile data. Do not put credentials in them.

## Time and uncertainty

Serial, HTTP, WebSocket, UDP and MQTT use local monotonic receive time. Raw source timestamps remain separate. The app can estimate relative clock rate and transit variation after ten seconds of observations. These include transport effects. They cannot establish one-way delay or prove absolute accuracy. A backward jump or a source/arrival interval mismatch of five seconds or more resets the estimate. Use manual alignment if you have an independent reference.

Set the timestamp key and choose s, ms, us, ns or ISO8601. With a blank key, the parser checks `timestamp`, `utc`, `time`, then `t`, and infers common Unix timestamp scales. Files use elapsed source time relative to the initial timestamp. The first 64 KiB are probed for a UTC origin. Files without an absolute origin use import UTC. Missing timestamps use the configured fallback cadence and carry an estimate flag.

The Pi sends Unix seconds and a persistent source sequence. On connection and every ten seconds, Blackbox exchanges a timing message and estimates the mapping from Pi UTC to the Mac monotonic clock at the midpoint of the round trip. An approximate uncertainty includes half the round trip, offset change, a millisecond allowance and an age-dependent drift term. Before the first exchange or after 30 s without one, samples use arrival time with unknown uncertainty. A reconnect requests retained records after the last received sequence. Delivery to the adapter does not guarantee commitment to disk. Pauses, buffer overload and exhausted spools can still leave gaps.

## Checks

`./scripts/test` exercises the production parsers, the fictional [NMEA fixture](../Tests/Fixtures/receiver.nmea), a pseudo-terminal including busy-port detection, disconnect and retry, and kernel-assigned loopback UDP, HTTP, WebSocket and MQTT protocol fixtures. The MQTT fixture verifies CONNECT and SUBSCRIBE and sends a fragmented publication. It does not exercise an installed broker. Hardware resets, physical serial settings, remote TLS chains, Keychain prompts, real SSH hosts and actual radio delay require a separate bench check.
