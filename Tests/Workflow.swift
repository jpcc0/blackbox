#if TESTS
import SwiftUI

// Archive data outlives a real process exit. Drive the same controller used by
// the toolbar and menus, with only the device selector replaced by the simulator.
func runWorkflow(_ writing: Bool) {
    let d = Desk()
    func fail(_ text: String) -> Never { fputs("Workflow failed • "+text+"\n",stderr); exit(1) }
    let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1240,height:740),styleMask:.borderless,backing:.buffered,defer:false)
    w.contentView = NSHostingView(rootView:Console(d:d)); d.window = w
    w.setContentSize(NSSize(width:1240,height:740))
    w.setFrameOrigin(NSPoint(x:-5000,y:0)); w.orderBack(nil)
    DispatchQueue.main.asyncAfter(deadline:.now()+12) { fail("Timed out") }
    if writing {
        d.simulator = true
        d.record()
        DispatchQueue.main.asyncAfter(deadline:.now()+0.42) {
            d.mark("Bench check"); d.capture?.trigger()
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+1.2) {
            d.record()
            Timer.scheduledTimer(withTimeInterval:0.1,repeats:true) { _ in
                guard !d.recording,d.loading.isEmpty else { return }
                guard let s = d.session,s.info.state == "Complete",s.info.count>300 else { fail(d.message) }
                print("PASS record, add marker, incident, stop and exit")
                w.orderOut(nil)
                exit(0)
            }
        }
    } else {
        d.browse(); d.showLibrary = false
        guard let item = d.library.first(where:{$0.name == "Simulated bench"}) else { fail("Not in local library") }
        d.open(item.id)
        Timer.scheduledTimer(withTimeInterval:0.1,repeats:true) { _ in
            guard d.loading.isEmpty else { return }
            guard let s = d.session,let incident = s.events.first(where:{$0.kind == "trigger"}),
                  let marker = s.events.first(where:{$0.title == "Bench check"}) else { fail(d.message) }
            do {
                d.jump(incident); d.seek(0.8); d.seek(0.3)
                guard d.displayed.count == 4, let imu = d.displayed.first(where:{$0.name == "Accel X"}),
                      s.current(imu,0.3)?.seq == 30 else { fail("Unsynchronized scrub") }
                let second = try Archive.bench(home)
                second.annotations.marks.append(Mark(time:45,title:"Bench check"))
                try d.compareAgainst(s,second)
                guard abs(marker.time+d.comparisonShift-45)<0.00001 else { fail("Marker alignment") }
                w.displayIfNeeded()
                let selection = SharePlan(s,channels:d.displayed,range:0.2...0.8)
                let out = home.appendingPathComponent("workflow.jsonl")
                try selection.write(.jsonl,to:out)
                let rows = try String(contentsOf:out).split(separator:"\n").map {
                    try JSONSerialization.jsonObject(with:Data($0.utf8)) as? [String:Any] ?? [:]
                }
                guard rows.contains(where:{$0["category"] as? String == "Marker"}),
                      rows.filter({$0["channel"] as? String == "Accel X" && $0["record"] as? String == "sample"}).count == 60
                else { fail("Missing interval data") }
                print("PASS restart, browse, reverse scrub, compare channels and runs, export and read back")
                exit(0)
            } catch { fail(error.localizedDescription) }
        }
    }
}
#endif

#if TESTS
func testMissingFields(_ root: URL) throws {
    let parser = try SensorParser(SourceProfile.preset("JSON sensor"))
    let s = try Archive.create(root,name:"Partial frames")
    for (i,line) in [#"{"x":2,"y":1}"#,#"{"x":null,"y":1}"#,#"{"x":4,"y":1}"#].enumerated() {
        guard var row = try parser.parse(Data(line.utf8)) else { throw Problem("Partial row lost") }
        row.time = Double(i); try s.add(row)
    }
    try s.seal()
    guard let x = s.info.channels.first(where:{$0.name == "x"}), let y = s.info.channels.first(where:{$0.name == "y"}),
          s.current(x,1.5) == nil, s.current(y,1.5) != nil, s.stats(x,0...2).missing == 1,
          try s.plot(x,0...2,pixels:1).last?.broken == true else { throw Problem("Missing channel leaked stale data") }
    print("PASS missing values break only their own channel")
}
#endif
