import AppKit
import SwiftUI

/// A preview is short lived. The recorder always takes a fresh subscription.
final class SourceSetup: NSViewController {
    private let model: PreviewModel
    private let saveAction: (SourceProfile, Bool) -> Void
    private var host: NSHostingController<SourceForm>?

    init(demo: Bool = false, onSave: @escaping (SourceProfile, Bool) -> Void) {
        model = PreviewModel(demo: demo)
        saveAction = onSave
        super.init(nibName: nil, bundle: nil)
        preferredContentSize = NSSize(width: 880, height: 630)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func loadView() {
        let form = SourceForm(model: model, save: { [weak self] record in
            guard let self, let profile = self.model.save() else { return }
            self.saveAction(profile, record)
        }, cancel: { [weak self] in
            guard let window = self?.view.window else { return }
            self?.model.stop()
            if let parent = window.sheetParent { parent.endSheet(window) }
            else { window.performClose(nil) }
        })
        let child = NSHostingController(rootView: form)
        host = child
        addChild(child)
        view = child.view
        view.setFrameSize(preferredContentSize)
    }

    override func viewWillDisappear() {
        model.stop()
        super.viewWillDisappear()
    }

    /// Runs the same simulator as the Preview button with an external clock.
    func advancePreview(_ elapsed: Double) { model.simulate(elapsed) }

    static func savedProfiles() throws -> [SourceProfile] {
        try ProfileStore.read().profiles
    }
}

enum ProfileStore {
    private static var directory: URL {
        let root: URL
        if let path = ProcessInfo.processInfo.environment["BLACKBOX_HOME"] {
            root = URL(fileURLWithPath: path)
        } else {
            root = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Blackbox")
        }
        return root.appendingPathComponent("Profiles")
    }

    static func read() throws -> (profiles: [SourceProfile], skipped: Int) {
        guard files.fileExists(atPath: directory.path) else { return ([], 0) }
        var profiles = [SourceProfile]()
        var skipped = 0
        let contents = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        for url in contents where url.pathExtension == "json" {
            guard let p = try? readJSON(url) as SourceProfile,
                  p.id.uuidString == url.deletingPathExtension().lastPathComponent else {
                skipped += 1
                continue
            }
            profiles.append(p)
        }
        profiles.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (profiles, skipped)
    }

    static func saveProfile(_ profile: SourceProfile) throws {
        try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try writeJSON(profile, directory.appendingPathComponent(profile.id.uuidString + ".json"))
    }

    static func removeProfile(_ profile: SourceProfile) throws {
        let url = directory.appendingPathComponent(profile.id.uuidString + ".json")
        try files.removeItem(at: url)
    }
}

// Adapters can deliver faster than the display refreshes. Keep a fixed-size
// history for charts and count every accepted frame, including overwritten ones.
private final class PreviewInbox {
    private let lock = NSLock()
    private var frames = [Frame?](repeating: nil, count: 300)
    private var count = 0
    private var issue = ""
    private var last: Double = 0

    func add(_ frame: Frame) {
        lock.lock()
        defer { lock.unlock() }
        var frame = frame
        frame.raw = nil
        for key in Set(frame.values.keys).union(frame.labels.keys) {
            if ["lat", "latitude", "lon", "lng", "longitude"].contains(key.lowercased()) {
                frame.values.removeValue(forKey: key)
                frame.labels.removeValue(forKey: key)
            }
        }
        frames[count % frames.count] = frame
        count += 1
        last = monotonic()
    }

    func status(_ text: String) {
        lock.lock()
        issue = String(text.prefix(300))
        lock.unlock()
    }

    func read() -> (frames: [Frame], count: Int, issue: String, age: Double) {
        lock.lock()
        defer { lock.unlock() }
        let ordered = (max(0, count - frames.count)..<count).compactMap { frames[$0 % frames.count] }
        return (ordered, count, issue, monotonic() - last)
    }
}

final class PreviewModel: ObservableObject {
    @Published var profile = SourceProfile.preset("NMEA GPS")
    @Published var preset = "NMEA GPS"
    @Published var profiles = [SourceProfile]()
    @Published var serial = [String]()
    @Published var simulator = false
    @Published var password = ""
    @Published var forgetSecret = false
    @Published var working = false
    @Published var error = ""
    @Published var stale = false
    @Published var frames = [Frame]()
    @Published var count = 0
    @Published var signal = ""
    private var inbox = PreviewInbox()
    private var timer: Timer?
    private var adapter: SourceAdapter?
    private var simulatedTick = 0

    init(demo: Bool) {
        if demo {
            chooseSimulator()
        } else {
            serial = SourceProfile.serialPaths()
            do {
                let loaded = try ProfileStore.read()
                profiles = loaded.profiles
                if loaded.skipped > 0 {
                    error = "Could not read \(loaded.skipped) saved profile(s). Check the Profiles folder or create a new profile."
                }
            }
            catch { self.error = "Cannot load saved profiles. " + error.localizedDescription }
        }
    }

    deinit { timer?.invalidate(); adapter?.stop() }

    var editingSaved: Bool { profiles.contains { $0.id == profile.id } }
    var endpointChanged: Bool {
        guard let saved = profiles.first(where: { $0.id == profile.id }) else { return false }
        return saved.endpoint != profile.endpoint || saved.username != profile.username
    }

    var auth: Bool { [.http, .webSocket, .mqtt].contains(profile.transport) }
    var available: [String] {
        guard let frame = frames.last else { return [] }
        return Set(frame.values.keys).union(frame.labels.keys).sorted()
    }
    var numeric: [String] { frames.last?.values.keys.sorted() ?? [] }

    func chooseSimulator() {
        choose(.serial)
        simulator = true
        profile.name = "Bench test 07"
        profile.endpoint = "blackbox:simulator"
    }

    func choose(_ transport: Transport) {
        let template: String
        switch transport {
        case .serial:
            if simulator { serial = SourceProfile.serialPaths() }
            template = "NMEA GPS"
        case .http: template = "HTTP telemetry"
        case .pi: template = "Raspberry Pi"
        default: template = "JSON sensor"
        }
        var result = SourceProfile.preset(template)
        if result.transport != transport {
            result.transport = transport
            result.name = transport.rawValue
            result.endpoint = ""
        }
        load(result)
        preset = template
    }

    func load(_ saved: SourceProfile) {
        reset()
        simulator = false
        password = ""
        forgetSecret = false
        profile = saved
        preset = ""
    }

    func apply(_ template: String) {
        let old = profile
        var result = SourceProfile.preset(template)
        result.transport = old.transport
        result.endpoint = old.endpoint
        result.id = old.id
        if !SourceProfile.presets.contains(old.name) && old.name != old.transport.rawValue {
            result.name = old.name
        }
        result.topic = old.topic
        result.username = old.username
        result.network = old.network
        result.preserveRaw = old.preserveRaw
        result.interval = old.interval
        result.timeout = old.timeout
        if old.transport != .serial { result.baud = old.baud }
        profile = result
        preset = template
    }

    func selectFile() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose data"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        switch url.pathExtension.lowercased() {
        case "csv": apply("CSV sensor")
        case "nmea", "gps": apply("NMEA GPS")
        default: apply("JSON sensor")
        }
        profile.endpoint = url.path
        profile.name = String(url.deletingPathExtension().lastPathComponent.prefix(80))
        if profile.format == .csv { profile.fields = "" }
    }

    func reset() {
        stop()
        inbox = PreviewInbox()
        frames = []
        count = 0
        error = ""
        signal = ""
        stale = false
        simulatedTick = 0
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        adapter?.stop()
        adapter = nil
        working = false
    }

    private func poll() {
        let snapshot = inbox.read()
        if count != snapshot.count {
            frames = snapshot.frames
            count = snapshot.count
            if !numeric.contains(signal) { signal = numeric.first ?? "" }
        }
        if snapshot.issue != error { error = snapshot.issue }
        stale = count > 0 && !simulator && profile.transport != .file &&
            snapshot.age > max(3, profile.interval * 3)
    }

    func simulate(_ seconds: Double) {
        guard simulator, seconds.isFinite else { return }
        let target = min(max(0, seconds * 100), 8999)
        if Int(target) < simulatedTick - 1 {
            inbox = PreviewInbox()
            simulatedTick = 0
            count = 0
        }
        working = true
        while simulatedTick <= Int(target) {
            if let imu = Bench.frames(simulatedTick).first { inbox.add(imu) }
            simulatedTick += 1
        }
        poll()
    }

    func preview() {
        reset()
        do {
            if !simulator {
                try profile.validate()
                var secret: String?
                if auth && !forgetSecret {
                    if !password.isEmpty { secret = password }
                    else if editingSaved && !endpointChanged { secret = try SourceSecrets.get(profile.id) }
                }
                let stream = SourceAdapter(profile, secret: secret ?? "", onFrame: inbox.add, onStatus: inbox.status)
                adapter = stream
                stream.start()
            }
            working = true
            let start = monotonic()
            timer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
                guard let self else { return }
                if self.simulator {
                    self.simulate((monotonic() - start).truncatingRemainder(dividingBy: 90))
                } else { self.poll() }
            }
        } catch { self.error = error.localizedDescription }
    }

    func save() -> SourceProfile? {
        stop()
        if simulator { return profile }
        do {
            let clean = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { throw Problem("Give this source a name.") }
            var result = profile
            result.name = clean
            try result.validate()
            if result.transport == .file { return result }
            if profiles.contains(where: { $0.id != result.id && $0.name == result.name }) {
                throw Problem("That name already has a profile. Open Saved profiles to update it, or use another name.")
            }
            let updateSecret = auth && (!password.isEmpty || forgetSecret || endpointChanged)
            let previous = updateSecret && editingSaved ? try SourceSecrets.get(result.id) : nil
            if updateSecret { try SourceSecrets.save(forgetSecret ? "" : password, for: result.id) }
            do {
                try ProfileStore.saveProfile(result)
            } catch {
                // A failed endpoint edit must not attach a new secret to the
                // old destination. Revert Keychain along with the profile.
                if updateSecret { try SourceSecrets.save(previous ?? "", for: result.id) }
                throw error
            }
            return result
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }

    func removeSaved() {
        do {
            if auth { try SourceSecrets.save("", for: profile.id) }
            try ProfileStore.removeProfile(profile)
            profiles.removeAll { $0.id == profile.id }
            choose(profile.transport)
        } catch { self.error = error.localizedDescription }
    }
}
