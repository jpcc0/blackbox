#if MEDIA
import SwiftUI

func settle(_ seconds: Double = 0.025) {
    RunLoop.current.run(until:Date().addingTimeInterval(seconds))
}
func captureView(_ view: NSView, _ url: URL, scale: Int = 2) throws {
    view.layoutSubtreeIfNeeded()
    view.displayIfNeeded()
    let size = view.bounds.size
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:Int(size.width)*scale,
        pixelsHigh:Int(size.height)*scale,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,
        colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0) else { throw Problem("Cannot allocate capture") }
    bitmap.size = size
    view.cacheDisplay(in:view.bounds,to:bitmap)
    guard let data = bitmap.representation(using:.png,properties:[:]) else { throw Problem("PNG encoding failed") }
    try data.write(to:url)
}
func renderMedia(_ app: BlackboxApp) throws {
    let dir = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
    let out = dir.appendingPathComponent("stills")
    for name in ["stills","incident","connect"] {
        try files.createDirectory(at:dir.appendingPathComponent(name),withIntermediateDirectories:true)
    }
    let d = app.d,w = app.window!,v = w.contentView!
    let a = try Archive.bench(home)
    d.install(a); d.seek(32.65)
    w.appearance = NSAppearance(named:.aqua)
    w.setFrameOrigin(NSPoint(x:-5000,y:0)); w.orderBack(nil)
    func snap(_ name: String) throws {
        settle(0.13)
        try captureView(v,out.appendingPathComponent(name+".png"))
    }
    try snap("replay")
    w.setContentSize(NSSize(width:900,height:600))
    d.session = nil; try snap("welcome")
    let stress = try Archive.create(home,name:String(repeating:"Outdoor telemetry • ",count:7))
    for i in 0..<5 {
        var values = [String:Double]()
        for key in ["Long acceleration channel with punctuation", "Battery temperature", "Vibration", "Current"] {
            values[key] = 2e12*Double(i)
        }
        try stress.add(Frame(source:"Acquisition board with a very long name",seq:Int64(i),values:values,time:Double(i)))
    }
    try stress.seal(); d.install(stress); d.seek(3)
    try snap("long")
    d.install(a); d.seek(32.65)
    w.appearance = NSAppearance(named:.darkAqua)
    w.setContentSize(NSSize(width:960,height:625)); try snap("small")
    w.setContentSize(NSSize(width:1280,height:790))
    let gap = a.events.first { $0.kind == "gap" }!
    let h = try Handoff(url:URL(fileURLWithPath:"Tests/Fixtures/portpilot.events.ndjson"),start:a.info.utc,existing:[])
    try h.apply(to:a,offset:0,uncertainty:nil)
    d.jump(gap); d.seek(43.53)
    try snap("incident")
    if CommandLine.arguments.contains("--inspect") {
        let other = try Archive.bench(home)
        try d.compareAgainst(a,other)
        try snap("compare")
        d.message = ""; d.other = nil; d.focus = false
    }
    let setup = SourceSetup(demo:true) { _,_ in }
    let sheet = NSWindow(contentViewController:setup)
    sheet.setContentSize(NSSize(width:880,height:630))
    sheet.appearance = NSAppearance(named:.aqua)
    sheet.setFrameOrigin(NSPoint(x:-5100,y:0)); sheet.orderBack(nil)
    setup.advancePreview(2.8); settle(0.2)
    try captureView(setup.view,out.appendingPathComponent("setup.png"))
    let fast = CommandLine.arguments.contains("--inspect")
    if !fast {
        func frame(_ folder: String, _ i: Int,_ view: NSView) throws {
            settle()
            try autoreleasepool { try captureView(view,dir.appendingPathComponent(folder+"/"+String(format:"%04d.png",i))) }
        }
        d.install(a); d.playing = true
        a.annotations.marks = []
        for i in 0..<108 {
            if i < 32 { d.seek(38.7+Double(i)/10) }
            if i == 32 { d.jump(gap); d.playing = true }
            if i >= 32 { d.seek(42+Double(min(37,i-32))/10) }
            if i == 55 { try h.apply(to:a,offset:0,uncertainty:nil); d.refresh() }
            if i >= 77 { d.playing = false; d.seek(43.53) }
            try frame("incident",i,v)
        }
        // Match window aspect ratios across setup and recording without adding desktop pixels.
        w.setContentSize(NSSize(width:880,height:630))
        for i in 0..<40 {
            setup.advancePreview(Double(i)/10)
            try frame("connect",i,setup.view)
        }
        sheet.orderOut(nil)
    }
    d.session = nil; d.simulator = true; d.record()
    w.appearance = NSAppearance(named:.aqua)
    let start = monotonic()
    if !fast {
        for i in 40..<95 {
            settle(max(0.002,start+0.1*Double(i-39)-monotonic()))
            try autoreleasepool { try captureView(v,dir.appendingPathComponent("connect/"+String(format:"%04d.png",i))) }
        }
    }
    w.setContentSize(NSSize(width:1280,height:790))
    settle(max(0.1,8.5-(monotonic()-start)))
    try snap("live")
    d.mark("Media check"); d.record()
    settle(0.6)
    guard let reopened = d.session, reopened.info.state == "Complete",reopened.events.contains(where:{$0.title == "Media check"}) else {
        throw Problem("Cannot reopen live sample")
    }
    print("PASS preview, recording, marker, seal and reopen")
}
#endif
