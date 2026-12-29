import SwiftUI
import UniformTypeIdentifiers

let home = ProcessInfo.processInfo.environment["BLACKBOX_HOME"].map { URL(fileURLWithPath:$0) } ??
    files.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("Blackbox")
let libraryURL = home.appendingPathComponent("Recordings")
let demoURL = home.appendingPathComponent("Examples")
let fixture = Bundle.main.resourceURL!.appendingPathComponent("portpilot.events.ndjson")

func dialog(_ title: String, _ message: String, _ fields: [(String,String)] = [], action: String = "Save") -> [String]? {
    let a = NSAlert()
    a.messageText = title; a.informativeText = message
    let v = NSStackView()
    v.orientation = .vertical; v.alignment = .leading; v.spacing = 6
    var inputs = [NSTextField]()
    for (name,text) in fields {
        let field = NSTextField(string:text)
        field.widthAnchor.constraint(equalToConstant:320).isActive = true
        field.setAccessibilityLabel(name)
        v.addArrangedSubview(NSTextField(labelWithString:name))
        v.addArrangedSubview(field); inputs.append(field)
    }
    if !inputs.isEmpty { v.frame.size = v.fittingSize; a.accessoryView = v; a.window.initialFirstResponder = inputs.first }
    a.addButton(withTitle:action); a.addButton(withTitle:"Cancel")
    return a.runModal() == .alertFirstButtonReturn ? inputs.map(\.stringValue) : nil
}

func pickFile(_ title: String, _ types: [String], directories: Bool = false) -> URL? {
    let p = NSOpenPanel()
    p.title = title; p.canChooseDirectories = directories
    p.allowedContentTypes = types.compactMap { UTType(filenameExtension:$0) }
    return p.runModal() == .OK ? p.url : nil
}

struct LibraryItem: Identifiable {
    var id: URL
    var info: Manifest
    var notes: Annotations
    var name: String { notes.title ?? info.name }
}

final class Desk: ObservableObject {
    @Published var session: Archive?
    @Published var other: Archive?
    @Published var profiles: [SourceProfile] = []
    @Published var simulator = false
    @Published var capture: Capture?
    @Published var paused = false
    @Published var playing = false
    @Published var follow = true
    @Published var armed = false
    @Published var speed = 1.0
    @Published var cursor = 0.0
    @Published var range = 0.0...90.0
    @Published var a: Double?
    @Published var b: Double?
    @Published var visible = [Int]()
    @Published var pinned = Set<Int>()
    @Published var selected: Channel?
    @Published var inspection = true
    @Published var focus = false
    @Published var forcedInspector = false
    @Published var message = ""
    @Published var loading = ""
    @Published var faults = [String:String]()
    @Published var viewID = 0
    @Published var showLibrary = false
    @Published var showSettings = false
    @Published var showExport = false
    @Published var library = [LibraryItem]()
    @Published var rules = (try? readJSON(home.appendingPathComponent("triggers.json")) as Rules) ?? Rules()
    @Published var comparisonShift = 0.0
    @Published var selectedEvent: UUID?
    @Published var revealGPS = false
    var adapters = [SourceAdapter]()
    weak var window: NSWindow?
    var ticker: Timer?
    var status: (() -> Void)?
    var quitting = false
    var recording: Bool { capture != nil }
    var duration: Double { session?.info.duration ?? 0 }
    var channels: [Channel] { session?.info.channels ?? [] }
    var displayed: [Channel] {
        let ordered = visible.filter { pinned.contains($0) } + visible.filter { !pinned.contains($0) }
        return ordered.compactMap { id in channels.first {$0.id == id} }
    }
    var sources: [String] {
        var names = [String]()
        for n in (simulator || session?.info.demo == true ? Bench.names : []) + channels.map(\.source)
            + (recording || session == nil ? profiles.map(\.name) : []) where !names.contains(n) { names.append(n) }
        return names
    }
    var selection: ClosedRange<Double>? {
        guard let l = a, let r = b else { return nil }
        return min(l,r)...max(l,r)
    }
    var currentEvent: Mark? { session?.events.first { $0.id == selectedEvent } }
    var activeRange: ClosedRange<Double> { selection ?? range }
    var armedLabel: String { armed ? "BUFFERING" : "RECORDING" }
    var state: String {
        if recording { return (simulator ? "SIM • " : "") + (paused ? "PAUSED" : armedLabel) }
        if session == nil { return "READY" }
        return (session?.info.demo == true ? "DEMO • " : "") + (playing ? "PLAYING" : "REPLAY")
    }
    func animate() {
        var last = monotonic()
        let timer = Timer(timeInterval:1/30,repeats:true) { [weak self] _ in
            let now = monotonic(); defer { last = now }
            guard let d = self,d.playing,!d.recording else { return }
            d.seek(d.cursor+(now-last)*d.speed)
            if d.cursor >= d.duration { d.playing = false }
        }
        RunLoop.main.add(timer,forMode:.common); ticker = timer
    }
    func refresh() { viewID &+= 1; status?() }
    func load(_ text: String, _ work: @escaping () throws -> Archive) {
        guard !recording, loading.isEmpty else { return }
        playing = false; loading = text; message = ""
        Task.detached(priority:.userInitiated) {
            let result = Result { try work() }
            await MainActor.run {
                self.loading = ""
                do { self.install(try result.get()) }
                catch { self.message = error.localizedDescription }
            }
        }
    }
    func bench() {
        load("Preparing Bench test 07…") {
            let sample = demoURL.appendingPathComponent("Bench test 07.blackbox")
            if files.fileExists(atPath:sample.path),let a = try? Archive(sample),a.info.state == "Complete" { return a }
            let a = try Archive.bench(demoURL)
            if !files.fileExists(atPath:sample.path) {
                try files.moveItem(at:a.url,to:sample)
                return try Archive(sample)
            }
            return a
        }
    }
    func install(_ run: Archive) {
        playing = false; other = nil; session = run; cursor = 0; a = nil; b = nil; selectedEvent = nil
        revealGPS = false; faults = [:]; simulator = false
        visible = []; pinned = []; selected = nil; follow = true; focus = false; forcedInspector = false
        if run.info.state != "Complete" && !recording { message = run.info.state+" • Review the final interval before using these samples." }
        choose(); fit(); refresh()
    }
    func choose() {
        let candidates = channels.filter { !$0.categorical && !$0.coordinate }
        let desired = ["Speed","Accel X","Voltage","CPU"].compactMap { name in candidates.first { $0.name == name } }
        let list = desired + candidates.filter { !desired.contains($0) } + channels.filter { $0.categorical }
        visible = list.prefix(4).map(\.id)
        selected = list.first ?? channels.first
    }
    func seek(_ t: Double) {
        cursor = min(duration,max(0,t))
        if !range.contains(cursor) {
            let span = range.upperBound-range.lowerBound
            zoom(cursor-span*0.35, cursor+span*0.65)
        }
    }
    func zoom(_ l: Double, _ r: Double) {
        let full = max(1,duration)
        let span = min(full,max(0.02,abs(r-l)))
        let start = max(0,min(full-span,min(l,r)))
        range = start...(start+span); follow = false
    }
    func fit() { range = 0...max(1,duration); follow = true }
    func play() {
        if let active = capture { paused.toggle(); active.pause(paused) }
        else { if cursor >= duration { seek(0) }; playing.toggle() }
        status?()
    }
    func step(_ forward: Bool) {
        playing = false
        guard let c = selected, let s = session?.nearest(c,cursor+(forward ? 1 : -1)*1e-7,forward:forward) else { return }
        seek(s.t)
    }
    func jump(_ event: Mark) {
        playing = false; seek(event.time); selectedEvent = event.id
        inspection = true; forcedInspector = true
        a = nil; b = nil
        if let end = event.end, end > event.time {
            a = event.time; b = end
            zoom(event.time-3,end+3)
        }
    }
    func next() {
        guard let events = session?.events,let event = events.first(where:{$0.time > cursor+0.0001}) ?? events.first else { return }
        jump(event)
    }
    func toggle(_ c: Channel) {
        selected = c
        if visible.contains(c.id) { visible.removeAll { $0 == c.id } }
        else { visible.append(c.id) }
    }
    func move(_ id: Int,_ by: Int) {
        guard let i = visible.firstIndex(of:id), visible.indices.contains(i+by) else { return }
        visible.swapAt(i,i+by)
    }
    func mark(_ text: String = "Marker") {
        if let cap = capture { cap.mark(text); return }
        edit { $0.marks.append(Mark(time:cursor,title:text)) }
    }
    func edit(_ change: (inout Annotations)->Void) {
        guard !recording,let s = session else { return }
        let old = s.annotations
        change(&s.annotations)
        do { try s.saveNotes(); refresh() } catch { s.annotations = old; message = error.localizedDescription }
    }
    func note() {
        if let result = dialog("Bookmark selection", "Notes stay separate from the original evidence.",[("Note","")]), !result[0].isEmpty {
            edit { $0.marks.append(Mark(time:selection?.lowerBound ?? cursor,title:result[0],kind:"note",end:selection?.upperBound)) }
        }
    }
    func rename() {
        guard let s = session, let r = dialog("Recording details","Search by title, notes or tags.",
           [("Name",s.title),("Tags",s.annotations.tags),("Notes",s.annotations.notes)]) else { return }
        edit { $0.title = r[0]; $0.tags = r[1]; $0.notes = r[2] }
    }
    func align(_ source: String) {
        guard let s = session else { return }
        let usb = source == "PortPilot USB"
        let old = usb ? s.annotations.usbOffset : s.annotations.offsets[source] ?? 0
        var fields = [("Offset in seconds",String(old))]
        if usb { fields.append(("Uncertainty in seconds (blank if unknown)",s.annotations.usbUncertainty.map { String($0) } ?? "")) }
        guard let r = dialog("Align "+source,"Positive moves later. Enter 0 to reset. Original times are preserved.",fields),
              let v = Double(r[0]), abs(v) <= 86400 else { return }
        edit {
            if usb { $0.usbOffset = v; $0.usbUncertainty = Double(r[1]).map(abs) }
            else { $0.offsets[source] = v }
        }
    }
    func usb(_ file: URL? = nil) {
        guard let s = session, !recording, let url = file ?? pickFile("Import PortPilot events",["ndjson","jsonl"]) else { return }
        playing = false
        do {
            let h = try Handoff(url:url,start:s.info.utc,existing:s.annotations.marks)
            let old = s.annotations.usbOffset
            guard let r = dialog("Import PortPilot events",h.preview(duration,old)+"\nOriginal UTC is retained. Timing is approximate unless verified.",
                [("USB offset in seconds",String(old)),("Uncertainty in seconds (optional)","")],action:"Review"),
                let v = Double(r[0]),abs(v) <= 86400 else { return }
            guard dialog("Add to USB lane",h.preview(duration,v)+"\nOffset \(v) s • use Align to change or reset.",action:"Import") != nil else { return }
            try h.apply(to:s,offset:v,uncertainty:Double(r[1]).map(abs)); refresh()
        } catch { message = error.localizedDescription }
    }
    func compare() {
        if other != nil { other = nil; return }
        guard let s = session, let url = pickFile("Compare recording",["blackbox"],directories:true) else { return }
        do {
            let second = try Archive(url)
            try compareAgainst(s,second)
        } catch { message = error.localizedDescription }
    }
    func compareAgainst(_ s: Archive,_ second: Archive) throws {
        let common = s.events.compactMap { first -> (Mark,Mark)? in
                guard first.kind == "marker" || first.kind == "note",
                      let m = second.events.first(where:{$0.title == first.title}) else { return nil }
                return (first,m)
            }
            guard let pair = common.first else { throw Problem("Add a marker with the same title to both recordings first.") }
            comparisonShift = pair.1.time-pair.0.time; other = second; focus = true
            message = "Aligned on “"+pair.0.title+"” • second run shifted by "+decimal(comparisonShift == 0 ? 0 : -comparisonShift)+" s"
    }
    func open(_ url: URL? = nil) {
        guard !recording,let path = url ?? pickFile("Open recording or import a sensor file",["blackbox","csv","jsonl","nmea","gps"],directories:true) else { return }
        if ["csv","jsonl","nmea","gps"].contains(path.pathExtension.lowercased()) { importFile(.file(path)); return }
        load("Checking recording…") { try Archive(path) }
    }
    func importFile(_ p: SourceProfile) {
        load("Importing "+p.name+"…") {
            let s = try Archive.create(libraryURL,name:p.name,start:try SourceAdapter.fileStart(p) ?? Date())
            var failure: Error?
            let bad = try SourceAdapter.readFile(p) { row in
                if failure == nil { do { try s.add(row) } catch { failure = error } }
            }
            if let error = failure { throw error }
            s.info.dropped += bad
            if bad > 0 { s.info.marks.append(Mark(time:s.info.duration,title:"\(bad) invalid or partial records",kind:"warning")) }
            guard s.info.count > 0 else { throw Problem("No readable samples. Check the file format or field mapping.") }
            try s.seal()
            return s
        }
    }
    func browse() {
        library = []
        for dir in [libraryURL,demoURL] {
            let paths = (try? files.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)) ?? []
            for url in paths where url.pathExtension == "blackbox" {
                if let m: Manifest = try? readJSON(url.appendingPathComponent("manifest.json")) {
                    library.append(LibraryItem(id:url,info:m,notes:(try? readJSON(url.appendingPathComponent("annotations.json"))) ?? Annotations()))
                }
            }
        }
        library.sort { $0.info.utc > $1.info.utc }; showLibrary = true
    }
    func setup(_ demo: Bool = false) {
        guard !recording,loading.isEmpty,let parent = window,parent.attachedSheet == nil else { return }
        playing = false
        let controller = SourceSetup(demo:demo) { [weak self] profile, start in
            guard let d = self else { return }
            if let sheet = parent.attachedSheet { parent.endSheet(sheet) }
            if profile.transport == .file { d.importFile(profile); return }
            d.session = nil; d.other = nil; d.focus = false; d.message = ""
            if profile.endpoint == "blackbox:simulator" { d.simulator = true }
            else {
                d.simulator = false
                d.profiles.removeAll { $0.id == profile.id || $0.name == profile.name }
                d.profiles.append(profile)
            }
            if start { d.record() }
        }
        let sheet = NSWindow(contentViewController:controller)
        sheet.setContentSize(NSSize(width:880,height:630)); parent.beginSheet(sheet)
    }
    func record() {
        guard !recording else { capture?.stop(); return }
        guard loading.isEmpty else { return }
        if profiles.isEmpty && !simulator { setup(); return }
        do {
            playing = false; paused = false; message = ""; armed = rules.armed
            let isSim = simulator
            let writer = try Archive.create(isSim ? demoURL : libraryURL,name:isSim ? "Simulated bench" : "Recording "+utcString(Date()),start:isSim ? Bench.start : Date(),demo:isSim)
            let c = Capture(writer,rules:rules,simulation:isSim)
            let reader = try Archive(writer.url,live:true)
            capture = c; install(reader); simulator = isSim
            c.update = { [weak self] m, errors, low, writing in
                guard let d = self else { return }
                let changed = m.channels.count != reader.info.channels.count
                let useDefaults = d.visible.isEmpty || (changed && d.visible.count < 4 && d.follow)
                reader.info = m; d.faults = errors; d.armed = !writing
                if changed && useDefaults { d.choose() }
                if d.follow {
                    d.cursor = m.duration
                    d.range = max(0,m.duration-30)...max(10,m.duration)
                }
                if low { d.message = "Low disk space • less than 1 GB remains. Stop soon." }
                d.refresh()
            }
            c.finished = { [weak self] url,reason in
                guard let d = self else { return }
                d.adapters.forEach { $0.stop() }; d.adapters = []
                d.capture = nil; d.paused = false; d.armed = false
                d.open(url)
                if let reason = reason { d.message = reason }
                d.status?()
                if d.quitting { NSApp.reply(toApplicationShouldTerminate:true) }
            }
            var thresholds = [String:Double]()
            if !isSim {
                for p in profiles {
                    thresholds[p.name] = p.transport == .http ? p.interval*2+p.timeout : 3
                    let adapter = SourceAdapter(p,onFrame:{ [weak c] f in c?.submit(f) },
                                                onStatus:{ [weak c] status in c?.status(p.name,status) }, onLoss:{ [weak c] n in c?.reject(p.name,n) })
                    adapters.append(adapter)
                }
            }
            c.start(thresholds); adapters.forEach { $0.start() }
        } catch { message = error.localizedDescription }
    }
}
