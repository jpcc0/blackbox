#if TESTS
import Foundation

// Run the collector's actual stream subcommand in place of the SSH process.
// The Swift adapter consumes its stdout, including a reconnect with a cursor.
func collectorBridge(_ root: URL) throws {
    guard let binary = ProcessInfo.processInfo.environment["BLACKBOX_TEST_COLLECTOR"] else { return }
    let fake = root.appendingPathComponent("linux")
    let state = root.appendingPathComponent("spool")
    let sensors = ["proc/stat":"cpu 1 1 1 1 1 1 1 1\n", "proc/meminfo":"MemAvailable: 200 kB\nMemTotal: 800 kB\n",
                   "proc/uptime":"120 221\n", "sys/class/thermal/thermal_zone0/temp":"43750\n"]
    for (path,value) in sensors {
        let url = fake.appendingPathComponent(path)
        try files.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data(value.utf8).write(to:url)
    }
    let p = SourceProfile.preset("Raspberry Pi")
    let archive = try Archive.create(root,name:"Pi bridge")
    var failure: Error?
    var last: Int64 = 0
    let adapter = SourceAdapter(p,onFrame:{ row in
        do { try archive.add(row); last = row.seq } catch { failure = error }
    },onStatus:{ _ in })
    for pass in 0..<2 {
        let proc = Process(), pipe = Pipe()
        proc.executableURL = URL(fileURLWithPath:binary)
        let start = last
        proc.arguments = ["stream","--root",fake.path,"--state",state.path,"--interval","100ms","--after",String(last)]
        proc.standardInput = FileHandle.nullDevice; proc.standardOutput = pipe
        try proc.run()
        Thread.sleep(forTimeInterval:0.92)
        if proc.isRunning { proc.terminate() }
        proc.waitUntilExit()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        for line in data.split(separator:10) { try adapter.receivePi(Data(line)) }
        if let failure = failure { throw failure }
        guard last >= start+2 else { throw Problem("Collector stalled during pass \(pass)") }
    }
    try archive.seal()
    let run = try Archive(archive.url)
    guard let c = run.info.channels.first(where:{$0.name == "temperature"}),
          run.nearest(c,run.info.duration)?.y == 43.75,run.info.missing == 0,run.info.duplicates == 0
    else { throw Problem("Local collector wire mismatch") }
    print("PASS native Go process → Swift adapter → archive with spool resume")
}
#endif
