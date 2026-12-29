import SwiftUI
import UniformTypeIdentifiers

// A projection, built from a short vocabulary. Never sanitize a dump of the
// database by searching for known-looking secrets.
private let names = ["Speed", "Voltage", "CPU", "Memory", "Accel X", "Accel Y", "Accel Z",
                     "Gyro X", "Gyro Y", "Gyro Z", "Satellites", "Temperature", "HDOP",
                     "Altitude", "Vibration", "Course", "Fix", "Correction age", "AX", "AY",
                     "AZ", "GX", "GY", "GZ", "Uptime", "Pressure", "Humidity", "Current"]
private let units = Set(["", "s", "ms", "µs", "ns", "Hz", "kHz", "V", "mV", "W", "mW", "A",
                         "mA", "°C", "°F", "K", "m", "mm", "km", "m/s", "km/h", "mph", "kt",
                         "g", "m/s²", "m/s^2", "°/s", "rad/s", "°", "sat", "quality", "%",
                         "B", "kB", "MB", "GB", "Pa", "kPa", "bar", "psi", "rpm"])

func safeField(_ c: Channel) -> String {
    names.first { $0.lowercased() == c.name.lowercased() } ?? "Channel \(c.id)"
}

private func safeUnit(_ c: Channel) -> String { units.contains(c.unit) ? c.unit : "unspecified" }

private func hiddenField(_ c: Channel) -> Bool {
    if c.coordinate { return true }
    var keys = [c.name, c.unit]
    // A latitude column might have been renamed to an innocuous display name.
    if c.calibration.hasPrefix("v1 ") {
        for row in c.calibration.dropFirst(3).split(separator: "\n") {
            let parts = row.split(separator: ",", omittingEmptySubsequences: false)
            if let key = parts.first {
                let caption = (parts.count > 1 && !parts[1].isEmpty ? parts[1] : key).trimmingCharacters(in: .whitespaces)
                if caption == c.name { keys.append(String(key)) }
            }
        }
    }
    let restricted = ["latitude", "longitude", "coordinate", "location", "gps", "geohash",
                      "position", "easting", "northing", "token", "serial", "device", "password",
                      "identifier", "uuid", "secret", "credential", "address", "hostname", "apikey",
                      "network", "username", "receiverid", "macaddr", "filepath"]
    let words = Set(["lat", "lon", "lng", "long", "id", "ip", "ipv4", "ipv6", "mac", "path", "key", "auth"])
    return keys.contains { key in
        let lower = key.lowercased()
        let compact = lower.filter { $0.isLetter }
        let components = lower.split(whereSeparator: { !$0.isLetter }).map(String.init)
        return !words.isDisjoint(with: components) || restricted.contains { compact.contains($0) }
    }
}

func publicValue(_ s: Sample?, _ c: Channel, _ range: ClosedRange<Double>) -> String {
    guard let s, range.contains(s.t), !hiddenField(c) else { return "—" }
    guard let y = s.y, y.isFinite, !c.categorical, s.label == nil else { return "State" }
    return (abs(y) >= 100000 ? String(format: "%.3g", y) : decimal(y)) + " " + safeUnit(c)
}

func publicKind(_ m: Mark) -> String {
    switch m.kind {
    case "usb":
        if m.title.contains("disconnected") { return "USB disconnected" }
        if m.title.contains("interfaces_changed") || m.title == "USB interfaces changed" { return "USB interfaces changed" }
        return "USB connected"
    case "gap": return "Missing data"
    case "pause": return "Paused"
    case "marker": return "Marker"
    case "trigger": return "Incident"
    case "note": return "Bookmark"
    case "warning": return "Warning"
    case "clock": return "Clock adjustment"
    case "schema": return "Schema change"
    case "health": return "Stream resumed"
    default: return "Annotation"
    }
}

private func quality(_ s: Sample) -> String {
    let flags = s.flags.lowercased()
    if flags.contains("invalid fix") { return "No fix" }
    if flags.contains("discontinuity") || flags.contains("clock jump") { return "Clock change" }
    if flags.contains("missing") || flags.contains("unavailable") { return "Partial" }
    if flags.contains("estimated") { return "Estimated" }
    if flags.contains("synthetic") { return "Synthetic" }
    return s.uncertainty == nil ? "Approximate" : "Estimated"
}

enum ExportFormat: String, CaseIterable {
    case csv = "CSV", jsonl = "JSON Lines", png = "Chart PNG", pdf = "Incident PDF", session = "Portable session"

    var ext: String {
        switch self {
        case .csv: return "csv"
        case .jsonl: return "jsonl"
        case .png: return "png"
        case .pdf: return "pdf"
        case .session: return "blackbox"
        }
    }
}

private struct ShareRow: Codable {
    var record: String
    var elapsed_s: Double
    var end_s: Double?
    var source: String?
    var channel: String?
    var unit: String?
    var value: Double?
    var category: String?
    var uncertainty_s: Double?
    var quality: String?
    var alignment_s: Double?
    var start_utc: String?
    var basis: String?

    static let header = "record,elapsed_s,end_s,source,channel,unit,value,category,uncertainty_s,quality,alignment_s,start_utc,basis\n"

    func csv() -> Data {
        // Only finite numbers and vocabulary constants with no commas,
        // quotes, formula operators or line breaks can reach this writer.
        func number(_ n: Double?) -> String { n.map { String($0) } ?? "" }
        let cells: [String] = [record, String(elapsed_s), number(end_s), source ?? "", channel ?? "",
                               unit ?? "", number(value), category ?? "", number(uncertainty_s), quality ?? "",
                               number(alignment_s), start_utc ?? "", basis ?? ""]
        return Data((cells.joined(separator: ",") + "\n").utf8)
    }
}

private struct StateNames {
    private var labels = [String:String]()
    mutating func name(_ value: String?) -> String? {
        guard let value else { return nil }
        if let alias = labels[value] { return alias }
        guard labels.count < 512 else { return "Other state" }
        let alias = "State \(labels.count + 1)"
        labels[value] = alias
        return alias
    }
}

struct SharePlan {
    let recording: Archive
    let range: ClosedRange<Double>
    let channels: [Channel]
    let sources: [String:String]
    let marks: [Mark]
    let title: String

    static func suggested(_ c: Channel) -> Bool {
        !hiddenField(c) && !safeField(c).hasPrefix("Channel ") && units.contains(c.unit)
    }

    init(_ recording: Archive, channels requested: [Channel], range: ClosedRange<Double>) {
        self.recording = recording
        self.range = range
        let selected = Set(requested.map(\.id))
        let channels = recording.info.channels.filter { selected.contains($0.id) && !hiddenField($0) }
        self.channels = channels
        var aliases = [String:String]()
        for c in channels where aliases[c.source] == nil { aliases[c.source] = "Source \(aliases.count + 1)" }
        self.sources = aliases
        self.title = recording.info.demo ? "Synthetic recording" : "Shared recording"
        let known = Set(["usb","gap","pause","trigger","marker","warning","clock","note","health","schema"])
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        var marks = [Mark]()
        for raw in recording.events {
            let interval = raw.kind == "gap" || raw.kind == "pause"
            let end = raw.end ?? (interval ? recording.info.duration : raw.time)
            guard raw.time <= range.upperBound, end >= range.lowerBound else { continue }
            let alias = raw.source.isEmpty ? "" : aliases[raw.source] ?? "Other source"
            let usb = raw.kind == "usb"
            var m = Mark(time: max(range.lowerBound, raw.time), title: publicKind(raw),
                         kind: known.contains(raw.kind) ? raw.kind : "note", source: usb ? "USB" : alias)
            if let name = raw.channel {
                guard let c = channels.first(where:{ $0.source == raw.source && $0.name == name }) else { continue }
                let repeated = channels.contains { $0.source == c.source && $0.id != c.id && safeField($0) == safeField(c) }
                m.channel = repeated ? safeField(c)+" "+String(c.id) : safeField(c)
            }
            if interval || raw.end != nil { m.end = max(m.time, min(end, range.upperBound)) }
            if usb, let original = raw.utc, let date = iso.date(from: original) { m.utc = utcString(date) }
            marks.append(m)
        }
        self.marks = marks
    }

    func field(_ c: Channel) -> String {
        let text = safeField(c)
        let repeated = channels.contains { $0.source == c.source && $0.id != c.id && safeField($0) == text }
        return repeated ? text + " \(c.id)" : text
    }

    /// Stage in a fresh private directory on the destination volume. No
    /// interrupted export appears at the chosen name, and no session is replaced.
    private static func stage(_ url: URL, _ make: (URL) throws -> URL) throws {
        guard !files.fileExists(atPath: url.path) else { throw Problem("Choose a new name. A file already exists there.") }
        let folder = url.deletingLastPathComponent().appendingPathComponent(".blackbox-" + UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: folder) }
        let result = try make(folder)
        try files.moveItem(at: result, to: url)
    }

    /// Separate action. Only copy recognized files belonging to the session,
    /// never unrelated contents of an opened folder or symlinks into the host.
    static func privateBackup(_ recording: Archive, to url: URL) throws {
        try stage(url) { folder in
            let target = folder.appendingPathComponent("Private.blackbox")
            try files.createDirectory(at: target, withIntermediateDirectories: false)
            for name in ["manifest.json","annotations.json","samples.sqlite","samples.sqlite-wal"] {
                let input = recording.url.appendingPathComponent(name)
                if !files.fileExists(atPath: input.path) { continue }
                guard try input.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey]).isRegularFile == true,
                      try input.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw Problem("Cannot back up linked files.")
                }
                try files.copyItem(at: input, to: target.appendingPathComponent(name))
            }
            _ = try Archive(target)
            return target
        }
    }

    func write(_ format: ExportFormat, to url: URL, cursor: Double? = nil) throws {
        guard !channels.isEmpty else { throw Problem("Choose at least one shareable channel.") }
        guard range.lowerBound >= 0, range.upperBound <= recording.info.duration, range.upperBound > range.lowerBound else {
            throw Problem("Choose a non-empty interval within the recording.")
        }
        try Self.stage(url) { folder in
            let output = folder.appendingPathComponent("Share." + format.ext)
            switch format {
            case .csv, .jsonl: try writeRows(output, csv: format == .csv)
            case .session: return try portable(folder)
            case .png, .pdf: try writeChart(output, pdf: format == .pdf, cursor: cursor)
            }
            return output
        }
    }

    // Half-open intervals agree with A/B statistics. Retain the final
    // sample at the recording end, and boundary events such as recovery.
    private var sampleRange: ClosedRange<Double> {
        let end = range.upperBound
        return range.lowerBound...(end == recording.info.duration ? end : max(range.lowerBound, end.nextDown))
    }

    private func writeRows(_ url: URL, csv: Bool) throws {
        guard files.createFile(atPath: url.path, contents: nil) else { throw Problem("Cannot create the export file.") }
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var buffer = csv ? Data(ShareRow.header.utf8) : Data()
        func append(_ row: ShareRow) throws {
            if csv { buffer.append(row.csv()) }
            else { buffer.append(try encoder.encode(row)); buffer.append(10) }
            if buffer.count >= 65536 {
                try handle.write(contentsOf: buffer)
                buffer.removeAll(keepingCapacity: true)
            }
        }
        let basis = "Aligned elapsed seconds from session UTC • unknown uncertainty if absent • end excluded except final sample"
        try append(ShareRow(record: "range", elapsed_s: range.lowerBound, end_s: range.upperBound,
                            category: title, start_utc: utcString(recording.info.utc), basis: basis))
        for m in marks {
            let usb = m.kind == "usb"
            try append(ShareRow(record: "event", elapsed_s: m.time, end_s: m.end, source: m.source, channel: m.channel,
                                category: m.title, uncertainty_s: usb ? recording.annotations.usbUncertainty : nil,
                                alignment_s: usb ? recording.annotations.usbOffset : nil, start_utc: m.utc))
        }
        for c in channels {
            let name = field(c)
            let source = sources[c.source]
            let unit = safeUnit(c)
            let offset = recording.offset(c)
            var aliases = StateNames()
            try append(ShareRow(record: "channel", elapsed_s: range.lowerBound, end_s: range.upperBound,
                                source: source, channel: name, unit: unit, alignment_s: offset))
            try recording.read(c, sampleRange) { s in
                guard sampleRange.contains(s.t) else { return }
                try append(ShareRow(record: "sample", elapsed_s: s.t, source: source, channel: name, unit: unit,
                                    value: s.y, category: aliases.name(s.label), uncertainty_s: s.uncertainty,
                                    quality: quality(s)))
            }
        }
        try handle.write(contentsOf: buffer)
        try handle.synchronize()
    }

    private func portable(_ folder: URL) throws -> URL {
        let start = range.lowerBound
        let target = try Archive.create(folder, name: title, start: recording.info.utc.addingTimeInterval(start), anchor: 0)
        target.info.originRange = [start, range.upperBound]
        target.info.duration = range.upperBound - start
        target.annotations.usbUncertainty = recording.annotations.usbUncertainty
        for var mark in marks {
            mark.time -= start
            if let end = mark.end { mark.end = end - start }
            if ["usb","marker","note"].contains(mark.kind) { target.annotations.marks.append(mark) }
            else { target.info.marks.append(mark) }
        }
        var empty = [Channel]()
        for c in channels {
            let source = sources[c.source] ?? "Source"
            let name = field(c)
            let unit = safeUnit(c)
            var aliases = StateNames()
            var sequence: Int64 = 0
            try recording.read(c, sampleRange) { s in
                guard sampleRange.contains(s.t) else { return }
                sequence += 1
                let t = s.t - start
                var f = Frame(source: source, seq: sequence, values: [:], units: [name:unit],
                              time: t, received: t, uncertainty: s.uncertainty,
                              flags: "Shared • aligned elapsed • " + quality(s), calibration: "Applied")
                if let label = aliases.name(s.label) { f.labels[name] = label }
                else if let value = s.y { f.values[name] = value }
                try target.add(f, inferSequence: false)
            }
            if sequence == 0 {
                empty.append(Channel(id: 0, source: source, name: name, unit: unit,
                                     calibration: "Applied", categorical: c.categorical))
            }
        }
        // An interval entirely inside a gap still needs a labelled lane.
        for var channel in empty {
            channel.id = target.info.channels.count + 1
            target.info.channels.append(channel)
        }
        try target.seal()
        return target.url
    }
}

struct ExportView: View {
    @ObservedObject var d: Desk
    @State private var selected = Set<Int>()
    @State private var format = ExportFormat.csv
    @State private var interval = 0
    @State private var from = 0.0
    @State private var to = 0.0
    @State private var busy = false
    @State private var issue = ""

    private var range: ClosedRange<Double> {
        switch interval {
        case 1: return 0...max(0,d.duration)
        case 2: return max(0, min(d.range.lowerBound,d.duration))...min(d.duration, max(0,d.range.upperBound))
        case 3: return min(from,to)...max(from,to)
        default: return d.selection ?? 0...max(0,d.duration)
        }
    }
    private var eligible: [Channel] { d.channels.filter { !hiddenField($0) } }
    private var chosen: [Channel] { eligible.filter { selected.contains($0.id) } }
    private var valid: Bool {
        !chosen.isEmpty && range.lowerBound >= 0 && range.upperBound <= d.duration &&
            range.upperBound > range.lowerBound && (format != .png || chosen.count <= 16)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Export recording", systemImage: "square.and.arrow.up").font(.title2.bold())
                Spacer()
                Button("Private backup…") { save(privateCopy: true) }
            }
            Divider()
            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { f in Text(f.rawValue).tag(f) }
            }.pickerStyle(.segmented)
            HStack {
                Picker("Interval", selection: $interval) {
                    if d.selection != nil { Text("Cursors A–B").tag(0) }
                    Text("Entire recording").tag(1)
                    Text("Visible range").tag(2)
                    Text("Custom range").tag(3)
                }.frame(width: 225)
                Spacer()
                if interval == 3 {
                    TextField("From (s)", value: $from, format: .number).frame(width: 85).accessibilityLabel("From seconds")
                    Text("to")
                    TextField("To (s)", value: $to, format: .number).frame(width: 85).accessibilityLabel("To seconds")
                    Text("s")
                } else {
                    Text(elapsed(range.lowerBound) + "  –  " + elapsed(range.upperBound)).monospacedDigit()
                }
            }
            if let s = d.session {
                channelPicker(s)
                preview(s)
            }
            if format == .png && chosen.count > 16 {
                Text("Choose up to 16 channels for a single image.").foregroundColor(.orange)
            }
            if !issue.isEmpty { Text(issue).foregroundColor(.orange).lineLimit(3) }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small); Text("Exporting…") }
                Spacer()
                Button("Cancel") { d.showExport = false }.keyboardShortcut(.cancelAction)
                Button("Export…") { save(privateCopy: false) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!valid)
            }
        }
        .frame(width: 606).padding(22)
        .disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            d.playing = false
            interval = d.selection == nil ? 2 : 0
            from = range.lowerBound
            to = range.upperBound
            selected = Set(d.displayed.filter(SharePlan.suggested).map(\.id))
        }
    }

    private func channelPicker(_ s: Archive) -> some View {
        let plan = SharePlan(s, channels: chosen, range: range)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("Channels · \(chosen.count) selected").fontWeight(.medium)
                Spacer()
                Button("Suggested") { selected = Set(eligible.filter(SharePlan.suggested).map(\.id)) }
                Button("Clear") { selected.removeAll() }
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(eligible, id: \.id) { c in
                        HStack {
                            Toggle(isOn: Binding(get: { selected.contains(c.id) }, set: { enabled in
                                if enabled { selected.insert(c.id) } else { selected.remove(c.id) }
                            })) {
                                Text(c.key).lineLimit(1).truncationMode(.middle)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            if selected.contains(c.id) {
                                Image(systemName: "arrow.right").foregroundColor(.secondary)
                                let alias = plan.sources[c.source] ?? "Source"
                                Text(alias + " · " + plan.field(c) + "  " + safeUnit(c))
                                    .lineLimit(1).frame(width: 240, alignment: .leading)
                            } else if !SharePlan.suggested(c) {
                                Text("Review values before sharing").foregroundColor(.secondary)
                            }
                        }.frame(height: 28).padding(.horizontal, 10)
                        Divider()
                    }
                }
            }
            .frame(height: 178)
            .background(Color(nsColor: .textBackgroundColor))
            .border(Color(nsColor: .separatorColor))
        }
    }

    private func preview(_ s: Archive) -> some View {
        let plan = SharePlan(s, channels: chosen, range: range)
        return VStack(alignment: .leading, spacing: 5) {
            Label("Redaction preview", systemImage: "checkmark.shield").fontWeight(.semibold)
            Text("\(plan.channels.count) channels · \(plan.marks.count) timed events · \(d.channels.count - eligible.count) sensitive fields hidden")
            Text("Includes UTC, aligned times, uncertainties and selected values. Source names and text states become aliases. Notes keep their times only. GPS coordinates, raw messages, credentials, network details, paths and device IDs are excluded.")
                .foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            Text("Review custom numeric fields for private values before sharing.").fontWeight(.medium)
        }.font(.callout)
    }

    private func save(privateCopy: Bool) {
        guard let s = d.session, !d.recording else { return }
        if privateCopy {
            guard dialog("Save full private backup?", "This copies the entire recording, including precise GPS, raw data, device details and notes. Channel selection and range do not apply. Store the folder privately.", action: "Choose destination") != nil else { return }
        }
        let plan = SharePlan(s, channels: chosen, range: range)
        let f = format
        let ext = privateCopy ? "blackbox" : f.ext
        let panel = NSSavePanel()
        panel.nameFieldStringValue = (privateCopy ? "Private backup" : "Blackbox selection") + "." + ext
        panel.allowedContentTypes = [UTType(filenameExtension: ext) ?? .data]
        panel.canCreateDirectories = true
        panel.prompt = privateCopy ? "Back up" : "Export"
        guard panel.runModal() == .OK, let path = panel.url else { return }
        let cursor = d.cursor
        busy = true
        issue = ""
        let perform = {
            let result = Result {
                if privateCopy { try SharePlan.privateBackup(s, to: path) }
                else { try plan.write(f, to: path, cursor: cursor) }
            }
            DispatchQueue.main.async {
                busy = false
                switch result {
                case .success:
                    d.showExport = false
                    d.message = "Saved " + path.lastPathComponent
                case .failure(let error): issue = error.localizedDescription
                }
            }
        }
        if !privateCopy && (f == .png || f == .pdf) { DispatchQueue.main.async(execute: perform) }
        else { DispatchQueue.global(qos: .userInitiated).async(execute: perform) }
    }
}

private extension SharePlan {
    func writeChart(_ url: URL, pdf: Bool, cursor: Double?) throws {
        guard Thread.isMainThread else { throw Problem("Chart drawing requires the application thread.") }
        let chunk = pdf ? 6 : 16
        guard pdf || channels.count <= chunk else { throw Problem("Choose up to 16 channels for PNG.") }
        let pages = (channels.count + chunk - 1) / chunk
        let rows = min(chunk, channels.count)
        let chartHeight = CGFloat(130 + max(3, rows) * 101)
        let height = CGFloat(235 + rows * 24) + chartHeight
        let size = CGSize(width: 1200, height: height)
        var box = CGRect(origin: .zero, size: size)
        let context: CGContext
        if pdf {
            let metadata: [CFString:Any] = [kCGPDFContextTitle: "Blackbox incident report",
                                            kCGPDFContextCreator: "Blackbox", kCGPDFContextAuthor: "Blackbox"]
            guard let pdfContext = CGContext(url as CFURL, mediaBox: &box, metadata as CFDictionary) else {
                throw Problem("Cannot create a PDF at this location.")
            }
            context = pdfContext
        } else {
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: 2400, height: Int(height * 2),
                                         bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { throw Problem("Cannot allocate the chart bitmap.") }
            context = bitmap
            context.scaleBy(x: 2, y: 2)
        }
        for page in 0..<pages {
            let visible = Array(channels.dropFirst(page * chunk).prefix(chunk))
            if pdf { context.beginPDFPage(nil) }
            context.saveGState()
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            drawPage(visible, chartHeight: chartHeight, in: box, page: page + 1, pages: pages,
                     cursor: cursor, pdf: pdf, graphics: context)
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
            if pdf { context.endPDFPage() }
        }
        if pdf { context.closePDF() }
        else {
            guard let image = context.makeImage(),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { throw Problem("Cannot encode PNG.") }
            try png.write(to: url)
        }
    }

    func drawPage(_ visible: [Channel], chartHeight: CGFloat, in box: CGRect,
                  page: Int, pages: Int, cursor: Double?, pdf: Bool, graphics: CGContext) {
        let ink = NSColor(rgb: 0x202931)
        let sub = NSColor(rgb: 0x546374)
        let accent = NSColor(rgb: 0x106b69)
        func text(_ string: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor,
                  _ weight: NSFont.Weight = .regular, _ width: CGFloat = 1140) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            (string as NSString).draw(in: NSRect(x: x, y: y, width: width, height: size + 6),
                withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        NSColor.white.setFill()
        box.fill()
        text(pdf ? "Blackbox   /   Incident report" : "Blackbox   /   Channel comparison", 24, 17, 24, ink, .semibold)
        text(title.uppercased() + "   •   REDACTED   /   \(page) OF \(pages)", 848, 24, 13, accent, .semibold, 332)
        let lower = decimal(range.lowerBound, 3), upper = decimal(range.upperBound, 3)
        text("From +\(lower) to +\(upper) s    •    \(marks.count) timed events    •    Correlation alone cannot establish cause.", 25, 54, 15, sub)
        let d = Desk()
        d.session = recording
        d.cursor = min(sampleRange.upperBound, max(range.lowerBound, cursor ?? sampleRange.upperBound))
        let plot = Plot(frame: NSRect(x: 0, y: 0, width: 1152, height: chartHeight))
        plot.desk = d
        plot.report = true
        plot.redacted = true
        plot.reportChannels = visible
        plot.reportSources = sources
        plot.reportRange = range
        graphics.saveGState()
        graphics.translateBy(x: 24, y: 90)
        graphics.clip(to: plot.bounds)
        plot.draw(plot.bounds)
        graphics.restoreGState()
        let columns: [CGFloat] = [26, 142, 359, 472, 600, 725, 849, 982]
        let headings = ["SOURCE", "CHANNEL / UNIT", "SAMPLES", "MIN", "MEAN", "MAX", "GAP (s)", "TIMING AT CURSOR"]
        let header = 97 + chartHeight
        for (i,label) in headings.enumerated() { text(label, columns[i], header, 12, sub, .semibold) }
        func display(_ value: Double?) -> String { value.map { String(format: "%.5g", $0) } ?? "—" }
        for (i,c) in visible.enumerated() {
            let stats = recording.stats(c, range.upperBound == recording.info.duration ?
                                        range.lowerBound...range.upperBound.nextUp : range)
            let current = recording.current(c,d.cursor)
            let uncertainty: String
            if let sample = current, range.contains(sample.t), let e = sample.uncertainty {
                uncertainty = "±" + display(1000 * e) + " ms"
            } else { uncertainty = "Unknown" }
            let values = [sources[c.source] ?? "Source", field(c) + "  " + safeUnit(c), String(stats.count),
                          display(stats.low), display(stats.mean), display(stats.high), decimal(stats.missing,3), uncertainty]
            for (j,value) in values.enumerated() {
                let next = j + 1 < columns.count ? columns[j + 1] : 1180
                text(value, columns[j], header + CGFloat((i + 1) * 24), 14, ink, .regular, next - columns[j] - 8)
            }
        }
        let highlights = marks.prefix(5).map { "+\(decimal($0.time,2)) s   \($0.title)" }.joined(separator: "     /     ")
        let footer = box.height - 62
        text(highlights.isEmpty ? "No events in this interval" : highlights, 26, footer, 14, accent, .medium)
        let usb = recording.annotations.usbUncertainty.map { "±\(decimal($0,3)) s" } ?? "unknown"
        text("USB uncertainty \(usb)    •    Text and location omitted    •    Amber bands mark missing data    •    Timing estimates include transport effects.",
             26, footer + 26, 13, sub)
    }
}
