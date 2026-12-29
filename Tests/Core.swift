import AppKit
import Darwin

private func checkCore(_ passed: Bool, _ message: String, line: Int = #line) throws {
    if !passed { throw Problem("Core.swift line \(line) • \(message)") }
}

private func channel(_ a: Archive, _ name: String) throws -> Channel {
    guard let c = a.info.channels.first(where: { $0.name == name }) else {
        throw Problem("Missing channel " + name)
    }
    return c
}

private func count(_ a: Archive, _ name: String, _ range: ClosedRange<Double>) throws -> Int {
    var total = 0
    try a.read(channel(a, name), range) { _ in total += 1 }
    return total
}

private func verifyBench(_ root: URL) throws {
    let original = try Archive.bench(root)
    let opened = try Archive(original.url)
    let info = opened.info
    try checkCore(info.name == "Bench test 07" && info.duration == 90, "fixture name or duration")
    try checkCore(utcString(info.utc) == "2026-01-15T12:00:00.000Z", "UTC anchor")
    try checkCore(info.count == 90*100*6 + 90*10*2 + 90*2 + 87*7, "fixture scalar count")
    try checkCore(info.duplicates == 0 && info.dropped == 0 && info.missing == 0, "unexpected loss")
    try checkCore(info.state == "Complete" && info.checksum?.count == 64, "bad seal")
    let speed = try channel(opened, "Speed")
    let motion = try channel(opened, "Accel X")
    let voltage = try channel(opened, "Voltage")
    try checkCore(try count(opened, "Speed", 0...90) == 87, "wrong GPS sample count")
    try checkCore(try count(opened, "Temperature", 0...90) == 900, "wrong temperature rate")
    let gap = 42.0...45.0.nextDown
    for axis in ["Accel X", "Accel Y", "Accel Z", "Gyro X", "Gyro Y", "Gyro Z"] {
        try checkCore(try count(opened, axis, gap) == 300, "missing IMU readings for " + axis)
    }
    try checkCore(try count(opened, "CPU", gap) == 3, "Pi interrupted")
    try checkCore(try count(opened, "Voltage", gap) == 30, "power interrupted")
    try checkCore(try count(opened, "Speed", gap) == 0, "unexpected GPS reading")
    try checkCore(opened.current(speed, 41.9) != nil && opened.current(speed, 42) == nil &&
                  opened.current(speed, 44.999) == nil && opened.current(speed, 45)?.t == 45,
                  "stale position shown during gap")
    try checkCore(opened.current(motion, 43)?.t == 43, "IMU discontinuity")
    try checkCore((opened.current(voltage, 41.7)?.y ?? 5) < 4.3, "dip missing")
    try checkCore(opened.events.contains { $0.time == 45 && $0.title == "GPS recovered" }, "missing recovery")
    let speedStats = opened.stats(speed, 42...45)
    let imuStats = opened.stats(motion, 42...45)
    try checkCore(speedStats.count == 0 && speedStats.missing == 3 && speedStats.mean == nil,
                  "GPS interval statistics")
    try checkCore(imuStats.count == 300 && imuStats.missing == 0 && imuStats.low != nil &&
                  imuStats.high != nil && imuStats.mean != nil, "IMU interval statistics")
    let route = try opened.plot(speed, 38...48, pixels: 1100)
    try checkCore(route.contains { $0.t == 45 && $0.broken }, "plot bridged the gap")
    let full = try opened.plot(voltage, 0...90, pixels: 30)
    try checkCore((full.map(\.y).min() ?? 5) < 4.3, "downsampling hid a dip")
    try checkCore(opened.nearest(speed, 42)?.seq == 41 && opened.nearest(speed, 42, forward: true)?.t == 45,
                  "reverse or forward search")
    try verifyHandoff(opened, root)
    let reopened = try Archive(opened.url)
    try checkCore(reopened.events.filter { $0.kind == "usb" }.map(\.time) == [42,45], "USB alignment lost")
    try checkCore(try count(reopened, "Accel X", gap) == 300, "import changed IMU evidence")
    try checkCore(try digest(opened.url.appendingPathComponent("samples.sqlite")) == info.checksum,
                  "annotations changed evidence")
    print("PASS 90 s demo, 300 IMU frames during 3 s GPS loss, exact USB handoff and read-only replay")
}

private func verifyHandoff(_ opened: Archive, _ root: URL) throws {
    let fixture = URL(fileURLWithPath: "Tests/Fixtures/portpilot.events.ndjson")
    let raw = try String(contentsOf: fixture, encoding: .utf8)
    let lines = raw.split(separator: "\n").map(String.init)
    let ids = ["0dc0ffbb-4dcd-403a-b4f9-9528a0641861", "7c29c847-e827-44e0-9616-70e6aa29017d"]
    let times = ["2026-01-15T12:00:42.000Z", "2026-01-15T12:00:45.000Z"]
    let events = ["disconnected", "connected"]
    try checkCore(lines.count == 2, "expected exactly two fixture lines")
    let first = try Handoff(url: fixture, start: opened.info.utc, existing: [])
    try checkCore(first.marks.count == 2 && first.invalid + first.unsupported + first.duplicates == 0,
                  "fixture rejected")
    for i in 0...1 {
        let expected = #"{"v":1,"id":"\#(ids[i])","utc":"\#(times[i])","source":"portpilot","event":"\#(events[i])","device":"device-01","classes":["serial"]}"#
        let m = first.marks[i]
        try checkCore(lines[i] == expected, "fixture row differs from v1 contract")
        try checkCore(m.id.uuidString.lowercased() == ids[i] && m.utc == times[i] &&
                      m.title == "USB " + events[i] + " • device-01 • serial", "fixture metadata")
    }
    try checkCore(first.preview(90, 46).hasPrefix("1 of 2"), "overlap preview")
    try first.apply(to: opened, offset: 0.75, uncertainty: 0.15)
    try checkCore(opened.events.filter { $0.kind == "usb" }.map(\.time) == [42.75,45.75], "manual offset")
    try checkCore(opened.annotations.marks.compactMap(\.utc) == times, "source UTC changed")
    let again = try Handoff(url: fixture, start: opened.info.utc, existing: opened.annotations.marks)
    try checkCore(again.marks.isEmpty && again.duplicates == 2, "duplicate fixture")
    try first.apply(to: opened, offset: 0, uncertainty: nil)
    try checkCore(opened.annotations.marks.count == 2, "duplicate apply")
    let row = lines[0]
    let invalid = ["{", "[]", String(repeating: "a", count: 70000),
                   row.replacingOccurrences(of: "device-01", with: "/dev/tty.test"),
                   row.replacingOccurrences(of: "42.000Z", with: "42Z"),
                   row.replacingOccurrences(of: "serial", with: "serial\",\"serial"),
                   row.replacingOccurrences(of: "serial", with: "serial\",\"audio"),
                   row.replacingOccurrences(of: "[\"serial\"]", with: "42")]
    let unsupported = ["{\"v\":2}", row.replacingOccurrences(of: "serial", with: "future_class"),
                       row.replacingOccurrences(of: "disconnected", with: "future_event")]
    let extra = row.replacingOccurrences(of: "{", with: "{\"optional\":true,")
    let path = root.appendingPathComponent("invalid.ndjson")
    var data = Data([0xff,10])
    data.append(Data((invalid + unsupported + ["  ", extra, row, lines[1]]).joined(separator: "\r\n").utf8))
    try data.write(to: path)
    let report = try Handoff(url: path, start: Bench.start, existing: [])
    try checkCore(report.invalid == invalid.count + 1 && report.unsupported == unsupported.count &&
                  report.duplicates == 1 && report.marks.map(\.time) == [42,45], "malformed handoff accounting")
}

private func verifySequences(_ root: URL) throws {
    let store = try Archive.create(root, name: "Sequences", anchor: 1000)
    var f = Frame(source: "Fixture", seq: 1, values: ["Level": 3], units: ["Level":"V"],
                  stamp: "009", stampUnit: "ticks", received: 1001, raw: Data([0,7,0]))
    try store.add(f)
    try store.add(f)
    f.seq = 2
    f.received = 1002
    try store.add(f)
    f.seq = 4
    f.received = 1004
    try store.add(f)
    f.seq = 5
    f.received = 1003
    try store.add(f)
    f.seq = 6
    f.received = 1006
    f.values = [:]
    f.labels["Level"] = "high"
    try store.add(f)
    f.seq = 7
    f.received = 999
    try store.add(f)
    try store.seal()
    let a = try Archive(store.url)
    try checkCore(a.info.count == 5 && a.info.duplicates == 1 && a.info.late == 1 &&
                  a.info.missing == 1 && a.info.dropped == 1, "sequence accounting")
    try checkCore(a.info.channels.count == 2 && a.info.channels.last?.categorical == true &&
                  a.events.contains { $0.kind == "schema" }, "silent type change")
    let c = try channel(a, "Level")
    a.annotations.offsets["Fixture"] = 0.25
    try a.saveNotes()
    let copy = try Archive(store.url)
    let sample = copy.nearest(c, 1.25)
    try checkCore(sample?.t == 1.25 && sample?.stamp == "009" && sample?.stampUnit == "ticks" &&
                  sample?.received == 1001 && sample?.raw == Data([0,7,0]), "manual alignment mutated evidence")
    var blocked = false
    do { try copy.add(f) } catch { blocked = true }
    try checkCore(blocked, "playback permitted writes")
    let database = store.url.appendingPathComponent("samples.sqlite")
    let handle = try FileHandle(forWritingTo: database)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data([1]))
    try handle.close()
    let damaged = try Archive(store.url)
    try checkCore(damaged.info.state.contains("Damaged") && damaged.events.contains { $0.kind == "gap" },
                  "checksum mismatch not detected")
    print("PASS duplicate, equal-valued, late, missing and invalid times, schema history, checksum warning")
}

// Entered by a separate copy of the test executable. Terminate without
// deinitializing the SQLite connection so recovery sees a real hot WAL.
func interruptedWriter(_ root: URL) throws {
    let a = try Archive.create(root, name: "Interrupted")
    for i in 0..<100 { try a.add(Bench.frames(i)[0]) }
    try a.flush()
    for i in 100..<110 { try a.add(Bench.frames(i)[0]) }
    withExtendedLifetime(a) { _ = kill(getpid(), SIGKILL) }
}

private func verifyInterruption(_ root: URL) throws {
    let dir = root.appendingPathComponent("interruption-" + UUID().uuidString)
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
    child.arguments = Array(CommandLine.arguments.dropFirst())
    var env = ProcessInfo.processInfo.environment
    env["BLACKBOX_INTERRUPTED_WRITER"] = dir.path
    child.environment = env
    try child.run()
    child.waitUntilExit()
    try checkCore(child.terminationReason == .uncaughtSignal && child.terminationStatus == SIGKILL, "interruption")
    guard let url = try files.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        .first(where: { $0.pathExtension == "blackbox" }) else { throw Problem("No interrupted archive") }
    let recovered = try Archive(url)
    try checkCore(recovered.info.state.contains("Recovered") && recovered.events.contains { $0.kind == "gap" },
                  "recovery must flag uncertain tail")
    try checkCore(try count(recovered, "Accel X", 0...100) == 100 && recovered.info.count == 600,
                  "WAL did not preserve committed rows")
    print("PASS forced process kill with 100 committed and 10 uncommitted frames")
}

private func verifyTriggers() throws {
    var rules = Rules()
    rules.armed = true
    rules.duration = 0.1
    rules.post = 2
    var engine = TriggerEngine(rules: rules)
    func voltage(_ value: Double, at t: Double) -> [Mark] {
        engine.inspect(Frame(source: "Supply", seq: 1, values: ["Voltage": value]), at: t)
    }
    try checkCore(voltage(4.3, at: 1).isEmpty && voltage(4.3, at: 1.05).isEmpty, "premature trigger")
    let first = voltage(4.3, at: 1.1)
    try checkCore(first.count == 1 && first[0].title.contains("Low voltage"), "sustained low voltage")
    _ = voltage(4.61, at: 1.2)
    _ = voltage(4.3, at: 1.4)
    try checkCore(voltage(4.3, at: 2.2).isEmpty, "hysteresis")
    _ = voltage(5.0, at: 2.3)
    _ = voltage(4.3, at: 2.4)
    try checkCore(voltage(4.3, at: 2.5).count == 1, "failed to rearm")
    _ = voltage(5, at: 2.6)
    _ = voltage(4.3, at: 2.7)
    try checkCore(voltage(4.3, at: 2.9).isEmpty, "cooldown")
    let motion = Frame(source: "IMU", seq: 2, values: ["Accel X": -2])
    _ = engine.inspect(motion, at: 3)
    let second = engine.inspect(motion, at: 3.1)
    try checkCore(second.count == 1 && second[0].title.contains("Sensor spike") && engine.group == 1 &&
                  engine.end == 5.1, "post-roll overlap")
    let invalid = Frame(source: "GPS", seq: 3, values: [:], flags: "Invalid fix")
    try checkCore(engine.inspect(invalid, at: 6).count == 1 && engine.group == 2, "new incident")
    print("PASS thresholds, duration, hysteresis, cooldown and overlapping incident extension")
}

private func finish(_ capture: Capture, interrupted: Bool = false, _ actions: () -> Void) throws -> Archive {
    let done = DispatchSemaphore(value: 0)
    var failure: String?
    capture.finished = { _, message in
        failure = message
        done.signal()
    }
    actions()
    try checkCore(done.wait(timeout: .now()+10) == .success, "capture callback timed out")
    try checkCore((failure != nil) == interrupted, failure ?? "expected interruption")
    return try Archive(capture.url)
}

private func verifyCapture(_ root: URL) throws {
    // Deliberately shift host UTC to exercise the wall-clock jump detector.
    let a = try Archive.create(root, name: "Round trip", start: Date(timeIntervalSinceNow: -20))
    let live = Capture(a, rules: Rules(), simulation: true)
    let replay = try finish(live) {
        live.start([:])
        Thread.sleep(forTimeInterval: 0.28)
        live.mark("Check bench")
        live.pause(true)
        Thread.sleep(forTimeInterval: 0.22)
        live.pause(false)
        Thread.sleep(forTimeInterval: 0.31)
        live.stop()
    }
    try checkCore(replay.info.state == "Complete" && replay.info.duration > 0.65, "elapsed time during pause")
    try checkCore(replay.events.contains { $0.title == "Check bench" } &&
                  replay.events.contains { $0.kind == "clock" }, "marker and UTC adjustment")
    guard let pause = replay.events.first(where: { $0.kind == "pause" }), let end = pause.end else {
        throw Problem("Pause interval missing")
    }
    let c = try channel(replay, "Accel X")
    try checkCore(end-pause.time > 0.15 && replay.current(c, (pause.time+end)/2) == nil &&
                  replay.nearest(c, replay.info.duration) != nil, "pause or resume")
    let armedStore = try Archive.create(root, name: "Armed")
    var rules = Rules()
    rules.armed = true
    rules.pre = 0.05
    rules.post = 1
    let armed = Capture(armedStore, rules: rules, simulation: false)
    let incident = try finish(armed) {
        armed.start([:])
        for i in 0..<20 { armed.submit(Bench.frames(i)[0]) }
        armed.trigger()
        armed.status("Serial GPS", "Cable lost")
        armed.submit(Bench.frames(20)[0])
        armed.submit(Bench.frames(100).last!)
        armed.stop()
    }
    let retained = try count(incident, "Accel X", 0...1)
    try checkCore((6...7).contains(retained), "pre-roll trimming and post-roll")
    let triggers = incident.events.filter { $0.kind == "trigger" }
    try checkCore(triggers.count == 2 && triggers.allSatisfy { $0.title.contains("Incident 1") },
                  "cause preservation")
    try checkCore(incident.events.contains { $0.kind == "health" } &&
                  incident.events.contains { $0.title == "Cable lost" && $0.end == 1 }, "reconnection")
    print("PASS simulation, pause, resume, clock change, marker, seal, reopen and pre/post windows")
}

private func verifyPressure(_ root: URL) throws {
    let q = try Archive.create(root, name: "Bounded")
    let capture = Capture(q, rules: Rules(), simulation: false, capacity: 0)
    let pressure = try finish(capture) {
        for i in 0..<64 { capture.submit(Bench.frames(i)[0]) }
        // Finish before a timer pulse so finalization must account for losses.
        capture.stop()
    }
    try checkCore(pressure.info.dropped == 64 && pressure.info.count == 0 &&
                  pressure.events.contains { $0.kind == "gap" && $0.source == Bench.imu }, "queue loss tracking")
    let disk = try Archive.create(root, name: "Space")
    disk.space = { _ in 500*1024*1024 }
    try disk.checkSpace()
    try checkCore(disk.spaceWarning, "missing early warning")
    disk.space = { _ in 32*1024*1024 }
    let low = Capture(disk, rules: Rules(), simulation: false)
    let stopped = try finish(low, interrupted: true) {
        low.start([:])
        low.submit(Bench.frames(0)[0])
    }
    try checkCore(stopped.info.count == 0 && stopped.info.state == "Interrupted" &&
                  stopped.info.checksum != nil, "low-disk finalization")
    print("PASS bounded backpressure and safe low-space interruption")
}

func coreTests(_ root: URL) throws {
    if let path = ProcessInfo.processInfo.environment["BLACKBOX_INTERRUPTED_WRITER"] {
        try interruptedWriter(URL(fileURLWithPath: path))
        return
    }
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    try verifyBench(root)
    try verifySequences(root)
    try verifyInterruption(root)
    try verifyTriggers()
    try verifyCapture(root)
    try verifyPressure(root)
}

private func reportLatencies(_ title: String, _ values: [Double]) {
    let sorted = values.sorted()
    func percentile(_ p: Double) -> String {
        decimal(sorted[Int(ceil(Double(sorted.count)*p))-1]*1000, 3)
    }
    print("\(title) (n=\(values.count)) p50 \(percentile(0.5)) ms, p95 \(percentile(0.95)) ms, max \(percentile(1)) ms")
}

// One scalar per frame avoids counting a multi-axis frame as several samples.
// All timings include real SQLite statements and wall time on the local volume.
func benchmark(_ root: URL) throws {
    let output = try Archive.create(root, name: "Mixed-rate benchmark", start: Bench.start, anchor: 1000)
    defer { try? files.removeItem(at: output.url) }
    let duration = 9000
    let profiles = [("IMU","Acceleration",1), ("Board","Voltage",10),
                    ("Pi","CPU",100), ("GPS","Speed",100)]
    var wakeups = [Double]()
    let started = monotonic()
    for i in 0..<(duration*100) {
        if i % 10000 == 0 {
            // Main queue scheduling latency is separate from rendering time.
            let sent = monotonic()
            let serviced = DispatchQueue.main.sync { monotonic() }
            wakeups.append(serviced - sent)
        }
        let t = Double(i)/100
        let signal = i == 4217 ? 8.5 : sin(t)
        for (source, field, stride) in profiles where i % stride == 0 {
            let row = Frame(source: source, seq: Int64(i/stride), values: [field:signal], time: t,
                            stamp: String(i*10), stampUnit: "ms", received: 1000+t, uncertainty: 0.01)
            try output.add(row)
        }
    }
    try output.flush()
    let flushed = monotonic()
    try output.seal()
    let sealed = monotonic()
    let total = output.info.count
    let dropped = output.info.dropped + output.info.duplicates + output.info.missing
    try checkCore(total == duration*112 && dropped == 0, "benchmark loss")
    let entries = try files.contentsOfDirectory(at: output.url, includingPropertiesForKeys: [.fileSizeKey])
    let size = try entries.reduce(0) { try $0 + ($1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
    print("\(total) samples, \(duration) seconds, \(dropped) losses or duplicates")
    print("Generate + store: \(decimal(flushed-started,3)) s, \(Int(Double(total)/(flushed-started))) samples/s")
    print("Seal: \(decimal(sealed-flushed,3)) s, max commit \(decimal(output.info.maxCommitMS,3)) ms, \(size) bytes")
    let r = monotonic()
    let a = try Archive(output.url)
    print("Reopen and verify: \(decimal((monotonic()-r)*1000,3)) ms")
    let c = try channel(a, "Acceleration")
    var timings = [Double]()
    for i in 0..<1000 {
        let t = Double((i*7919)%duration)+0.007
        let start = monotonic()
        let value = a.nearest(c,t)
        timings.append(monotonic()-start)
        try checkCore(value?.seq == Int64(t)*100, "benchmark seek")
    }
    reportLatencies("Main queue during ingestion", wakeups)
    reportLatencies("Indexed nearest sample", timings)
    for (span, n) in [(9000,20), (10,100)] {
        timings.removeAll()
        for i in 0..<n {
            let start = Double((i*7919)%max(1,duration-span))
            let range = start...(start+Double(span))
            let begin = monotonic()
            for sensor in a.info.channels {
                let points = try a.plot(sensor, range, pixels: 1200)
                try checkCore(!points.isEmpty && points.count <= 2402, "bounded plot")
                if sensor.id == c.id && span == duration {
                    try checkCore(points.contains { $0.y == 8.5 }, "overview lost a single-sample peak")
                }
            }
            timings.append(monotonic()-begin)
        }
        reportLatencies("Four \(span) s plot reads @ 1200 px", timings)
    }
    var usage = rusage()
    if getrusage(RUSAGE_SELF, &usage) == 0 { print("Process peak RSS \(usage.ru_maxrss) bytes") }
    plotBenchmark(a)
}
