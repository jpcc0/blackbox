import AppKit
import PDFKit

private func verifyExport(_ valid: Bool, _ reason: String, line: Int = #line) throws {
    guard valid else { throw Problem("ExportTests.swift line \(line) • \(reason)") }
}

func exportTests(_ root: URL) throws {
    let folder = root.appendingPathComponent("exports-" + UUID().uuidString)
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let archive = try Archive.bench(folder)
    let usb = try Handoff(url: URL(fileURLWithPath: "Tests/Fixtures/portpilot.events.ndjson"),
                          start: archive.info.utc, existing: [])
    try usb.apply(to: archive, offset: 0, uncertainty: 0.08)
    let secret = "SENSITIVE-example"
    archive.annotations.marks.append(Mark(time: 43.1, title: secret, kind: "note", end: 43.4))
    archive.annotations.notes = secret
    try archive.saveNotes()
    let names = ["Speed","Accel X","CPU","Voltage","Latitude","Longitude"]
    let selected = archive.info.channels.filter { names.contains($0.name) }
    let plan = SharePlan(archive, channels: selected, range: 41...46)
    try verifyExport(plan.channels.count == 4 && !plan.channels.contains(where: { $0.coordinate }), "GPS filter")
    try verifyExport(plan.marks.count == 6 && plan.marks.contains { $0.title == "Bookmark" }, "timed annotations")
    for format in ExportFormat.allCases {
        let file = folder.appendingPathComponent("selected." + format.ext)
        try plan.write(format, to: file, cursor: 43.2)
        switch format {
        case .csv:
            let text = try String(contentsOf: file)
            let records = text.split(separator: "\n")
            try verifyExport(records.allSatisfy { $0.split(separator: ",", omittingEmptySubsequences: false).count == 13 }, "CSV column count")
            try verifyExport(records.filter { $0.hasPrefix("sample,") }.count == 557, "CSV sample count")
            try verifyExport(text.contains("2026-01-15T12:00:00.000Z") && text.contains("event,42.0,45.0") &&
                             text.contains("USB disconnected") && text.contains("0.08") && text.contains("Bookmark"), "CSV events or UTC")
            try verifyExport(!text.contains(secret) && !text.contains("device-01") && !text.contains("Latitude"), "private CSV data")
        case .jsonl:
            let text = try String(contentsOf: file)
            let records = try text.split(separator: "\n").compactMap {
                try JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String:Any]
            }
            let rows = records.filter { ($0["record"] as? String) == "sample" }
            let inside = rows.filter { (42..<45).contains($0["elapsed_s"] as? Double ?? -1) }
            try verifyExport(rows.count == 557 && rows.allSatisfy { (41..<46).contains($0["elapsed_s"] as? Double ?? -1) }, "export interval")
            try verifyExport(inside.filter { ($0["channel"] as? String) == "Accel X" }.count == 300 &&
                             inside.filter { ($0["channel"] as? String) == "Speed" }.isEmpty, "missing GPS vs continuous IMU")
            try verifyExport(!text.contains(secret) && !text.contains("device-01") && !text.contains("Longitude"), "private JSON data")
        case .pdf:
            guard let pdf = PDFDocument(url: file), let text = pdf.string else { throw Problem("Unreadable report.") }
            try verifyExport(pdf.pageCount == 1 && text.contains("Incident report") && text.contains("Voltage") &&
                             text.contains("Missing data") && text.contains("USB disconnected"), "report content")
            try verifyExport(!text.contains(secret) && !text.contains("device-01") && !text.contains("Latitude"), "private PDF data")
        case .png:
            guard let image = NSBitmapImageRep(data: try Data(contentsOf: file)) else { throw Problem("Unreadable chart.") }
            try verifyExport(image.pixelsWide == 2400 && image.pixelsHigh >= 1300, "chart size")
        case .session:
            let copy = try Archive(file)
            try verifyExport(copy.info.duration == 5 && copy.info.count == 557 && copy.info.state == "Complete", "portable count")
            try verifyExport(copy.info.originRange == [41,46] && copy.info.utc == Bench.start.addingTimeInterval(41), "portable basis")
            try verifyExport(copy.info.channels.count == 4 && copy.info.late == 0 && copy.info.missing == 0, "portable channels")
            try verifyExport(copy.events.contains { $0.kind == "gap" && $0.time == 1 && $0.end == 4 }, "portable GPS gap")
            try verifyExport(copy.events.filter { $0.kind == "usb" }.map(\.time) == [1,4], "USB times")
            try verifyExport(copy.annotations.usbUncertainty == 0.08, "portable uncertainty")
        }
    }
    let gap = SharePlan(archive, channels: selected, range: 42...45)
    let clip = folder.appendingPathComponent("gap.blackbox")
    try gap.write(.session, to: clip)
    let cut = try Archive(clip)
    try verifyExport(cut.info.count == 333 && cut.info.channels.contains { $0.name == "Speed" }, "empty GPS lane disappeared")
    try verifyExport(cut.events.contains { $0.kind == "usb" && $0.time == 3 }, "lost recovery boundary")
    try verifySensitiveProjection(folder)
    print("PASS CSV, JSONL, PDF, 2400 px PNG, portable session, private backup and redaction")
}

private func verifySensitiveProjection(_ folder: URL) throws {
    let sensitive = "SENSITIVE-example"
    let s = try Archive.create(folder, name: sensitive, start: Bench.start, anchor: 1000)
    let src = "/dev/cu." + sensitive
    let payload = Data(("https://node.example/?token=" + sensitive).utf8)
    for i in 0..<4 {
        let values: [String:Double] = ["Voltage": 5.2, sensitive: 2, "Latitude": 77, "node_id": 9384,
                                      "Longitude": -44, "Temperature": 41, "auth_token": 120]
        let frame = Frame(source: src, seq: Int64(i), values: values, labels: ["Fix": sensitive],
                          units: ["Voltage": sensitive, "Temperature": "°C"], time: Double(i),
                          stamp: sensitive, stampUnit: sensitive, received: 1000 + Double(i),
                          flags: sensitive, raw: payload, calibration: "v1 gps.lat,Temperature,°C")
        try s.add(frame)
    }
    s.annotations.offsets[src] = 0.5
    s.annotations.notes = sensitive
    s.annotations.marks = [Mark(time: 1, title: sensitive, kind: sensitive, source: src)]
    try s.seal()
    let plan = SharePlan(s, channels: s.info.channels, range: 0...3)
    try verifyExport(plan.channels.count == 3 && !plan.channels.contains { $0.name == "Temperature" }, "sensitive mapped aliases")
    for f in [ExportFormat.csv, .jsonl, .pdf, .session] {
        let file = folder.appendingPathComponent("redacted." + f.ext)
        try plan.write(f, to: file)
        var text = ""
        switch f {
        case .session:
            let copy = try Archive(file)
            try verifyExport(copy.info.count == 9 && copy.annotations.notes.isEmpty, "portable projection")
            for c in copy.info.channels {
                try copy.read(c, 0...3) { row in
                    try verifyExport(row.t >= 0.5 && row.t <= 2.5 && row.raw == nil && row.stamp == nil, "time or raw payload")
                }
            }
            for name in ["annotations.json","manifest.json","samples.sqlite"] {
                let raw = try Data(contentsOf: file.appendingPathComponent(name))
                try verifyExport(raw.range(of: Data(sensitive.utf8)) == nil, "private data in " + name)
            }
        case .pdf:
            text = PDFDocument(url: file)?.string ?? ""
            try verifyExport(text.contains("unspecified"), "private units were not generalized")
        default:
            text = try String(contentsOf: file)
            try verifyExport(text.contains("State 1") && text.contains("unspecified"), "state alias and unknown unit")
        }
        try verifyExport(!text.contains(sensitive) && !text.contains("9384") && !text.contains("node.example"), "private metadata")
    }
    let privateFile = folder.appendingPathComponent("backup.blackbox")
    try SharePlan.privateBackup(s, to: privateFile)
    let reopened = try Archive(privateFile)
    let c = reopened.info.channels.first { $0.name == "Voltage" }
    try verifyExport(reopened.annotations.notes == sensitive && reopened.info.checksum == s.info.checksum, "private notes/checksum")
    try verifyExport(c.flatMap { reopened.nearest($0, 1.7) }?.raw == payload, "private raw bytes")
    var blocked = false
    do { try plan.write(.session, to: privateFile) } catch { blocked = true }
    try verifyExport(blocked, "existing recording overwritten")
}
