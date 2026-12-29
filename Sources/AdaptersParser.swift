import Foundation

/// Holds only one unfinished line/frame. Discard an entire oversized line before resuming.
struct WireFrames {
    static let lineLimit = 64 * 1024
    static let binaryLimit = 4096
    let binary: Bool
    let delimiter: UInt8
    let crlf: Bool
    private var pending = Data()
    private var discarded = false
    private var length = 0
    private(set) var losses = 0
    var unfinished: Bool { discarded || !pending.isEmpty }

    init(_ profile: SourceProfile) {
        binary = profile.format == .binary && profile.transport != .pi
        delimiter = profile.delimiter == "CR" ? 13 : 10
        crlf = profile.delimiter == "CRLF"
    }

    mutating func feed(_ bytes: Data, emit: (Data) throws -> Void) rethrows {
        for byte in bytes {
            if binary {
                if pending.isEmpty && byte != 0xAA { continue }
                if pending.count == 1 && byte != 0x55 {
                    if byte != 0xAA { pending.removeAll(keepingCapacity: true) }
                    continue
                }
                pending.append(byte)
                if pending.count == 4 {
                    length = Int(pending[2]) * 256 + Int(byte)
                    if !(1...Self.binaryLimit).contains(length) {
                        losses += 1
                        pending.removeAll(keepingCapacity: true)
                    }
                }
                if pending.count > 4 && pending.count == 4 + length {
                    let packet = Data(pending.dropFirst(4))
                    pending.removeAll(keepingCapacity: true)
                    try emit(packet)
                }
            } else if byte == delimiter {
                if !discarded {
                    if crlf && pending.last != 13 { losses += 1 }
                    else {
                        if delimiter == 10 && pending.last == 13 { pending.removeLast() }
                        if !pending.isEmpty { try emit(pending) }
                    }
                }
                pending.removeAll(keepingCapacity: true)
                discarded = false
            } else if !discarded {
                if pending.count == Self.lineLimit {
                    pending.removeAll(keepingCapacity: true)
                    discarded = true
                    losses += 1
                } else {
                    pending.append(byte)
                }
            }
        }
    }

    /// Unterminated final records can be valid in existing text files and packet transports.
    mutating func finish(emit: (Data) throws -> Void) rethrows {
        defer { pending.removeAll(); discarded = false }
        if !pending.isEmpty {
            if binary { losses += 1 }
            else { try emit(pending) }
        }
    }
}

private struct FieldSpec {
    var key: String
    var name: String
    var unit = ""
    var scale = 1.0
    var offset = 0.0

    static func parse(_ text: String) throws -> [FieldSpec] {
        var mappings = [FieldSpec]()
        var names = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let items = line.split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard items.count <= 5, let key = items.first, !key.isEmpty, key.count <= 128 else {
                throw Problem("Each field needs a key, then optional name, unit, scale and offset.")
            }
            let name = items.count > 1 && !items[1].isEmpty ? items[1] : key
            guard name.count <= 128, names.insert(name).inserted, names.count <= 128 else {
                throw Problem("Use distinct channel names. Map up to 128 fields per source.")
            }
            var field = FieldSpec(key: key, name: name)
            if items.count > 2 { field.unit = items[2] }
            if items.count > 3 && !items[3].isEmpty {
                guard let n = Double(items[3]), n.isFinite else { throw Problem("Enter a numeric scale.") }
                field.scale = n
            }
            if items.count > 4 && !items[4].isEmpty {
                guard let n = Double(items[4]), n.isFinite else { throw Problem("Enter a numeric offset.") }
                field.offset = n
            }
            mappings.append(field)
        }
        return mappings
    }
}

/// Tracks observed clock rate and residual transit variation without claiming absolute accuracy.
struct ArrivalClock {
    private var first: (Double, Double)?
    private var previous: (Double, Double)?
    private(set) var driftPPM = 0.0
    private(set) var jitter = 0.0

    mutating func observe(stamp: Double, arrival: Double) -> String {
        defer { previous = (stamp, arrival) }
        guard let last = previous, let start = first else {
            first = (stamp, arrival)
            return ""
        }
        let sampleDelta = stamp - last.0
        let arrivalDelta = arrival - last.1
        guard sampleDelta >= 0, abs(sampleDelta - arrivalDelta) < 5 else {
            first = (stamp, arrival)
            jitter = 0
            driftPPM = 0
            return "clock discontinuity"
        }
        jitter = jitter * 0.875 + abs(sampleDelta - arrivalDelta) * 0.125
        let span = arrival - start.1
        guard span >= 10 else { return "" }
        driftPPM = ((stamp - start.0) / span - 1) * 1e6
        return String(format: "rate %+.0f ppm • jitter %.1f ms", driftPPM, jitter * 1000)
    }
}

private func csvFields(_ line: String) throws -> [String] {
    var row: [String] = []
    var field = ""
    var quoted = false
    var closed = false
    for scalar in line {
        if scalar == "\"" {
            if quoted { quoted = false; closed = true }
            else if closed { field.append(scalar); quoted = true; closed = false }
            else if field.isEmpty { quoted = true }
            else { throw Problem("Unexpected CSV quote.") }
        } else if scalar == "," && !quoted {
            row.append(field)
            guard row.count < 256 else { throw Problem("Too many CSV columns.") }
            field = ""
            closed = false
        } else {
            if closed { throw Problem("Unexpected text after CSV quote.") }
            field.append(scalar)
        }
    }
    guard !quoted else { throw Problem("Unclosed CSV quote.") }
    row.append(field)
    return row
}

private func textValue(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let n = value as? NSNumber {
        return CFGetTypeID(n) == CFBooleanGetTypeID() ? (n.boolValue ? "true" : "false") : n.stringValue
    }
    return nil
}

private func lookup(_ key: String, in row: [String:Any]) -> String? {
    if let value = row[key] { return textValue(value) }
    var cursor: Any = row
    for part in key.split(separator: ".") {
        if let object = cursor as? [String:Any], let next = object[String(part)] { cursor = next }
        else if let array = cursor as? [Any], let index = Int(part), array.indices.contains(index) { cursor = array[index] }
        else { return nil }
    }
    return textValue(cursor)
}

extension Frame {
    mutating func flag(_ text: String) {
        guard !text.isEmpty else { return }
        if !flags.isEmpty { flags += " • " }
        flags += text
    }
}

final class SensorParser {
    let profile: SourceProfile
    private let fields: [FieldSpec]
    private var header: [String]?
    private var csvSeen = false
    private var count: Int64 = 0
    private var gps = NMEAClock()
    private var clock = ArrivalClock()
    private var baseline: Double?
    private var fileElapsed = 0.0
    private var lastTime: Double?
    private var priorTypes: [String:Bool] = [:]
    private var expected = Set<String>()
    private(set) var fileOrigin: Date?
    private var iso = ISO8601DateFormatter()
    private var fractional = ISO8601DateFormatter()

    init(_ profile: SourceProfile) throws {
        self.profile = profile
        fields = try FieldSpec.parse(profile.fields)
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    }

    func parse(_ line: Data) throws -> Frame? {
        guard !line.isEmpty, line.count <= WireFrames.lineLimit else { throw Problem("Invalid frame length.") }
        var frame = Frame(source: profile.name, seq: count + 1, values: [:])
        var stamp: Double?
        if profile.preserveRaw { frame.raw = line }
        if profile.format == .nmea {
            do { stamp = try gps.decode(line, frame: &frame) }
            catch NMEAClock.Issue.unsupported { return nil }
            if let shift = gps.newOrigin {
                if let start = baseline { baseline = start + shift }
                clock = ArrivalClock()
            }
        } else {
            var row = [String:Any]()
            var keys = [String]()
            switch profile.format {
            case .json:
                guard let object = try JSONSerialization.jsonObject(with: line) as? [String:Any],
                      object.count <= 256 else { throw Problem("Expected one JSON object with up to 256 fields.") }
                row = object
                keys = object.keys.sorted()
            case .binary:
                guard line.count <= WireFrames.binaryLimit else { throw Problem("Oversized binary frame.") }
                for (i, byte) in line.enumerated() { row[String(i + 1)] = NSNumber(value: byte) }
                keys = (1...min(128, line.count)).map { String($0) }
            case .csv:
                guard let s = String(data: line, encoding: .utf8) else { throw Problem("Invalid CSV encoding.") }
                let cells = try csvFields(s).map { $0.trimmingCharacters(in: .whitespaces) }
                if !csvSeen {
                    csvSeen = true
                    let namedKey = fields.contains { Int($0.key) == nil }
                    if namedKey || (!cells.isEmpty && cells.allSatisfy({ !$0.isEmpty && Double($0) == nil && $0.first?.isLetter == true })) {
                        guard Set(cells).count == cells.count, !cells.contains("") else { throw Problem("Invalid CSV header.") }
                        header = cells
                        return nil
                    }
                }
                for (i, c) in cells.enumerated() {
                    let key = String(i + 1)
                    row[key] = c
                    if let labels = header, labels.indices.contains(i) { row[labels[i]] = c; keys.append(labels[i]) }
                    else { keys.append(key) }
                }
            case .nmea: break
            }
            let timeKey = profile.timestampKey.isEmpty
                ? (["timestamp", "utc", "time", "t"].first { row[$0] != nil } ?? "") : profile.timestampKey
            if !timeKey.isEmpty, let text = lookup(timeKey, in: row) {
                frame.stamp = text
                frame.stampUnit = profile.timeUnit
                if profile.timeUnit != "ISO8601", let n = Double(text), n.isFinite {
                    var unit = profile.timeUnit
                    if profile.timestampKey.isEmpty {
                        if n >= 1e17 { unit = "ns" }
                        else if n >= 1e14 { unit = "us" }
                        else if n >= 1e11 { unit = "ms" }
                    }
                    frame.stampUnit = unit
                    stamp = n / (["ns": 1e9, "us": 1e6, "ms": 1e3][unit] ?? 1)
                } else if let date = fractional.date(from: text) ?? iso.date(from: text) {
                    frame.stampUnit = "ISO8601"
                    stamp = date.timeIntervalSince1970
                } else { frame.flag("invalid timestamp") }
            } else if !profile.timestampKey.isEmpty { frame.flag("missing timestamp") }
            if !profile.sequenceKey.isEmpty {
                guard let value = lookup(profile.sequenceKey, in: row), let seq = Int64(value), seq >= 0, seq < Int64.max else {
                    throw Problem("Missing or invalid source sequence.")
                }
                frame.seq = seq
            }
            let selected = fields.isEmpty
                ? keys.filter { $0 != timeKey && $0 != profile.sequenceKey }.prefix(128).map { FieldSpec(key: $0, name: $0) }
                : fields
            if !fields.isEmpty { frame.calibration = "v1 " + profile.fields }
            var missing = [String]()
            for field in selected {
                guard !field.name.isEmpty, field.name.count <= 128, priorTypes[field.name] != nil || priorTypes.count < 256 else { throw Problem("Invalid field name.") }
                guard let value = lookup(field.key, in: row), !value.isEmpty,
                      !["null", "na", "n/a", "nan", "inf", "-inf"].contains(value.lowercased()) else {
                    missing.append(field.name)
                    continue
                }
                if let number = Double(value) {
                    let calibrated = number * field.scale + field.offset
                    guard calibrated.isFinite else { missing.append(field.name); continue }
                    frame.values[field.name] = calibrated
                } else {
                    guard value.utf8.count <= 4096 else { throw Problem("Categorical value exceeds 4096 bytes.") }
                    frame.labels[field.name] = value
                }
                let numeric = frame.values[field.name] != nil
                if let was = priorTypes[field.name], was != numeric { frame.flag("type changed: " + field.name) }
                priorTypes[field.name] = numeric
                frame.units[field.name] = field.unit
            }
            guard !frame.values.isEmpty || !frame.labels.isEmpty else { throw Problem("No mapped values in this record.") }
            if fields.isEmpty {
                let present = Set(keys)
                missing += expected.subtracting(present).sorted()
                if expected.count < 256 { expected.formUnion(present) }
            }
            guard expected.count <= 256, priorTypes.count <= 256 else { throw Problem("Source schema exceeded 256 fields. Map specific fields.") }
            frame.missingFields = missing
            if !missing.isEmpty { frame.flag("missing: " + missing.prefix(8).joined(separator: ", ")) }
        }
        count += 1
        if profile.transport == .file {
            if let stamp = stamp, stamp.isFinite, abs(stamp) < 1e11 {
                if baseline == nil { baseline = stamp - fileElapsed }
                if fileOrigin == nil, let start = baseline, (315532800...4_102_444_800).contains(start) {
                    fileOrigin = Date(timeIntervalSince1970: start)
                }
                let candidate = stamp - (baseline ?? stamp)
                if candidate < 0 || candidate > 31536000 {
                    frame.flag("clock discontinuity • estimated")
                } else {
                    if let last = lastTime, candidate < last { frame.flag("clock discontinuity") }
                    fileElapsed = candidate
                }
            } else { frame.flag("estimated file cadence") }
            frame.time = fileElapsed
            lastTime = fileElapsed
            fileElapsed += profile.interval
        } else if let stamp = stamp {
            frame.flag(clock.observe(stamp: stamp, arrival: frame.received))
        }
        return frame
    }
}

private struct NMEAClock {
    enum Issue: Error { case unsupported }
    private var day = 0.0
    private var dated = false
    private var lastTOD: Double?
    private(set) var newOrigin: Double?

    private func coordinate(_ raw: String, _ sign: String, latitude: Bool) -> Double? {
        let degrees = latitude ? 2 : 3
        let directions = latitude ? ["N", "S"] : ["E", "W"]
        guard directions.contains(sign), raw.count >= degrees + 2,
              raw.prefix(degrees).allSatisfy({ $0.isNumber }),
              let d = Double(raw.prefix(degrees)), let m = Double(raw.dropFirst(degrees)),
              m >= 0, m < 60, d + m / 60 <= (latitude ? 90 : 180) else { return nil }
        return (sign == directions[1] ? -1 : 1) * (d + m / 60)
    }

    private func date(_ raw: String) throws -> Double {
        guard raw.count == 6, let day = Int(raw.prefix(2)), let month = Int(raw.dropFirst(2).prefix(2)),
              let yy = Int(raw.suffix(2)), raw.allSatisfy({ $0.isNumber }) else { throw Problem("Invalid NMEA date.") }
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = DateComponents(year: yy >= 80 ? 1900 + yy : 2000 + yy, month: month, day: day)
        guard parts.isValidDate(in: c), let date = c.date(from: parts) else { throw Problem("Invalid NMEA day.") }
        return date.timeIntervalSince1970
    }

    mutating func decode(_ line: Data, frame: inout Frame) throws -> Double? {
        newOrigin = nil
        guard line.count <= 1024, let sentence = String(data: line, encoding: .ascii),
              sentence.first == "$", sentence.dropLast(2).last == "*",
              let check = UInt8(sentence.suffix(2), radix: 16) else { throw Problem("Expected a checksummed NMEA sentence.") }
        let body = sentence.dropFirst().dropLast(3)
        guard body.utf8.reduce(0, ^) == check else { throw Problem("NMEA checksum mismatch.") }
        let f = body.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
        guard let tag = f.first, tag.count == 5, ["GGA", "RMC"].contains(String(tag.suffix(3))) else {
            throw Issue.unsupported
        }
        let gga = tag.hasSuffix("GGA")
        guard f.count >= 10 else { throw Problem("Incomplete NMEA sentence.") }
        let quality = gga ? (Int(f[6]) ?? 0) : (f[2] == "A" && (f.count <= 12 || f[12] != "N") ? 1 : 0)
        frame.values["Fix"] = Double(quality)
        frame.units = ["Fix":"quality", "Latitude":"°", "Longitude":"°", "Altitude":"m", "Speed":"m/s",
                       "Course":"°", "Satellites":"sat", "HDOP":"", "Correction age":"s"]
        if gga {
            if let n = Double(f[7]), n.isFinite, n >= 0 { frame.values["Satellites"] = n }
            if let hdop = Double(f[8]), hdop.isFinite, hdop >= 0 { frame.values["HDOP"] = hdop }
            if f.count > 13, let age = Double(f[13]), age.isFinite, age >= 0 { frame.values["Correction age"] = age }
        }
        let i = gga ? 2 : 3
        if (1...8).contains(quality),
           let lat = coordinate(f[i], f[i + 1], latitude: true),
           let lon = coordinate(f[i + 2], f[i + 3], latitude: false) {
            frame.values["Latitude"] = lat
            frame.values["Longitude"] = lon
            if gga {
                if let m = Double(f[9]), m.isFinite, f.count > 10, f[10] == "M" { frame.values["Altitude"] = m }
            } else {
                if let knots = Double(f[7]), knots.isFinite, knots >= 0 { frame.values["Speed"] = knots * (1852.0 / 3600) }
                if let course = Double(f[8]), (0...360).contains(course) { frame.values["Course"] = course }
            }
        } else {
            frame.values["Fix"] = 0
            frame.flag("invalid fix")
        }
        if f[1].isEmpty { frame.flag("missing timestamp"); return nil }
        guard f[1].count >= 6, let h = Int(f[1].prefix(2)), let m = Int(f[1].dropFirst(2).prefix(2)),
              let s = Double(f[1].dropFirst(4)), (0..<24).contains(h), (0..<60).contains(m),
              (0..<61).contains(s) else { throw Problem("Invalid NMEA UTC.") }
        let seconds = Double(h * 3600 + m * 60) + s
        // An undated GGA run may begin before the first RMC. Move the
        // origin by whole calendar days without stretching file intervals.
        if let previous = lastTOD, seconds < previous - 43200 { day += 86400 }
        if !gga, !f[9].isEmpty {
            let absoluteDay = try date(f[9])
            if !dated { newOrigin = absoluteDay - day }
            day = absoluteDay
            dated = true
        }
        lastTOD = seconds
        frame.stamp = (!gga && !f[9].isEmpty ? f[9] + " " : "") + f[1]
        frame.stampUnit = gga ? "UTC hhmmss.s" : "UTC ddmmyy hhmmss.s"
        if !dated { frame.flag("date unknown") }
        return day + seconds
    }
}
