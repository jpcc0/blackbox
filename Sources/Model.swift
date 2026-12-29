import Foundation
import Darwin

struct Problem: LocalizedError {
    let text: String
    init(_ text: String) { self.text = text }
    var errorDescription: String? { text }
}

func monotonic() -> Double {
    Double(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)) / 1e9
}

struct Frame {
    var source: String
    var seq: Int64
    var values: [String:Double]
    var labels: [String:String] = [:]
    var units: [String:String] = [:]
    var time: Double? = nil
    var stamp: String? = nil
    var stampUnit: String = ""
    var received: Double = monotonic()
    var uncertainty: Double? = nil
    var flags: String = ""
    var raw: Data? = nil
    var calibration: String = "1"
    var inferredReceive: Double? = nil
    var missingFields: [String] = []
}

struct Channel: Codable, Hashable {
    var id: Int
    var source, name, unit, calibration: String
    var categorical: Bool
    var key: String { source + " • " + name }
    var coordinate: Bool { ["lat","lon","lng","latitude","longitude"].contains(name.lowercased()) }
}

struct Mark: Codable, Identifiable {
    var id = UUID()
    var time: Double
    var title: String
    var kind = "marker"
    var source = ""
    var end: Double? = nil
    var utc: String? = nil
    var channel: String? = nil
}

struct Annotations: Codable {
    var tags = ""
    var notes = ""
    var marks: [Mark] = []
    var offsets: [String:Double] = [:]
    var usbOffset = 0.0
    var usbUncertainty: Double? = nil
    var title: String?
}

struct Manifest: Codable {
    var version = 1
    var id = UUID()
    var name: String
    var utc: Date
    var anchor: Double
    var duration = 0.0
    var state = "Recording"
    var channels: [Channel] = []
    var marks: [Mark] = []
    var count = 0
    var missing = 0
    var duplicates = 0
    var late = 0
    var dropped = 0
    var maxCommitMS = 0.0
    var checksum: String?
    var demo = false
    var originRange: [Double]?
}

struct Sample {
    var t: Double
    var y: Double?
    var label: String?
    var seq: Int64
    var stamp: String?
    var stampUnit: String
    var received: Double
    var uncertainty: Double?
    var flags: String
    var raw: Data?
}

let files = FileManager.default

func writeJSON<T: Encodable>(_ value: T, _ url: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
    try encoder.encode(value).write(to: url, options: .atomic)
}

func readJSON<T: Decodable>(_ url: URL) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
}

func utcString(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
    return f.string(from: date)
}

func decimal(_ n: Double, _ places: Int = 2) -> String {
    String(format: "%.*f",places,n)
}

func elapsed(_ t: Double) -> String {
    guard t.isFinite && abs(t) < 1e10 else { return "—" }
    let v = Int((abs(t)*100).rounded())
    return (t < 0 ? "−" : "") + String(format:"%02d:%02d.%02d",v/6000,(v/100)%60,v%100)
}
