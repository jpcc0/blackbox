import Foundation
import Network

/// Ephemeral GETs and WebSocket handshakes stay on the configured origin.
/// Accumulate at most one bounded response on URLSession's serial delegate queue.
private final class WebInput: NSObject, URLSessionDataDelegate {
    weak var owner: SourceAdapter?
    let epoch: Int
    private var body = Data()
    private var large = false

    init(_ adapter: SourceAdapter) {
        owner = adapter
        epoch = adapter.epoch
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard body.count + data.count <= WireFrames.lineLimit else {
            large = true
            dataTask.cancel()
            return
        }
        body.append(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard !(task is URLSessionWebSocketTask), let adapter = owner else { return }
        let response = task.response as? HTTPURLResponse
        let payload = body
        let exceeded = large
        body = Data()
        large = false
        adapter.queue.async { [epoch, weak adapter] in
            guard let adapter, adapter.epoch == epoch else { return }
            if exceeded { adapter.countLoss(); adapter.retry("HTTP body exceeds 64 KiB. Narrow the feed."); return }
            guard let response, error == nil else {
                adapter.retry("HTTP request failed. Check TLS, network and timeout.")
                return
            }
            guard (200..<300).contains(response.statusCode) else {
                adapter.retry("HTTP \(response.statusCode). Check access or server limits.",
                              after: Self.delay(response.value(forHTTPHeaderField: "Retry-After")))
                return
            }
            adapter.packet(payload)
            adapter.queue.asyncAfter(deadline: .now() + adapter.profile.interval) { [weak adapter] in
                guard let adapter, adapter.epoch == epoch else { return }
                adapter.poll()
            }
        }
    }

    private static func delay(_ header: String?) -> Double? {
        guard let header else { return nil }
        if let seconds = Double(header), seconds.isFinite { return max(0, seconds) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss z"
        return f.date(from: header)?.timeIntervalSinceNow
    }
}

extension SourceAdapter {
    private func request() -> URLRequest? {
        guard let url = URL(string: profile.endpoint) else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: profile.timeout)
        if let token = secret, !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        return request
    }

    func web() throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = profile.timeout
        if profile.transport == .http { config.timeoutIntervalForResource = profile.timeout }
        let session = URLSession(configuration: config, delegate: WebInput(self), delegateQueue: nil)
        client = session
        if profile.transport == .http {
            poll()
        } else {
            guard let request = request() else { throw Problem("Invalid WebSocket URL.") }
            let task = session.webSocketTask(with: request)
            task.maximumMessageSize = WireFrames.lineLimit
            socket = task
            task.resume()
            next(task)
        }
    }

    func poll() {
        guard let request = request() else { report("Invalid HTTP URL."); return }
        client?.dataTask(with: request).resume()
    }

    private func next(_ task: URLSessionWebSocketTask) {
        let token = epoch
        task.receive { [weak self] result in
            self?.queue.async { [weak self] in
                guard let self, self.epoch == token else { return }
                switch result {
                case .success(.data(let bytes)): self.packet(bytes)
                case .success(.string(let text)): self.packet(Data(text.utf8))
                default:
                    self.retry("WebSocket disconnected. Check TLS and the endpoint.")
                    return
                }
                self.next(task)
            }
        }
    }
}

/// MQTT 3.1.1 subscriber. Sends CONNECT, a single literal QoS 0 SUBSCRIBE,
/// and keepalive PINGREQ. It cannot publish or acknowledge equipment commands.
final class MQTTSubscriber {
    private let connection: NWConnection
    private weak var owner: SourceAdapter?
    private let epoch: Int
    private var bytes = [UInt8]()
    private var connected = false
    private var subscribed = false
    private var lastResponse = monotonic()

    init(_ adapter: SourceAdapter) throws {
        let p = adapter.profile
        guard let url = URL(string: p.endpoint), let host = url.host else { throw Problem("Invalid broker URL.") }
        let secure = url.scheme?.lowercased() == "mqtts"
        guard let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? (secure ? 8883 : 1883))) else {
            throw Problem("Invalid MQTT port.")
        }
        if !(adapter.secret ?? "").isEmpty && p.username.isEmpty { throw Problem("Enter an MQTT username with the password.") }
        owner = adapter
        epoch = adapter.epoch
        connection = NWConnection(host: .init(host), port: port, using: secure ? .tls : .tcp)
    }

    func start() {
        guard let owner else { return }
        connection.stateUpdateHandler = { [weak self] state in
            guard let self, let source = self.owner, source.epoch == self.epoch else { return }
            switch state {
            case .ready:
                self.login(source)
                self.read()
                self.keepalive()
            case .failed, .waiting: source.retry("MQTT connection failed. Check TLS and broker address.")
            default: break
            }
        }
        connection.start(queue: owner.queue)
        owner.queue.asyncAfter(deadline: .now() + owner.profile.timeout) { [weak self] in
            guard let self, !self.subscribed else { return }
            self.fail("MQTT subscription timed out.")
        }
    }

    func stop() { connection.cancel() }

    private func fail(_ message: String) {
        guard let owner, owner.epoch == epoch else { return }
        owner.retry(message)
    }

    private func field(_ value: String) -> [UInt8] {
        let text = Array(value.utf8)
        return [UInt8(text.count >> 8), UInt8(text.count & 255)] + text
    }

    private func login(_ source: SourceAdapter) {
        var flags: UInt8 = 2
        var payload = field("bb" + String(source.profile.id.uuidString.replacingOccurrences(of: "-", with: "").prefix(19)))
        if !source.profile.username.isEmpty { flags |= 128; payload += field(source.profile.username) }
        if let password = source.secret, !password.isEmpty { flags |= 64; payload += field(password) }
        send(0x10, field("MQTT") + [4, flags, 0, 30] + payload)
    }

    private func send(_ type: UInt8, _ payload: [UInt8]) {
        var data = Data([type])
        var n = payload.count
        repeat {
            let chunk = UInt8(n % 128)
            n /= 128
            data.append(n == 0 ? chunk : chunk | 128)
        } while n != 0
        data.append(contentsOf: payload)
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
            if error != nil { self?.fail("MQTT connection closed.") }
        })
    }

    private func keepalive() {
        owner?.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
            guard let self, self.owner?.epoch == self.epoch else { return }
            if monotonic() - self.lastResponse > 45 { self.fail("MQTT broker stopped responding."); return }
            if self.connected { self.send(0xC0, []) }
            self.keepalive()
        }
    }

    private func read() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, done, error in
            guard let self, let source = self.owner, source.epoch == self.epoch else { return }
            if let data {
                self.bytes.append(contentsOf: data)
                do { try self.consume(source) }
                catch { self.fail("MQTT rejected or malformed packet. Check credentials and topic."); return }
            }
            if done || error != nil { self.fail("MQTT disconnected."); return }
            self.read()
        }
    }

    private func consume(_ source: SourceAdapter) throws {
        let invalid = Problem("Protocol error")
        while bytes.count >= 2 {
            var length = 0, i = 1, factor = 1
            while true {
                guard i <= 4 else { throw invalid }
                guard i < bytes.count else { return }
                let b = bytes[i]
                length += Int(b & 0x7f) * factor
                guard length <= WireFrames.lineLimit else { throw invalid }
                factor *= 128
                i += 1
                if b & 128 == 0 { break }
            }
            guard bytes.count >= i + length else { return }
            let type = bytes[0]
            let payload = Array(bytes[i..<(i + length)])
            bytes.removeFirst(i + length)
            lastResponse = monotonic()
            switch type {
            case 0x20:
                guard !connected, payload == [0, 0] else { throw invalid }
                connected = true
                send(0x82, [0, 1] + field(source.profile.topic) + [0])
            case 0x90:
                guard connected, payload == [0, 1, 0] else { throw invalid }
                subscribed = true
            case 0x30, 0x31:
                let topic = field(source.profile.topic)
                guard subscribed, payload.starts(with: topic) else { throw invalid }
                source.packet(Data(payload.dropFirst(topic.count)))
            case 0xD0:
                guard payload.isEmpty else { throw invalid }
            default: throw invalid
            }
        }
    }
}
