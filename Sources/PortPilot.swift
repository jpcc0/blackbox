import Foundation

struct Handoff {
    private struct Row: Decodable {
        let v: Int
        let id: UUID
        let utc, source, event, device: String
        let classes: [String]
    }
    var marks = [Mark]()
    var invalid = 0, unsupported = 0, duplicates = 0
    init(url: URL, start: Date, existing: [Mark]) throws {
        let file = try FileHandle(forReadingFrom:url)
        defer { try? file.close() }
        var line = Data(), overflow = false, seen = Set(existing.map(\.id))
        let decoder = JSONDecoder()
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let allowed: Set<String> = ["audio","camera","hid","hub","network","other","serial","storage"]
        func finish() throws {
            defer { line.removeAll(keepingCapacity:true); overflow = false }
            if overflow { invalid += 1; return }
            if line.allSatisfy({ [9,13,32].contains($0) }) { return }
            struct Version: Decodable { let v:Int }
            guard String(data:line,encoding:.utf8) != nil,
                  let version = try? decoder.decode(Version.self,from:line) else { invalid += 1; return }
            guard version.v == 1 else { unsupported += 1; return }
            guard let row = try? decoder.decode(Row.self,from:line), row.source == "portpilot",
                  row.device.range(of:"^device-[0-9]{2,12}$",options:.regularExpression) != nil,
                  !row.classes.isEmpty, row.classes == Set(row.classes).sorted(),
                  row.utc.count == 24, row.utc.hasSuffix("Z"), let date = formatter.date(from:row.utc),
                  formatter.string(from:date) == row.utc else { invalid += 1; return }
            guard ["connected","disconnected","interfaces_changed"].contains(row.event),
                  allowed.isSuperset(of:row.classes) else { unsupported += 1; return }
            guard seen.insert(row.id).inserted else { duplicates += 1; return }
            guard marks.count < 100000 else { throw Problem("Import at most 100,000 events per file") }
            let title = "USB "+row.event.replacingOccurrences(of:"_",with:" ")+" • "+row.device+" • "+row.classes.joined(separator:", ")
            marks.append(Mark(id:row.id,time:date.timeIntervalSince(start),title:title,kind:"usb",utc:row.utc))
        }
        while let chunk = try file.read(upToCount:65536), !chunk.isEmpty {
            for b in chunk {
                if b == 10 { try finish() }
                else if line.count == 16384 { overflow = true }
                else { line.append(b) }
            }
        }
        if !line.isEmpty { try finish() }
    }
    func preview(_ duration: Double, _ offset: Double) -> String {
        let times = marks.map { $0.time+offset }
        let overlap = times.filter { (0...duration).contains($0) }.count
        let span = times.isEmpty ? "" : "\n\(elapsed(times.min() ?? 0)) to \(elapsed(times.max() ?? 0))"
        return "\(overlap) of \(marks.count) new events overlap the session.\(span)\n\(duplicates) duplicates · \(invalid) invalid · \(unsupported) unsupported"
    }
    func apply(to a: Archive, offset: Double, uncertainty: Double?) throws {
        var seen = Set(a.annotations.marks.map(\.id))
        a.annotations.marks += marks.filter { seen.insert($0.id).inserted }
        a.annotations.usbOffset = offset
        a.annotations.usbUncertainty = uncertainty
        try a.saveNotes()
    }
}
