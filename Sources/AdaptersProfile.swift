import Foundation
import Security

enum Transport: String, CaseIterable, Codable {
    case serial = "Serial", http = "HTTP", webSocket = "WebSocket"
    case udp = "UDP", mqtt = "MQTT", pi = "SSH", file = "File"
}

enum DataFormat: String, CaseIterable, Codable {
    case nmea = "NMEA", json = "JSON Lines", csv = "CSV", binary = "Binary"
}

struct SourceProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    var name = "GPS"
    var transport = Transport.serial
    var format = DataFormat.nmea
    var endpoint = ""
    var preserveRaw = false
    var fields = ""
    var baud = 9600
    var parity = "None"
    var bits = 8
    var stops = 1
    var flow = "None"
    var delimiter = "LF"
    var network = false
    var interval = 1.0
    var timeout = 10.0
    var topic = ""
    var username = ""
    var timestampKey = ""
    var timeUnit = "s"
    var sequenceKey = ""

    static let presets = ["NMEA GPS", "JSON sensor", "CSV sensor", "Raspberry Pi", "HTTP telemetry",
                          "Temperature", "Voltage", "Vibration", "Six-axis IMU"]

    static func preset(_ preset: String) -> SourceProfile {
        var p = SourceProfile()
        p.name = preset
        p.format = .json
        p.baud = 115200
        switch preset {
        case "NMEA GPS": p.format = .nmea; p.baud = 9600
        case "CSV sensor": p.format = .csv; p.fields = "1,Temperature,°C\n2,Voltage,V"
        case "Raspberry Pi": p.transport = .pi
        case "HTTP telemetry": p.transport = .http
        case "Temperature": p.fields = "temperature,Temperature,°C"
        case "Voltage": p.fields = "voltage,Voltage,V"
        case "Vibration": p.fields = "vibration,Vibration,g"
        case "Six-axis IMU":
            p.fields = ["ax", "ay", "az", "gx", "gy", "gz"].map {
                "\($0),\($0.uppercased()),\($0.first == "a" ? "g" : "°/s")"
            }.joined(separator: "\n")
        default: break
        }
        return p
    }

    static func file(_ url: URL) -> SourceProfile {
        var p = SourceProfile()
        p.transport = .file
        p.endpoint = url.path
        p.name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
        switch url.pathExtension.lowercased() {
        case "csv": p.format = .csv
        case "nmea", "gps": p.format = .nmea
        default: p.format = .json
        }
        return p
    }

    static func serialPaths() -> [String] {
        let paths = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
        return paths.filter { $0.hasPrefix("cu.") }.sorted().map { "/dev/" + $0 }
    }

    func validate() throws {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 128 else {
            throw Problem("Choose a source name with 1–128 characters.")
        }
        guard !endpoint.isEmpty, endpoint.utf8.count <= 4096,
              endpoint.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw Problem("Choose a device or enter an endpoint.")
        }
        guard (0.1...86400).contains(interval), (0.1...300).contains(timeout) else {
            throw Problem("Use a 0.1–86400 s interval and a 0.1–300 s timeout.")
        }
        switch transport {
        case .serial:
            guard endpoint.range(of: "^/dev/(cu\\.[^/]+|ttys[0-9]+)$", options: .regularExpression) != nil else {
                throw Problem("Select a local /dev/cu.* serial device.")
            }
            guard (50...4_000_000).contains(baud), (5...8).contains(bits), (1...2).contains(stops),
                  ["None", "Odd", "Even"].contains(parity), ["None", "RTS/CTS", "XON/XOFF"].contains(flow),
                  ["LF", "CR", "CRLF"].contains(delimiter) else { throw Problem("Check the serial format.") }
        case .http, .webSocket, .mqtt:
            let schemes = transport == .http ? ["http", "https"] : transport == .webSocket ? ["ws", "wss"] : ["mqtt", "mqtts"]
            guard let url = URLComponents(string: endpoint), let scheme = url.scheme?.lowercased(),
                  schemes.contains(scheme), !(url.host ?? "").isEmpty, url.url != nil,
                  url.user == nil, url.password == nil, url.fragment == nil, (1...65535).contains(url.port ?? 1)
            else { throw Problem("Use a valid \(schemes.joined(separator: " or ")) URL without credentials.") }
            let sensitive = ["key", "token", "auth", "secret", "password", "signature", "credential"]
            if url.queryItems?.contains(where: { item in sensitive.contains { item.name.lowercased().contains($0) } }) == true {
                throw Problem("Remove credentials from the URL. Use the Keychain field for a bearer token.")
            }
            if transport == .mqtt {
                guard !topic.isEmpty, topic.utf8.count < 4096, username.utf8.count < 4096,
                      !topic.contains("#"), !topic.contains("+"), !topic.contains("\0"), !username.contains("\0"),
                      url.query == nil, ["", "/"].contains(url.path)
                else { throw Problem("Specify one exact MQTT topic and a broker URL without a path.") }
            }
        case .udp:
            _ = try udpAddress()
        case .pi:
            guard endpoint.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,252}$", options: .regularExpression) != nil else {
                throw Problem("Enter a single trusted SSH alias from your SSH configuration.")
            }
        case .file:
            guard endpoint.hasPrefix("/") else { throw Problem("Choose a local file.") }
        }
        _ = try SensorParser(self)
    }

    func udpAddress() throws -> sockaddr_in {
        let parts = endpoint.split(separator: ":")
        var address = sockaddr_in()
        let host = parts.first == "localhost" ? "127.0.0.1" : String(parts.first ?? "")
        guard parts.count == 2, let port = UInt16(parts[1]), port > 0,
              inet_pton(AF_INET, host, &address.sin_addr) == 1 else {
            throw Problem("Use IPv4 address:port, for example 127.0.0.1:8010.")
        }
        guard host.hasPrefix("127.") || network else {
            throw Problem("Enable network listening to bind outside loopback.")
        }
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        return address
    }
}

enum SourceSecrets {
    private static func query(_ id: UUID) -> [String:Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "Blackbox source",
         kSecAttrAccount as String: id.uuidString]
    }

    static func save(_ value: String, for id: UUID) throws {
        var item = query(id)
        var status: OSStatus
        if value.isEmpty {
            status = SecItemDelete(item as CFDictionary)
            if status == errSecItemNotFound { return }
        } else {
            let data = [kSecValueData as String: Data(value.utf8)]
            status = SecItemUpdate(item as CFDictionary, data as CFDictionary)
            if status == errSecItemNotFound {
                item.merge(data) { _, new in new }
                status = SecItemAdd(item as CFDictionary, nil)
            }
        }
        guard status == errSecSuccess else { throw Problem("Keychain declined the save (\(status)). Unlock your login keychain.") }
    }

    static func get(_ id: UUID) throws -> String? {
        var item = query(id)
        item[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(item as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data else {
            throw Problem("Keychain access failed (\(status)). Unlock your login keychain.")
        }
        return String(data: bytes, encoding: .utf8)
    }
}
