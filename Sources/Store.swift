import Foundation
import SQLite3
import CryptoKit

private let copied = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class Statement {
    let db: OpaquePointer
    let p: OpaquePointer
    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        var s: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&s,nil) == SQLITE_OK, let ptr = s else {
            throw Problem(String(cString:sqlite3_errmsg(db)))
        }
        p = ptr
    }
    deinit { sqlite3_finalize(p) }
    func bind(_ i: Int32, _ n: Double?) {
        if let n = n, n.isFinite { sqlite3_bind_double(p,i,n) }
        else { sqlite3_bind_null(p,i) }
    }
    func bind(_ i: Int32, _ v: String?) { sqlite3_bind_text(p,i,v,-1,copied) }
    func bind(_ i: Int32, _ v: Data?) {
        if let v = v { _ = v.withUnsafeBytes { sqlite3_bind_blob(p,i,$0.baseAddress,Int32(v.count),copied) } }
        else { sqlite3_bind_null(p,i) }
    }
    func next() throws -> Bool {
        switch sqlite3_step(p) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw Problem(String(cString: sqlite3_errmsg(db)))
        }
    }
    func number(_ i: Int32) -> Double? {
        sqlite3_column_type(p,i) == SQLITE_NULL ? nil : sqlite3_column_double(p,i)
    }
    func string(_ i: Int32) -> String? { sqlite3_column_text(p,i).map { String(cString:$0) } }
    func data(_ i: Int32) -> Data? {
        sqlite3_column_blob(p,i).map { Data(bytes:$0,count:Int(sqlite3_column_bytes(p,i))) }
    }
}

func digest(_ url: URL) throws -> String {
    let file = try FileHandle(forReadingFrom:url)
    defer { try? file.close() }
    var hash = SHA256()
    while try autoreleasepool(invoking: {
        guard let chunk = try file.read(upToCount:1048576), !chunk.isEmpty else { return false }
        hash.update(data:chunk)
        return true
    }) {}
    return hash.finalize().map { String(format:"%02x",$0) }.joined()
}

struct Point {
    let t: Double, y: Double
    var broken = false
}

final class Archive {
    let url: URL
    var info: Manifest
    var annotations: Annotations
    var title: String { annotations.title ?? info.name }
    var events: [Mark] {
        (info.marks + annotations.marks).map { m in
            var r = m
            let d = m.kind == "usb" ? annotations.usbOffset : annotations.offsets[m.source] ?? 0
            r.time += d
            if let end = r.end { r.end = end+d }
            return r
        }.sorted { $0.time < $1.time }
    }
    private let db: OpaquePointer
    private var insert: Statement?
    private var active = false
    private var pending = 0
    // Live overview reads only bins touched by the latest committed batch.
    private struct Bin { var low, high, first, last: Double }
    private var bins: [Int:[Int:Bin]] = [:]
    var summarizeLive = false
    private func mergeBins() throws {
        guard !bins.isEmpty else { return }
        let q = try Statement(db,"""
        INSERT INTO levels VALUES(?,?,?,?,?,?,?) ON CONFLICT(c,step,bin) DO UPDATE SET
          low=min(low,excluded.low),high=max(high,excluded.high),
          first=min(first,excluded.first),last=max(last,excluded.last)
        """)
        for (id, values) in bins {
            for (second, v) in values {
                for step in [1,60] {
                    sqlite3_reset(q.p)
                    q.bind(1,Double(id)); q.bind(2,Double(step)); q.bind(3,Double(second/step))
                    q.bind(4,v.low); q.bind(5,v.high); q.bind(6,v.first); q.bind(7,v.last)
                    _ = try q.next()
                }
            }
        }
        bins.removeAll(keepingCapacity:true)
    }
    private var map: [String:Channel] = [:]
    private var last: [String:(Int64,Double)] = [:]
    private var invalidFixes = [String:Int]()
    private var missingFields = [String:[String:Int]]()
    private var nextDiskCheck = 0.0
    var space: (URL) -> Int64 = { url in
        (try? url.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity).map(Int64.init) ?? Int64.max
    }
    var spaceWarning = false
    private var database: URL { url.appendingPathComponent("samples.sqlite") }
    private var metadata: URL { url.appendingPathComponent("manifest.json") }
    static func create(_ parent: URL, name: String, start: Date = Date(), anchor: Double = monotonic(),
                       demo: Bool = false) throws -> Archive {
        let m = Manifest(name:name, utc:start, anchor:anchor, demo:demo)
        let dir = parent.appendingPathComponent(m.id.uuidString+".blackbox")
        try files.createDirectory(at:dir,withIntermediateDirectories:true)
        return try Archive(dir,create:m)
    }
    init(_ dir: URL, create: Manifest? = nil, live: Bool = false) throws {
        url = dir
        let meta = dir.appendingPathComponent("manifest.json")
        info = try create ?? readJSON(meta)
        guard info.version == 1 else { throw Problem("Unsupported recording version") }
        let notes = dir.appendingPathComponent("annotations.json")
        annotations = files.fileExists(atPath:notes.path) ? try readJSON(notes) : Annotations()
        var handle: OpaquePointer?
        let path = dir.appendingPathComponent("samples.sqlite").path
        let mode = create == nil ? SQLITE_OPEN_READONLY : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE
        guard sqlite3_open_v2(path,&handle,mode | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_NOFOLLOW,nil) == SQLITE_OK,
              let h = handle else { sqlite3_close(handle); throw Problem("Cannot open sample data in this recording") }
        db = h
        sqlite3_busy_timeout(db,2000)
        try sql("PRAGMA trusted_schema=OFF")
        if create != nil {
            try sql("""
            PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA cache_size=-8192;
            CREATE TABLE readings(c INTEGER, t REAL, seq INTEGER, y REAL, label TEXT, stamp TEXT,
                unit TEXT, rx REAL, error REAL, flags TEXT, raw BLOB, PRIMARY KEY(c,seq)) WITHOUT ROWID;
            CREATE INDEX timeline ON readings(c,t);
            CREATE TABLE snapshot(id INTEGER PRIMARY KEY, json BLOB);
            CREATE TABLE levels(c INTEGER, step INTEGER, bin INTEGER, low REAL, high REAL, first REAL, last REAL,
                PRIMARY KEY(c,step,bin)) WITHOUT ROWID;
            """)
            try writeJSON(info,metadata)
            try saveNotes()
            insert = try Statement(db,"INSERT OR IGNORE INTO readings VALUES(?,?,?,?,?,?,?,?,?,?,?)")
        } else if !live {
            try sql("PRAGMA query_only=ON")
            if info.state == "Recording" {
                let q = try Statement(db,"SELECT json FROM snapshot WHERE id=1")
                if try q.next(), let data = q.data(0) { info = try JSONDecoder().decode(Manifest.self,from:data) }
                info.state = "Recovered • incomplete"
                info.marks.append(Mark(time:info.duration,title:"Interrupted • tail uncertain", kind:"gap"))
            } else if let expected = info.checksum, try digest(database) != expected {
                info.state = "Damaged • verify evidence"
                info.marks.append(Mark(time:0,title:"Checksum mismatch • data uncertain",kind:"gap",end:info.duration))
            }
            guard info.version == 1, info.duration.isFinite, info.duration >= 0, info.duration < 1e10,
                  info.channels.count <= 2048, annotations.offsets.values.allSatisfy({abs($0) <= 86400}),
                  abs(annotations.usbOffset) <= 86400, info.channels.allSatisfy({$0.id > 0}),
                  (info.marks+annotations.marks).allSatisfy({abs($0.time) < 1e11 && abs($0.end ?? 0) < 1e11}),
                  Set(info.channels.map(\.id)).count == info.channels.count else { throw Problem("Invalid channel manifest") }
        }
    }
    deinit { insert = nil; sqlite3_close_v2(db) }
    private func sql(_ query: String) throws {
        guard sqlite3_exec(db,query,nil,nil,nil) == SQLITE_OK else {
            throw Problem(String(cString:sqlite3_errmsg(db)))
        }
    }
    func saveNotes() throws { try writeJSON(annotations,url.appendingPathComponent("annotations.json")) }
    func checkSpace() throws {
        let available = space(url)
        spaceWarning = available < 1024*1024*1024
        if available < 128*1024*1024 { throw Problem("Low disk space • recording stopped. Free space before restarting.") }
    }
    func add(_ f: Frame, inferSequence: Bool = true) throws {
        guard let s = insert else { throw Problem("Playback is read-only") }
        if !active {
            if monotonic() >= nextDiskCheck { try checkSpace(); nextDiskCheck = monotonic()+2 }
            try sql("BEGIN IMMEDIATE"); active = true
        }
        let t = f.time ?? (f.inferredReceive ?? f.received)-info.anchor
        guard t.isFinite, (0..<1e10).contains(t) else { info.dropped += 1; return }
        var added = false
        func item(_ name: String, _ value: Double?, _ label: String?) throws {
            let unit = f.units[name] ?? ""
            let key = [f.source,name,unit,String(label != nil),f.calibration].joined(separator:"\u{1f}")
            let id: Int
            if let channel = map[key] { id = channel.id }
            else {
                guard map.count < 2048 else { throw Problem("Channel limit reached") }
                id = map.count+1
                let channel = Channel(id:id, source:f.source, name:name, unit:unit,
                                      calibration:f.calibration, categorical:label != nil)
                if info.channels.contains(where:{$0.key == channel.key}) {
                    info.marks.append(Mark(time:t,title:"Schema changed • "+name,kind:"schema",source:f.source))
                }
                info.channels.append(channel); map[key] = channel
            }
            sqlite3_reset(s.p)
            sqlite3_bind_int64(s.p,1,Int64(id)); s.bind(2,t); sqlite3_bind_int64(s.p,3,f.seq)
            s.bind(4,value); s.bind(5,label); s.bind(6,f.stamp); s.bind(7,f.stampUnit)
            s.bind(8,f.received); s.bind(9,f.uncertainty); s.bind(10,f.flags); s.bind(11,f.raw)
            _ = try s.next()
            if sqlite3_changes(db) == 1 {
                added = true; info.count += 1
                if summarizeLive, let v = value, v.isFinite {
                    let second = Int(t)
                    let b = bins[id]?[second] ?? Bin(low:v,high:v,first:t,last:t)
                    bins[id,default:[:]][second] = Bin(low:min(v,b.low),high:max(v,b.high),first:min(t,b.first),last:max(t,b.last))
                }
            }
        }
        for (name,y) in f.values { try item(name,y,nil) }
        for (name,text) in f.labels { try item(name,nil,text) }
        guard added else { info.duplicates += 1; return }
        if inferSequence, let (seq,previous) = last[f.source] {
            if f.seq <= seq || t < previous { info.late += 1 }
            if f.seq > seq, f.seq &- seq > 1 {
                let n = Int(clamping:f.seq &- seq &- 1)
                info.missing = info.missing &+ n
                info.marks.append(Mark(time:previous.nextUp,title:"Sequence gap • \(n) missing",kind:"gap",source:f.source,end:t))
            }
        }
        if f.seq >= (last[f.source]?.0 ?? Int64.min) { last[f.source] = (f.seq,t) }
        if inferSequence && f.flags.contains("clock discontinuity") {
            info.marks.append(Mark(time:t,title:"Source clock discontinuity",kind:"clock",source:f.source))
        }
        if f.flags.lowercased().contains("invalid fix") {
            if invalidFixes[f.source] == nil {
                invalidFixes[f.source] = info.marks.count
                info.marks.append(Mark(time:t,title:"Invalid GPS fix",kind:"gap",source:f.source))
            }
        } else if let i = invalidFixes.removeValue(forKey:f.source) {
            info.marks[i].end = max(t,info.marks[i].time)
        }
        if !f.missingFields.isEmpty || missingFields[f.source] != nil {
            var missing = missingFields[f.source] ?? [:]
            for (field,index) in missing where f.values[field] != nil || f.labels[field] != nil {
                info.marks[index].end = max(info.marks[index].time,t)
                missing.removeValue(forKey:field)
            }
            for name in f.missingFields where missing[name] == nil {
                missing[name] = info.marks.count
                info.marks.append(Mark(time:t,title:"Missing • "+name,kind:"gap",source:f.source,channel:name))
            }
            missingFields[f.source] = missing.isEmpty ? nil : missing
        }
        info.duration = max(info.duration,t)
        pending += 1
        if pending >= 2048 { try flush() }
    }
    func flush() throws {
        guard active else { return }
        let start = monotonic()
        try mergeBins()
        let q = try Statement(db,"INSERT OR REPLACE INTO snapshot VALUES(1,?)")
        q.bind(1,try JSONEncoder().encode(info)); _ = try q.next()
        try sql("COMMIT")
        active = false; pending = 0
        info.maxCommitMS = max(info.maxCommitMS,(monotonic()-start)*1000)
    }
    func seal(_ state: String = "Complete") throws {
        guard insert != nil else { throw Problem("Already sealed") }
        try flush(); insert = nil
        if !spaceWarning && !summarizeLive {
            try sql("""
            INSERT INTO levels SELECT c,1,CAST(t AS INTEGER),min(y),max(y),min(t),max(t)
              FROM readings WHERE y IS NOT NULL GROUP BY c,CAST(t AS INTEGER);
            INSERT INTO levels SELECT c,60,bin/60,min(low),max(high),min(first),max(last)
              FROM levels WHERE step=1 GROUP BY c,bin/60;
            PRAGMA wal_checkpoint(TRUNCATE);
            """)
        } else { try sql("PRAGMA wal_checkpoint(TRUNCATE)") }
        info.state = state
        info.checksum = try digest(database)
        try writeJSON(info,metadata)
        try saveNotes()
    }
    func offset(_ c: Channel) -> Double { annotations.offsets[c.source] ?? 0 }
    func read(_ c: Channel, _ range: ClosedRange<Double>, reverse: Bool = false,
              limit: Int = -1, _ body: (Sample) throws -> Void) throws {
        let order = reverse ? "DESC" : "ASC"
        let d = offset(c)
        let q = try Statement(db,"SELECT t,y,label,seq,stamp,unit,rx,error,flags,raw FROM readings WHERE c=? AND t BETWEEN ? AND ? ORDER BY t \(order) LIMIT \(limit)")
        q.bind(1,Double(c.id)); q.bind(2,range.lowerBound-d); q.bind(3,range.upperBound-d)
        while try q.next() {
            try body(Sample(t:(q.number(0) ?? 0)+d,y:q.number(1),label:q.string(2),
                            seq:sqlite3_column_int64(q.p,3),stamp:q.string(4),stampUnit:q.string(5) ?? "",
                            received:q.number(6) ?? 0,uncertainty:q.number(7),flags:q.string(8) ?? "",raw:q.data(9)))
        }
    }
    func nearest(_ c: Channel, _ t: Double, forward: Bool = false) -> Sample? {
        var v: Sample?
        try? read(c,forward ? t...max(t,info.duration+abs(offset(c))) : min(-abs(offset(c)),t)...t,
                  reverse:!forward,limit:1) { v = $0 }
        return v
    }
    func gaps(_ c: Channel) -> [Mark] {
        events.filter { ($0.kind == "gap" || $0.kind == "pause") && ($0.source == c.source || $0.source.isEmpty) && ($0.channel == nil || $0.channel == c.name) }
    }
    func current(_ c: Channel, _ t: Double) -> Sample? {
        guard let v = nearest(c,t), !gaps(c).contains(where:{ $0.time <= t && ($0.end ?? .infinity) > t }) else { return nil }
        return v
    }
    func plot(_ c: Channel, _ range: ClosedRange<Double>, pixels: Int) throws -> [Point] {
        let width = max(1,pixels), span = max(0.0001,range.upperBound-range.lowerBound)
        let d = offset(c), step = span/Double(width) >= 60 ? 60 : (span/Double(width) >= 1 ? 1 : 0)
        let holes = gaps(c)
        var result = [Point](), bucket = -1, low = Point(t:0,y:0), high = low, split = true
        func drain() {
            guard bucket >= 0 else { return }
            var a = low.t <= high.t ? low : high
            a.broken = split; result.append(a)
            if low.y != high.y { result.append(low.t <= high.t ? high : low) }
            split = false; bucket = -1
        }
        var lastTime: Double?
        var holeIndex = 0
        func push(_ t: Double, _ y: Double?) {
            if let prior = lastTime {
                while holeIndex < holes.count, holes[holeIndex].time <= t {
                    if (holes[holeIndex].end ?? .infinity) > prior { drain(); split = true }
                    holeIndex += 1
                }
            }
            lastTime = t
            guard let y = y, y.isFinite else { drain(); split = true; return }
            let bin = Int(max(0,min(Double(width),(t-range.lowerBound)/span*Double(width))))
            let p = Point(t:t,y:y)
            if bin != bucket {
                drain()
                bucket = bin; low = p; high = p
            } else {
                if y < low.y { low = p }
                if y > high.y { high = p }
            }
        }
        func raw(_ l: Double, _ h: Double) throws {
            let q = try Statement(db,"SELECT t,y FROM readings WHERE c=? AND t BETWEEN ? AND ? ORDER BY t")
            q.bind(1,Double(c.id)); q.bind(2,l-d); q.bind(3,h-d)
            while try q.next() { push((q.number(0) ?? 0)+d,q.number(1)) }
        }
        if step > 0 && (info.state == "Complete" || info.state == "Recording") {
            let query = try Statement(db,"SELECT first,last,low,high FROM levels WHERE c=? AND step=? AND bin BETWEEN ? AND ? ORDER BY bin")
            query.bind(1,Double(c.id)); query.bind(2,Double(step))
            query.bind(3,floor((range.lowerBound-d)/Double(step))); query.bind(4,floor((range.upperBound-d)/Double(step)))
            while try query.next() {
                let l = (query.number(0) ?? 0)+d, h = (query.number(1) ?? 0)+d
                if l < range.lowerBound || h > range.upperBound || holes.contains(where:{ $0.time >= l && $0.time <= h }) {
                    try raw(max(l,range.lowerBound),min(h,range.upperBound))
                } else {
                    push(l,query.number(2)); push(h,query.number(3))
                }
            }
        }
        if bucket < 0 && result.isEmpty { try raw(range.lowerBound,range.upperBound) }
        drain()
        return result
    }
    static func bench(_ parent: URL) throws -> Archive {
        let a = try create(parent,name:"Bench test 07",start:Bench.start,anchor:1000,demo:true)
        a.info.marks = Bench.markers
        for i in 0..<9000 { for f in Bench.frames(i) { try a.add(f) } }
        a.info.duration = 90
        try a.seal()
        return a
    }
}

struct Statistics {
    var count: Int
    var low, high, mean: Double?
    var missing: Double
}

extension Archive {
    func stats(_ c: Channel,_ range: ClosedRange<Double>) -> Statistics {
        let d = offset(c)
        var result = Statistics(count:0,missing:0)
        var covered = range.lowerBound
        for hole in gaps(c) {
            let l = max(covered,hole.time)
            let r = min(range.upperBound,hole.end ?? info.duration)
            if r>l { result.missing += r-l; covered = r }
        }
        if let s = try? Statement(db,"SELECT count(*),min(y),max(y),avg(y) FROM readings WHERE c=? AND t>=? AND t<?") {
            s.bind(1,Double(c.id)); s.bind(2,range.lowerBound-d); s.bind(3,range.upperBound-d)
            if (try? s.next()) == true {
                result.count = Int(sqlite3_column_int64(s.p,0)); result.low = s.number(1)
                result.high = s.number(2); result.mean = s.number(3)
            }
        }
        return result
    }
}
