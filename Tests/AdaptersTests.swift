import Foundation
import Darwin
import CryptoKit

private func verifyInput(_ ok: Bool, _ reason: String) throws {
    if !ok { throw Problem("Input test failed: " + reason) }
}

private final class SampleSink {
    private let lock = NSLock()
    private var packets = [Frame]()
    private var messages = [String]()
    func push(_ f: Frame) { lock.lock(); packets.append(f); lock.unlock() }
    func status(_ s: String) { lock.lock(); messages.append(s); lock.unlock() }
    var frames: [Frame] { lock.lock(); defer { lock.unlock() }; return packets }
    var errors: [String] { lock.lock(); defer { lock.unlock() }; return messages }
    func wait(_ reason: String, _ condition: () -> Bool) throws {
        let until = monotonic() + 8
        while !condition() && monotonic() < until { usleep(15000) }
        try verifyInput(condition(), reason + " • " + errors.joined(separator: " / "))
    }
}

private func testFraming() throws {
    var p = SourceProfile.preset("CSV sensor")
    p.delimiter = "CRLF"
    var frames = WireFrames(p)
    var lines = [Data]()
    for chunk in ["20,", "3\r", "\n22,4\r\n", "23,"] { frames.feed(Data(chunk.utf8)) { lines.append($0) } }
    try verifyInput(lines.map { String(decoding: $0, as: UTF8.self) } == ["20,3", "22,4"] && frames.unfinished, "partial lines")
    frames.feed(Data(repeating: 0x41, count: 65537) + Data("\r\n4,5\r\n".utf8)) { lines.append($0) }
    try verifyInput(frames.losses == 1 && lines.count == 3 && lines.last == Data("4,5".utf8), "oversized line recovery")
    p.format = .binary
    frames = WireFrames(p)
    lines = []
    for b: UInt8 in [0, 0xaa, 0x55, 0xff, 0xff, 0xaa, 0x55, 0, 0, 0xaa, 0x55, 0, 3, 10, 13, 0] {
        frames.feed(Data([b])) { lines.append($0) }
    }
    try verifyInput(frames.losses == 2 && lines == [Data([10, 13, 0])], "binary resynchronization")
    let binary = try SensorParser(p).parse(lines[0])
    try verifyInput(binary?.values["Voltage"] == 13, "binary byte mapping")
    p = SourceProfile.preset("CSV sensor")
    p.fields = "value,Temperature,°C,0.1,-1\nstatus,Mode"
    let csv = try SensorParser(p)
    try verifyInput(try csv.parse(Data("value,status".utf8)) == nil, "CSV header")
    let row = try csv.parse(Data("210,\"cold, dry\"".utf8))
    try verifyInput(row?.values["Temperature"] == 20 && row?.labels["Mode"] == "cold, dry", "CSV mapping and calibration")
    try verifyInput(try csv.parse(Data("210,".utf8))?.flags.contains("missing: Mode") == true, "missing CSV")
    try verifyInput((try? csv.parse(Data("210,\"oops".utf8))) == nil, "broken CSV")
    p = .preset("JSON sensor")
    p.fields = "probe.degrees,Temperature,°C\nprobe.power,Voltage,V"
    p.sequenceKey = "seq"
    p.timestampKey = "at"
    p.timeUnit = "ms"
    p.preserveRaw = true
    let sample = Data(#"{"seq":7,"at":12000,"probe":{"degrees":20.1,"power":null}}"#.utf8)
    let json = try SensorParser(p)
    let first = try json.parse(sample)
    try verifyInput(first?.values["Temperature"] == 20.1 && first?.seq == 7 && first?.raw == sample, "JSON mapping")
    try verifyInput(try json.parse(sample)?.seq == 7, "retransmitted sequence preserved")
    let changed = try json.parse(Data(#"{"seq":8,"at":1000,"probe":{"degrees":"error"}}"#.utf8))
    try verifyInput(changed?.flags.contains("clock discontinuity") == true && changed?.flags.contains("type changed") == true, "clock reset and schema change")
    p = .preset("Six-axis IMU")
    let motion = try SensorParser(p).parse(Data(#"{"ax":1,"ay":2,"az":3,"gx":4,"gy":5,"gz":6}"#.utf8))
    try verifyInput(motion?.values.count == 6 && motion?.units["GY"] == "°/s" && motion?.raw == nil, "motion and raw opt-in")
    p.transport = .udp
    p.endpoint = "0.0.0.0:8000"
    try verifyInput((try? p.validate()) == nil, "UDP external opt-in")
    p.network = true
    try p.validate()
    p.transport = .pi
    p.endpoint = "example.invalid; echo invalid"
    try verifyInput((try? p.validate()) == nil, "SSH alias validation")
    p.transport = .http
    p.endpoint = "https://example.invalid/?access_token=sample"
    try verifyInput((try? p.validate()) == nil, "credential in URL")
}

private func testGPS(_ directory: URL) throws {
    let nmea = URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("Tests/Fixtures/receiver.nmea")
    let p = SourceProfile.file(nmea)
    var rows = [Frame]()
    let failures = try SourceAdapter.readFile(p) { rows.append($0) }
    try verifyInput(rows.map { $0.time } == [0, 1, 2, 3] && failures == 0, "NMEA day rollover")
    try verifyInput(rows[2].values["Latitude"] == nil && rows[2].values["Longitude"] == nil &&
                    rows[2].flags.contains("invalid fix"), "invalid fix must not create a point")
    try verifyInput(rows[1].values["HDOP"] == 0.9 && rows[1].values["Altitude"] == 15 &&
                    rows[1].values["Satellites"] == 8 && rows[0].values["Course"] == 123, "NMEA quality")
    var undated = SourceProfile.preset("NMEA GPS")
    undated.transport = .file
    let lateDate = try SensorParser(undated)
    let rowsAfterGGA = try String(contentsOf: nmea).split(separator: "\n").dropFirst()
    let aligned = try rowsAfterGGA.compactMap { try lateDate.parse(Data($0.utf8)) }
    try verifyInput(aligned.map { $0.time } == [0, 1, 2] && lateDate.fileOrigin.map(utcString) == "2026-01-16T00:00:00.000Z", "RMC after undated GGA")
    let bad = Data("$GPGGA,000001.000,,,,,0,00,99.99,,,,,,*00".utf8)
    let parser = try SensorParser(p)
    try verifyInput((try? parser.parse(bad)) == nil, "bad checksum")
    let path = directory.appendingPathComponent("input.jsonl")
    try Data("{\"utc\":\"2026-01-15T12:00:00.000Z\",\"a\":1}\n{\"utc\":\"2026-01-15T12:00:01.500Z\",\"a\":2}\n{\"a\":".utf8).write(to: path)
    let profile = SourceProfile.file(path)
    rows = []
    let errors = try SourceAdapter.readFile(profile) { rows.append($0) }
    let start = try SourceAdapter.fileStart(profile)
    try verifyInput(start.map(utcString) == "2026-01-15T12:00:00.000Z" && rows.last?.time == 1.5 && errors == 1, "ISO time and truncated import")
}

private func testPi() throws {
    var clock = ArrivalClock()
    _ = clock.observe(stamp: 100, arrival: 0)
    _ = clock.observe(stamp: 120.002, arrival: 20)
    try verifyInput(abs(clock.driftPPM - 100) < 0.1 && clock.jitter > 0, "observed drift")
    var exchange = PiExchange()
    for i in 0...3 {
        let t = Double(i) * 10
        let wall = exchange.ping(wall: 2500 + t, local: 100 + t)
        exchange.pong(wall, utc: 1000 + t * 1.0001, local: 100.010 + t)
    }
    var frame = Frame(source: "Pi", seq: 1, values: [:], received: 135)
    exchange.align(&frame, utc: 1030.003)
    try verifyInput(abs((frame.inferredReceive ?? 0) - 130.005) < 1e-4 && (frame.uncertainty ?? 0) > 0.005, "Pi midpoint and uncertainty")
    let p = SourceProfile.preset("Raspberry Pi")
    let sink = SampleSink()
    let adapter = SourceAdapter(p, onFrame: sink.push, onStatus: sink.status)
    adapter.parser = try SensorParser(p)
    try adapter.receivePi(Data(#"{"type":"sample","seq":77,"utc":1770000000,"values":{"cpu":15.5,"uptime":9},"unavailable":["temperature"]}"#.utf8))
    try adapter.receivePi(Data(#"{"type":"serial","seq":78,"utc":1770000000.01,"line":"{\"voltage\":4.9}"}"#.utf8))
    try verifyInput(sink.frames.first?.seq == 77 && sink.frames.first?.units["cpu"] == "%" &&
                    sink.frames.last?.values["voltage"] == 4.9, "health and serial wire records")
}

private func testSerial() throws {
    var master: Int32 = -1, slave: Int32 = -1
    var name = [CChar](repeating: 0, count: 1024)
    try verifyInput(openpty(&master, &slave, &name, nil, nil) == 0, "PTY allocation")
    defer { if master >= 0 { close(master) }; if slave >= 0 { close(slave) } }
    var p = SourceProfile.preset("JSON sensor")
    p.endpoint = String(cString: name)
    let sink = SampleSink()
    let source = SourceAdapter(p, onFrame: sink.push, onStatus: sink.status)
    source.start()
    defer { source.stop() }
    try sink.wait("busy PTY detection") { sink.errors.contains { $0.contains("in use") } }
    close(slave)
    slave = -1
    try sink.wait("serial retry + fragmented record") {
        if !sink.frames.isEmpty { return true }
        _ = Darwin.write(master, "{\"a\":", 5)
        usleep(2000)
        _ = Darwin.write(master, "42}\n", 4)
        usleep(40000)
        return false
    }
    try verifyInput(sink.frames.first?.values["a"] == 42, "PTY serial payload")
    close(master)
    master = -1
    try sink.wait("PTY disconnect") { sink.errors.contains { $0.contains("disconnected") } }
}

/// The kernel selects one ephemeral loopback port for each fixture.
private func ephemeral(_ type: Int32) throws -> (Int32, sockaddr_in) {
    let fd = Darwin.socket(AF_INET, type, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    var length = socklen_t(address.sin_len)
    let success = withUnsafeMutablePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            bind(fd, $0, length) == 0 && getsockname(fd, $0, &length) == 0
        }
    }
    if !success { close(fd); throw Problem("Cannot bind loopback.") }
    return (fd, address)
}

private func testUDP() throws {
    var (fd, address) = try ephemeral(SOCK_DGRAM)
    close(fd)
    fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
    defer { close(fd) }
    var p = SourceProfile.preset("JSON sensor")
    p.transport = .udp
    p.endpoint = "127.0.0.1:\(address.sin_port.bigEndian)"
    let sink = SampleSink()
    let source = SourceAdapter(p, onFrame: sink.push, onStatus: sink.status)
    source.start()
    defer { source.stop() }
    let size = socklen_t(address.sin_len)
    try sink.wait("UDP datagram") {
        if sink.frames.first?.values["a"] == 42 { return true }
        withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = sendto(fd, "{\"a\":42}", 8, 0, $0, size)
            }
        }
        return false
    }
}

private func testStream(_ transport: Transport) throws {
    let (listener, address) = try ephemeral(SOCK_STREAM)
    defer { close(listener) }
    try verifyInput(listen(listener, 2) == 0, "test listener")
    var p = SourceProfile.preset("JSON sensor")
    p.transport = transport
    let scheme = transport == .http ? "http" : transport == .mqtt ? "mqtt" : "ws"
    p.endpoint = "\(scheme)://127.0.0.1:\(address.sin_port.bigEndian)"
    p.topic = "lab"
    p.interval = 0.2
    let sink = SampleSink()
    let source = SourceAdapter(p, secret: "", onFrame: sink.push, onStatus: sink.status)
    let row = Data("{\"a\":42}".utf8)
    source.start()
    defer { source.stop() }
    let start = monotonic()
    for attempt in 0..<(transport == .http ? 2 : 1) {
        var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        try verifyInput(poll(&ready, 1, 8000) > 0, scheme + " listener " + sink.errors.joined())
        let peer = accept(listener, nil, nil)
        try verifyInput(peer >= 0, "loopback accept")
        defer { close(peer) }
        _ = fcntl(peer, F_SETNOSIGPIPE, 1)
        func readPacket(_ web: Bool) throws -> Data {
            var packet = Data()
            while packet.count < 8192 {
                var ready = pollfd(fd: peer, events: Int16(POLLIN), revents: 0)
                guard poll(&ready, 1, 4000) > 0 else { throw Problem("Missing client data " + scheme) }
                var buffer = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(peer, &buffer, buffer.count)
                if n <= 0 { throw Problem("Test client disconnected.") }
                packet.append(contentsOf: buffer.prefix(n))
                if web && packet.range(of: Data("\r\n\r\n".utf8)) != nil { return packet }
                if !web && packet.count >= 2 && packet.count >= Int(packet[1]) + 2 { return packet }
            }
            throw Problem("Unexpected client request.")
        }
        func sendBytes(_ data: Data) throws {
            let n = data.withUnsafeBytes { Darwin.write(peer, $0.baseAddress, $0.count) }
            try verifyInput(n == data.count, "fixture send")
        }
        if transport == .mqtt {
            let connect = try readPacket(false)
            try verifyInput(connect.first == 0x10, "MQTT CONNECT")
            try sendBytes(Data([0x20, 2, 0, 0]))
            let subscribe = try readPacket(false)
            try verifyInput(subscribe == Data([0x82, 8, 0, 1, 0, 3, 108, 97, 98, 0]), "MQTT SUBSCRIBE")
            try sendBytes(Data([0x90, 3, 0, 1, 0, 0x30]))
            try sendBytes(Data([13, 0, 3, 108, 97, 98]) + row)
        } else {
            let request = String(decoding: try readPacket(true), as: UTF8.self)
            try verifyInput(request.hasPrefix("GET "), "read-only GET")
            if transport == .http {
                if attempt == 0 {
                    try sendBytes(Data("HTTP/1.1 429 Busy\r\nConnection: close\r\nRetry-After: 1\r\nContent-Length: 0\r\n\r\n".utf8))
                    continue
                }
                try verifyInput(monotonic() - start >= 0.9 && sink.errors.contains { $0.contains("429") }, "Retry-After delay")
                try sendBytes(Data("HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n".utf8) + row)
            } else {
                guard let key = request.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("sec-websocket-key:") }) else {
                    throw Problem("Missing WebSocket handshake key.")
                }
                let challenge = key.dropFirst(18).trimmingCharacters(in: .whitespaces) + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
                let answer = Data(Insecure.SHA1.hash(data: Data(challenge.utf8))).base64EncodedString()
                try sendBytes(Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(answer)\r\n\r\n".utf8))
                try sendBytes(Data([0x81, 8]) + row)
            }
        }
        try sink.wait(scheme + " sample") { sink.frames.first?.values["a"] == 42 }
    }
}

func adapterTests(_ root: URL) throws {
    try testFraming()
    try testGPS(root)
    try testPi()
    print("PASS framing, CSV/JSON, calibration, NMEA rollover, missing values, clock drift, Pi wire protocol")
    try testSerial()
    print("PASS busy PTY, serial fragmentation, reconnect and disconnect")
    try testUDP()
    try testStream(.http)
    try testStream(.webSocket)
    try testStream(.mqtt)
    print("PASS UDP, HTTP retry and WebSocket, MQTT 3.1.1 loopback protocol fixtures")
}
