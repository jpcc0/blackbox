import Foundation

struct Rules: Codable {
    var armed = false
    var pre = 10.0, post = 8.0, duration = 0.05, hysteresis = 0.1, cooldown = 1.0
    var low = 4.6, spike = 0.55
    var loss = true, fix = true, voltage = true, motion = true
}

struct TriggerEngine {
    let rules: Rules
    var since: [String:Double] = [:], last: [String:Double] = [:]
    var latched: Set<String> = []
    var end: Double?
    var group = 0
    mutating func cause(_ text: String, at t: Double, source: String = "") -> Mark {
        if (end ?? -1) < t { group += 1 }
        end = max(end ?? t,t+rules.post)
        return Mark(time:t,title:"Incident \(group) • "+text,kind:"trigger",source:source,end:end)
    }
    mutating func inspect(_ f: Frame, at t: Double) -> [Mark] {
        var results = [Mark]()
        var tests = [(String, Double)]()
        if rules.voltage, let v = f.values["Voltage"] { tests.append(("Low voltage",rules.low-v)) }
        if rules.motion {
            let values = ["Accel X","Accel Y","AX","AY","Vibration"].compactMap { f.values[$0] }
            if let v = values.map({abs($0)}).max() { tests.append(("Sensor spike",v-rules.spike)) }
        }
        if rules.fix { tests.append(("Invalid fix", f.flags.lowercased().contains("invalid fix") ? 1 : -1)) }
        for (name,excess) in tests {
            let key = f.source + name
            if excess < 0 {
                since[key] = nil
                if excess <= -rules.hysteresis || name == "Invalid fix" { latched.remove(key) }
                continue
            }
            if since[key] == nil { since[key] = t }
            if !latched.contains(key), (name == "Invalid fix" || t-(since[key] ?? t)+1e-9 >= rules.duration),
               t-(last[key] ?? -1e9) >= rules.cooldown {
                results.append(cause(name,at:t,source:f.source))
                last[key] = t; latched.insert(key)
            }
        }
        return results
    }
}

// All mutations of the writer, trigger engine and ring run on the same serial queue.
// Adapter callbacks only reserve a slot and enqueue. They never wait on disk or the UI.
final class Capture {
    private let queue = DispatchQueue(label:"blackbox.writer",qos:.userInitiated)
    private let slots: DispatchSemaphore
    private let lock = NSLock()
    private var losses = [String:Int]()
    private var timer: DispatchSourceTimer?
    private let store: Archive
    private var engine: TriggerEngine
    private var ring: [Frame] = [], head = 0, bytes = 0
    private var writing: Bool
    private var paused = false, stopped = false
    private var lastSeen = [String:Double](), faults = [String:String]()
    private var deadline = [String:Double]()
    private var tick = 0
    private var lastTime = 0.0
    private var clockDelta = 0.0
    private var lastSaved = 0.0
    private var excludedStart: Double?
    private var sim: Bool
    var update: ((Manifest,[String:String],Bool,Bool)->Void)?
    var finished: ((URL,String?)->Void)?
    var url: URL { store.url }
    init(_ store: Archive, rules: Rules, simulation: Bool, capacity: Int = 8192) {
        self.store = store; store.summarizeLive = true; engine = TriggerEngine(rules:rules); writing = !rules.armed
        sim = simulation; slots = DispatchSemaphore(value:capacity)
        if !writing { excludedStart = 0 }
    }
    func start(_ thresholds: [String:Double]) {
        let source = DispatchSource.makeTimerSource(queue:queue)
        source.schedule(deadline:.now(),repeating:.milliseconds(100))
        source.setEventHandler { [weak self] in self?.pulse() }
        timer = source; deadline = thresholds; source.resume()
    }
    private var now: Double { max(0,monotonic()-store.info.anchor) }
    private func pulse() {
        if stopped { return }
        let t = now
        do {
            if sim {
                if t-lastTime > 2 { tick = Int(t*100) }
                while tick <= Int(t*100) {
                    if !paused {
                        for var f in Bench.frames(tick) {
                            f.received = store.info.anchor + Double(tick)/100
                            try consume(f)
                        }
                        if tick%9000 == 4200 { try fault(Bench.gps,"GPS stream missing",Double(tick)/100) }
                        if tick%9000 == 4500 {
                            store.info.marks.append(Mark(time:Double(tick)/100,title:"GPS recovered",source:Bench.gps))
                        }
                    }
                    tick += 1
                }
            }
            let delta = Date().timeIntervalSince(store.info.utc)-t
            if !store.info.demo && abs(delta-clockDelta) > 0.5 {
                store.info.marks.append(Mark(time:t,title:"UTC adjustment • \(decimal(delta)) s",kind:"clock"))
                clockDelta = delta
            }
            if t-lastTime > 2 && !paused {
                store.info.marks.append(Mark(time:lastTime,title:"Host suspended or delayed",kind:"gap",end:t))
            }
            lastTime = t
            for (name,delay) in deadline where !paused && t-(lastSeen[name] ?? 0) > delay && faults[name] == nil {
                try fault(name,"No samples • check link or polling interval",t)
            }
            drainLosses(t)
            if engine.rules.armed && writing && t > (engine.end ?? 0) {
                writing = false; excludedStart = engine.end
            }
            store.info.duration = max(t,store.info.duration)
            if t-lastSaved >= 0.4 {
                try store.flush(); try store.checkSpace(); lastSaved = t
            }
            let m = store.info, f = faults, w = store.spaceWarning, r = writing
            DispatchQueue.main.async { [weak self] in self?.update?(m,f,w,r) }
        } catch { finish(error.localizedDescription) }
    }
    private func drainLosses(_ t: Double) {
        lock.lock(); let dropped = losses; losses.removeAll(); lock.unlock()
        for (name,n) in dropped {
            store.info.dropped += n
            store.info.marks.append(Mark(time:t,title:"Buffer full • \(n) frames lost",kind:"gap",source:name,end:t+0.001))
        }
    }
    func reject(_ name: String, _ count: Int) {
        queue.async {
            guard !self.stopped else { return }
            self.store.info.dropped += count
            self.store.info.marks.append(Mark(time:self.now,title:"Invalid frames • \(count)",kind:"warning",source:name))
        }
    }
    func submit(_ f: Frame) {
        if slots.wait(timeout:.now()) != .success {
            lock.lock(); losses[f.source,default:0] += 1; lock.unlock()
            return
        }
        queue.async {
            defer { self.slots.signal() }
            guard !self.stopped && !self.paused else { return }
            do { try self.consume(f) } catch { self.finish(error.localizedDescription) }
        }
    }
    private func consume(_ f: Frame) throws {
        let t = f.time ?? ((f.inferredReceive ?? f.received)-store.info.anchor)
        lastSeen[f.source] = t
        if faults.removeValue(forKey:f.source) != nil {
            if let idx = store.info.marks.lastIndex(where:{ $0.source == f.source && $0.kind == "gap" && $0.end == nil && $0.channel == nil && $0.title != "Invalid GPS fix" }) {
                store.info.marks[idx].end = max(t,store.info.marks[idx].time)
            }
            store.info.marks.append(Mark(time:t,title:"Samples resumed",kind:"health",source:f.source))
        }
        for event in engine.inspect(f,at:t) { try fire(event) }
        if writing { try store.add(f,inferSequence:!engine.rules.armed) }
        else {
            func cost(_ row: Frame) -> Int { (row.raw?.count ?? 0)+row.values.count*128+row.labels.values.reduce(256){$0+$1.utf8.count} }
            ring.append(f); bytes += cost(f)
            while head < ring.count {
                let first = ring[head]
                let over = bytes > 32*1024*1024 || ring.count-head > 100000
                if !over && (first.time ?? first.received-store.info.anchor) >= t-engine.rules.pre { break }
                if over { store.info.dropped += 1 }
                bytes -= cost(first); head += 1
            }
            if head > 1024 && head*2 > ring.count { ring.removeFirst(head); head = 0 }
        }
    }
    private func fire(_ m: Mark) throws {
        if !writing {
            let start = head < ring.count ? (ring[head].time ?? ring[head].received-store.info.anchor) : m.time
            if let s = excludedStart, start > s {
                store.info.marks.append(Mark(time:s,title:"Outside capture window",kind:"gap",end:start))
            }
            for f in ring.dropFirst(head) { try store.add(f,inferSequence:false) }
            ring.removeAll(); head = 0; bytes = 0; writing = true; excludedStart = nil
        }
        store.info.marks.append(m)
    }
    func trigger() {
        queue.async {
            do { try self.fire(self.engine.cause("Manual capture",at:self.now)) }
            catch { self.finish(error.localizedDescription) }
        }
    }
    func mark(_ name: String) { queue.async { self.store.info.marks.append(Mark(time:self.now,title:name)) } }
    func pause(_ value: Bool) {
        queue.async {
            self.paused = value
            self.engine.since.removeAll()
            if value { self.store.info.marks.append(Mark(time:self.now,title:"Paused",kind:"pause")) }
            else if let i = self.store.info.marks.lastIndex(where:{ $0.kind == "pause" }) { self.store.info.marks[i].end = self.now }
        }
    }
    private func fault(_ name: String, _ message: String, _ t: Double) throws {
        guard !message.isEmpty, faults[name] == nil else { return }
        faults[name] = message
        store.info.marks.append(Mark(time:t,title:message,kind:"gap",source:name))
        if engine.rules.loss { try fire(engine.cause("Source loss",at:t,source:name)) }
    }
    func status(_ name: String, _ message: String) {
        queue.async {
            guard !self.stopped else { return }
            do { try self.fault(name,message,self.now) } catch { self.finish(error.localizedDescription) }
        }
    }
    func stop() { queue.async { self.finish(nil) } }
    private func finish(_ reason: String?) {
        guard !stopped else { return }
        stopped = true; timer?.cancel(); timer = nil
        drainLosses(now)
        store.info.duration = max(now,store.info.duration)
        if let s = excludedStart {
            store.info.marks.append(Mark(time:s,title:"Outside capture window",kind:"gap",end:store.info.duration))
        }
        var errorMessage = reason
        do { try store.seal(reason == nil ? "Complete" : "Interrupted") }
        catch { errorMessage = error.localizedDescription }
        let path = store.url
        DispatchQueue.main.async { self.finished?(path,errorMessage) }
    }
}
