import Foundation
import Darwin
import Network

/// One serial execution context per subscription. Every callback from network
/// tasks carries an epoch so delayed callbacks cannot tear down a reconnection.
final class SourceAdapter {
    let profile: SourceProfile
    let queue = DispatchQueue(label: "Blackbox.input", qos: .userInitiated)
    let onFrame: (Frame) -> Void
    private let onStatus: (String) -> Void
    private let onLoss: ((Int) -> Void)?
    private var rejected = 0
    private let context = DispatchSpecificKey<Bool>()
    private let closed = DispatchGroup()
    private(set) var secret: String?
    private var pending = WireFrames(SourceProfile())
    var parser: SensorParser?
    private var status = ""
    private var active = false
    private var failures = 0
    private(set) var epoch = 0
    private var descriptor: DispatchSourceRead?
    var client: URLSession?
    var socket: URLSessionWebSocketTask?
    var mqtt: MQTTSubscriber?
    private var process: Process?
    private var stdinPipe: Pipe?
    private var piClock = PiExchange()
    private var cursor: Int64 = 0

    init(_ profile: SourceProfile, secret: String? = nil,
         onFrame: @escaping (Frame) -> Void, onStatus: @escaping (String) -> Void,
         onLoss: ((Int) -> Void)? = nil) {
        self.profile = profile
        self.secret = secret
        self.onFrame = onFrame
        self.onStatus = onStatus
        self.onLoss = onLoss
        queue.setSpecific(key: context, value: true)
    }

    func start() {
        queue.async { [weak self] in
            guard let self, !self.active else { return }
            do {
                try self.profile.validate()
                self.parser = try SensorParser(self.profile)
                if [.http, .webSocket, .mqtt].contains(self.profile.transport) {
                    if self.secret == nil { self.secret = try SourceSecrets.get(self.profile.id) }
                    if let secret = self.secret, !secret.isEmpty {
                        guard let url = URL(string: self.profile.endpoint),
                              ["https", "wss", "mqtts"].contains(url.scheme?.lowercased() ?? "") ||
                              ["localhost", "127.0.0.1", "::1", "[::1]"].contains(url.host ?? "") else {
                            throw Problem("Use TLS before sending credentials beyond loopback.")
                        }
                        guard secret.utf8.count < 4096, secret.rangeOfCharacter(from: .controlCharacters) == nil else {
                            throw Problem("Invalid credential format.")
                        }
                    }
                }
                self.active = true
                self.open()
            } catch { self.report(error.localizedDescription) }
        }
    }

    func stop() {
        // Give preview's descriptor a chance to close before a recording
        // immediately subscribes, without blocking on a slow device.
        let completion = DispatchSemaphore(value: 0)
        queue.async {
            self.active = false
            self.close()
            self.closed.notify(queue: self.queue) { completion.signal() }
        }
        if [.serial, .udp].contains(profile.transport), DispatchQueue.getSpecific(key: context) == nil {
            _ = completion.wait(timeout: .now() + 0.05)
        }
    }

    deinit { close() }

    private func close() {
        flushLosses()
        epoch += 1
        descriptor?.cancel()
        descriptor = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        client?.invalidateAndCancel()
        client = nil
        mqtt?.stop()
        mqtt = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        try? stdinPipe?.fileHandleForWriting.close()
        stdinPipe = nil
    }

    private func open() {
        guard active else { return }
        epoch += 1
        pending = WireFrames(profile)
        do {
            switch profile.transport {
            case .serial: try serial()
            case .udp: try udp()
            case .pi: try ssh()
            case .http, .webSocket: try web()
            case .mqtt:
                let broker = try MQTTSubscriber(self)
                mqtt = broker
                broker.start()
            case .file:
                let rejected = try Self.readFile(profile, maximumRows: 5000, onFrame: onFrame)
                if rejected > 0 { report("\(rejected) malformed or incomplete records skipped.") }
            }
        } catch {
            if profile.transport == .file { report(error.localizedDescription) }
            else { retry(error.localizedDescription) }
        }
    }

    func countLoss(_ n: Int = 1) {
        guard onLoss != nil else { return }
        if rejected == 0 {
            queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in self?.flushLosses() }
        }
        rejected += n
    }

    private func flushLosses() {
        if rejected > 0 { onLoss?(rejected); rejected = 0 }
    }

    func report(_ message: String) {
        if status != message {
            status = message
            onStatus(message)
        }
    }

    func retry(_ issue: String, after suggested: Double? = nil) {
        guard active else { return }
        close()
        let current = epoch
        let delay = min(86400, max(pow(2, Double(min(6, failures))), suggested ?? 0))
        failures += 1
        report(issue + " Retrying in \(Int(delay.rounded(.up))) s.")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.epoch == current else { return }
            self.open()
        }
    }

    private func deliver(_ frame: Frame) {
        failures = 0
        report("")
        onFrame(frame)
    }

    func packet(_ data: Data) {
        if profile.transport == .http {
            receive(data)
        } else {
            var packet = WireFrames(profile)
            packet.feed(data, emit: receive)
            packet.finish(emit: receive)
            if packet.losses > 0 { countLoss(packet.losses); report("Malformed or oversized packet. Check framing.") }
        }
    }

    private func receive(_ line: Data) {
        do {
            if profile.transport == .pi { try receivePi(line) }
            else if let frame = try parser?.parse(line) { deliver(frame) }
        } catch let issue as Problem {
            countLoss()
            report(issue.text)
        } catch {
            countLoss()
            report("Invalid record. Check the payload format and field mapping.")
        }
    }

    static func fileStart(_ profile: SourceProfile) throws -> Date? {
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: profile.endpoint))
        defer { try? handle.close() }
        let parser = try SensorParser(profile)
        var frames = WireFrames(profile)
        let data = try handle.read(upToCount: WireFrames.lineLimit) ?? Data()
        func probe(_ line: Data) {
            if parser.fileOrigin == nil { _ = try? parser.parse(line) }
        }
        frames.feed(data, emit: probe)
        if data.count < WireFrames.lineLimit { frames.finish(emit: probe) }
        return parser.fileOrigin
    }

    static func readFile(_ profile: SourceProfile, maximumRows: Int = .max, onFrame: @escaping (Frame) -> Void) throws -> Int {
        try profile.validate()
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: profile.endpoint))
        defer { try? handle.close() }
        let parser = try SensorParser(profile)
        var frames = WireFrames(profile)
        var invalid = 0
        var rows = 0
        func row(_ data: Data) {
            guard rows < maximumRows else { return }
            rows += 1
            do {
                if let frame = try parser.parse(data) { onFrame(frame) }
            } catch { invalid += 1 }
        }
        while rows < maximumRows, let bytes = try handle.read(upToCount: 32 * 1024), !bytes.isEmpty {
            frames.feed(bytes, emit: row)
        }
        frames.finish(emit: row)
        return invalid + frames.losses
    }

    private func udp() throws {
        var address = try profile.udpAddress()
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw Problem("Cannot create UDP socket.") }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            Darwin.close(fd)
            throw Problem("Cannot bind UDP. Check that this local address is available and the port is free.")
        }
        try watch(fd, cleanup: { Darwin.close(fd) })
    }

    private func serial() throws {
        let path = profile.endpoint
        try ensureIdle(path)
        let fd = Darwin.open(path, O_RDONLY | O_NOCTTY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else {
            throw Problem("Cannot open serial input (\(String(cString: strerror(errno)))). Check permissions and close other monitors.")
        }
        var original = termios()
        // Darwin TIOCEXCL / TIOCNXCL are _IO('t', 13/14), unavailable to Swift's C importer.
        guard isatty(fd) == 1, tcgetattr(fd, &original) == 0, ioctl(fd, 0x2000740D) == 0 else {
            Darwin.close(fd)
            throw Problem("Cannot reserve the serial port. Close other monitors.")
        }
        let cleanup = {
            var saved = original
            _ = tcsetattr(fd, TCSANOW, &saved)
            _ = ioctl(fd, 0x2000740E)
            Darwin.close(fd)
        }
        var options = original
        cfmakeraw(&options)
        options.c_cflag = tcflag_t(CLOCAL | CREAD)
        options.c_cflag |= tcflag_t([CS5, CS6, CS7, CS8][profile.bits - 5])
        if profile.parity != "None" { options.c_cflag |= tcflag_t(PARENB) }
        if profile.parity == "Odd" { options.c_cflag |= tcflag_t(PARODD) }
        if profile.stops == 2 { options.c_cflag |= tcflag_t(CSTOPB) }
        if profile.flow == "RTS/CTS" { options.c_cflag |= tcflag_t(CCTS_OFLOW | CRTS_IFLOW) }
        if profile.flow == "XON/XOFF" { options.c_iflag |= tcflag_t(IXON | IXOFF) }
        let baud = speed_t(profile.baud)
        if cfsetspeed(&options, baud) != 0 || tcsetattr(fd, TCSANOW, &options) != 0 {
            // IOSSIOSPEED = _IOW('T', 2, speed_t) for nonstandard USB baud rates.
            var custom = baud
            guard cfsetspeed(&options, 9600) == 0, tcsetattr(fd, TCSANOW, &options) == 0,
                  ioctl(fd, 0x80085402, &custom) == 0 else {
                cleanup()
                throw Problem("Device rejected serial settings. Check the baud rate.")
            }
        }
        try watch(fd, cleanup: cleanup)
    }

    /// A nonexclusive open by terminal software does not necessarily set TIOCEXCL.
    /// Inspect only the selected node and its dial-in twin before touching termios.
    private func ensureIdle(_ path: String) throws {
        var paths = [path]
        if path.hasPrefix("/dev/cu.") {
            let twin = "/dev/tty." + path.dropFirst(8)
            if files.fileExists(atPath: twin) { paths.append(twin) }
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-n", "-P", "-t", "--"] + paths
        task.standardError = FileHandle.nullDevice
        let output = Pipe()
        task.standardOutput = output
        try task.run()
        let owners = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard owners.isEmpty else { throw Problem("Serial port in use. Close the other monitor.") }
    }

    private func watch(_ fd: Int32, cleanup: @escaping () -> Void) throws {
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else {
            cleanup()
            throw Problem("Cannot switch to nonblocking input.")
        }
        let input = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        descriptor = input
        let token = epoch
        closed.enter()
        input.setCancelHandler { [closed] in
            cleanup()
            closed.leave()
        }
        input.setEventHandler { [weak self] in
            guard let self, self.epoch == token else { return }
            var bytes = [UInt8](repeating: 0, count: self.profile.transport == .udp ? 65536 : 16384)
            let n = Darwin.read(fd, &bytes, bytes.count)
            if n < 0 && (errno == EWOULDBLOCK || errno == EINTR) { return }
            if n == 0 && self.profile.transport == .udp { return }
            guard n > 0 else {
                let action = self.profile.transport == .pi ? "Check SSH host verification and collector setup." : "Reconnect the source."
                if self.pending.unfinished { self.countLoss() }
                self.retry("Input disconnected. " + (self.pending.unfinished ? "Partial frame lost. " : "") + action)
                return
            }
            let data = Data(bytes.prefix(n))
            if self.profile.transport == .udp { self.packet(data) }
            else {
                let losses = self.pending.losses
                self.pending.feed(data, emit: self.receive)
                if self.pending.losses > losses {
                    self.countLoss(self.pending.losses - losses)
                    self.report("Rejected \(self.pending.losses - losses) corrupt or oversized frames.")
                }
            }
        }
        input.resume()
    }

    private func ssh() throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        task.arguments = ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
                          "-o", "ClearAllForwardings=yes", "-o", "ForwardAgent=no",
                          "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=3",
                          "--", profile.endpoint, ".local/bin/blackbox-pi stream --after \(cursor)"]
        let output = Pipe()
        let input = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        process = task
        stdinPipe = input
        piClock = PiExchange()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try watch(output.fileHandleForReading.fileDescriptor, cleanup: { try? output.fileHandleForReading.close() })
        ping()
    }

    private func ping() {
        let token = epoch
        let value = piClock.ping()
        do { try stdinPipe?.fileHandleForWriting.write(contentsOf: Data("{\"ping\":\(value)}\n".utf8)) }
        catch { retry("SSH timing exchange interrupted. Check the collector."); return }
        queue.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self, self.epoch == token else { return }
            self.ping()
        }
    }

    func receivePi(_ line: Data) throws {
        guard let record = try JSONSerialization.jsonObject(with: line) as? [String:Any],
              let type = record["type"] as? String, let utc = record["utc"] as? Double, utc.isFinite else {
            throw Problem("Malformed Pi record. Check the collector version.")
        }
        if type == "pong" {
            if let ping = record["ping"] as? Double { piClock.pong(ping, utc: utc) }
            return
        }
        guard let seq = record["seq"] as? Int64, seq > 0, seq < Int64.max else { throw Problem("Missing collector sequence.") }
        var frame = Frame(source: profile.name, seq: seq, values: [:])
        if type == "serial" {
            if let line = record["line"] as? String, let sensor = try parser?.parse(Data(line.utf8)) {
                frame = sensor
                frame.seq = seq
                if let stamp = sensor.stamp { frame.flag("sensor time \(stamp) \(sensor.stampUnit)") }
            } else {
                frame.labels["Serial"] = "Unavailable"
                frame.flag("serial loss")
            }
        } else if type == "sample", let values = record["values"] as? [String:Double], values.count <= 128 {
            for (key, value) in values where value.isFinite {
                frame.values[key] = value
                if key == "cpu" || key == "memory" { frame.units[key] = "%" }
                else if key == "temperature" || key.hasPrefix("thermal_") { frame.units[key] = "°C" }
                else { frame.units[key] = key == "uptime" ? "s" : "B" }
            }
            if let missing = record["unavailable"] as? [String], !missing.isEmpty {
                frame.flag("unavailable: " + missing.prefix(16).joined(separator: ", "))
            }
        } else { throw Problem("Unexpected Pi record.") }
        frame.stamp = String(utc)
        frame.stampUnit = "Unix s"
        if profile.preserveRaw { frame.raw = line }
        piClock.align(&frame, utc: utc)
        cursor = max(cursor, seq)
        deliver(frame)
    }
}

struct PiExchange {
    private var outstanding = 0.0
    private var sent = 0.0
    private var origin: (offset: Double, local: Double)?
    private var last: (offset: Double, local: Double)?
    private(set) var uncertainty: Double?
    private(set) var drift = 0.0

    mutating func ping(wall: Double = Date().timeIntervalSince1970, local: Double = monotonic()) -> Double {
        outstanding = wall
        sent = local
        return wall
    }

    mutating func pong(_ reply: Double, utc: Double, local: Double = monotonic()) {
        let travel = local - sent
        guard abs(reply - outstanding) < 0.0001, travel >= 0, travel <= 10 else { return }
        let middle = sent + travel / 2
        let observed = middle - utc
        let change = abs(observed - (last?.offset ?? observed))
        if change > 1 { origin = nil; drift = 0 }
        if let first = origin, middle - first.local > 10 {
            drift = (observed - first.offset) / (middle - first.local)
        } else if origin == nil { origin = (observed, middle) }
        uncertainty = travel / 2 + change + 0.001
        last = (observed, middle)
    }

    func align(_ frame: inout Frame, utc: Double) {
        guard let ref = last, let error = uncertainty, frame.received - ref.local < 30 else {
            frame.flag("SSH arrival • no recent exchange")
            return
        }
        let estimated = utc + ref.offset
        let age = abs(estimated - ref.local)
        let bound = error + age * max(0.0001, abs(drift))
        guard estimated <= frame.received + bound else { frame.flag("Pi clock jump"); return }
        frame.uncertainty = bound
        frame.inferredReceive = min(frame.received, estimated)
        frame.flag(String(format: "SSH midpoint • rate %+.0f ppm", drift * 1e6))
    }
}
