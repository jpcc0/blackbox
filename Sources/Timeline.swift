import SwiftUI

extension NSColor {
    convenience init(rgb: Int) {
        self.init(srgbRed:CGFloat((rgb >> 16)&255)/255,green:CGFloat((rgb >> 8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
    }
}
func channelTint(_ c: Channel, _ dark: Bool) -> NSColor {
    let keys = ["Speed","Accel X","Voltage","CPU"]
    let i = keys.firstIndex(of:c.name) ?? c.name.utf8.reduce(0) { ($0+Int($1))%6 }
    return NSColor(rgb:(dark ? [0x64bbff,0x44d0b1,0xc2a1ff,0x80b4df,0xeda9cc,0x9dca71] :
                             [0x0868aa,0x007e71,0x7352ac,0x365f8e,0x924870,0x557124])[i])
}
func valueString(_ sample: Sample?, _ c: Channel, precise: Bool = false) -> String {
    if c.coordinate && !precise { return "Private" }
    if let label = sample?.label { return String(label.prefix(32)) }
    guard let y = sample?.y else { return "—" }
    return (abs(y) >= 100000 ? String(format:"%.3g",y) : decimal(y,c.coordinate ? 6 : 2))+" "+c.unit
}

struct Timeline: NSViewRepresentable {
    @ObservedObject var desk: Desk
    var second = false
    func makeNSView(context: Context) -> Plot { Plot() }
    func updateNSView(_ v: Plot, context: Context) {
        v.desk = desk; v.second = second; v.needsDisplay = true
        v.setAccessibilityLabel("Timeline, "+desk.displayed.map(\.name).joined(separator:", ")+", "+elapsed(desk.cursor))
    }
}

final class Plot: NSView {
    weak var desk: Desk?
    var second = false
    var report = false
    var reportChannels: [Channel]?
    var reportSources: [String:String]?
    var reportRange: ClosedRange<Double>?
    var redacted = false
    var cacheKey = "", points: [Int:[Point]] = [:], overview = [Point]()
    private var traces = [Int:CGImage]()
    // A moving playhead does not change the paths. Retain just their pixels for
    // dense replay windows. Reports always use the original vector geometry.
    private func trace(_ id: Int, rect: CGRect, count: Int, paint: ()->Void) {
        guard count > 350, !report, desk?.recording == false, let g = NSGraphicsContext.current?.cgContext else {
            paint(); return
        }
        if traces[id] == nil {
            let scale = 2.0
            guard let bitmap = CGContext(data:nil,width:Int(ceil(rect.width*scale)),height:Int(ceil(rect.height*scale)),
                   bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                   bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { paint(); return }
            bitmap.scaleBy(x:scale,y:scale)
            bitmap.translateBy(x:-rect.minX,y:-rect.minY)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext:bitmap,flipped:true)
            paint()
            NSGraphicsContext.restoreGraphicsState()
            traces[id] = bitmap.makeImage()
        }
        if let image = traces[id] { g.draw(image,in:rect) }
    }
    var down: NSPoint?, drag: NSPoint?
    var laneHeight = 1.0
    var plotLeft: Double { bounds.width < 550 ? 94 : 122 }
    var plotWidth: Double { max(10,bounds.width-plotLeft-16) }
    var margin: Double { 86 }
    var bottom: Double { report ? 44 : 66 }
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func resetCursorRects() { addCursorRect(bounds,cursor:.crosshair) }
    func position(_ p: NSPoint) -> Double {
        guard let d = desk else { return 0 }
        let range = p.y > bounds.height-bottom ? 0...max(1,d.duration) : d.range
        return range.lowerBound+min(1,max(0,(p.x-plotLeft)/plotWidth))*(range.upperBound-range.lowerBound)
    }
    override func mouseDown(with e: NSEvent) {
        guard let d = desk else { return }
        let p = convert(e.locationInWindow,from:nil)
        d.playing = false
        if p.x < plotLeft {
            let index = Int(floor((p.y-margin)/laneHeight))
            if d.displayed.indices.contains(index) { d.selected = d.displayed[index]; d.inspection = true }
            return
        }
        let t = position(p)
        if e.modifierFlags.contains(.shift) { d.a = t; return }
        if e.modifierFlags.contains(.option) { d.b = t; return }
        if e.clickCount > 1 { d.fit(); return }
        if p.y > 26 && p.y < margin, let m = d.session?.events.filter({ ($0.kind == "usb") == (p.y > 56) })
            .min(by:{abs($0.time-t) < abs($1.time-t)}), abs(m.time-t) < (d.range.upperBound-d.range.lowerBound)*0.07 {
            d.jump(m); return
        }
        down = p; drag = nil; d.follow = false; d.seek(t)
    }
    override func mouseDragged(with e: NSEvent) {
        guard let p = down else { return }
        let loc = convert(e.locationInWindow,from:nil)
        if p.y < 27 || p.y > bounds.height-bottom || e.modifierFlags.contains(.command) { desk?.seek(position(loc)) }
        else { drag = loc; needsDisplay = true }
    }
    override func mouseUp(with e: NSEvent) {
        if let p = down,let q = drag,abs(q.x-p.x) > 5 {
            desk?.zoom(position(p),position(NSPoint(x:q.x,y:p.y)))
        }
        down = nil; drag = nil; needsDisplay = true
    }
    override func scrollWheel(with e: NSEvent) {
        guard let d = desk else { return }
        let span = d.range.upperBound-d.range.lowerBound
        let x = e.scrollingDeltaX*span/plotWidth, y = min(0.4,max(-0.4,e.scrollingDeltaY/150))
        d.zoom(d.range.lowerBound+x+span*y,d.range.upperBound+x-span*y)
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let d = desk, let s = second ? d.other : d.session else { return }
        let dark = effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .darkAqua && !report
        let paper = NSColor(rgb:dark ? 0x191c20 : 0xffffff)
        let ink = NSColor(rgb:dark ? 0xe6eaed : 0x202931)
        let sub = NSColor(rgb:dark ? 0xa4afb9 : 0x586774)
        let line = NSColor(rgb:dark ? 0x353b40 : 0xe2e6e9)
        let amber = NSColor(rgb:dark ? 0xf2bb62 : 0xa36208)
        let blue = NSColor(rgb:dark ? 0x79c3ec : 0x196e99)
        let light = NSColor(rgb:dark ? 0x22262b : 0xf5f7f8)
        func fill(_ x: Double,_ y: Double,_ w: Double,_ h: Double,_ color: NSColor) {
            color.setFill(); NSRect(x:x,y:y,width:w,height:h).fill()
        }
        func text(_ str: String,_ x: Double,_ y: Double,_ size: Double,_ color: NSColor,
                  _ bold: Bool = false,_ mono: Bool = false,_ width: Double = 200) {
            let weight: NSFont.Weight = bold ? .semibold : .regular
            let font = mono ? NSFont.monospacedDigitSystemFont(ofSize:size,weight:weight) : NSFont.systemFont(ofSize:size,weight:weight)
            let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
            (str as NSString).draw(in:NSRect(x:x,y:y,width:max(1,width),height:size+6),
                withAttributes:[.font:font,.foregroundColor:color,.paragraphStyle:style])
        }
        paper.setFill(); bounds.fill()
        let shift = second ? d.comparisonShift : 0
        let r = reportRange ?? d.range
        let window = (r.lowerBound+shift)...(r.upperBound+shift)
        let span = max(0.0001,window.upperBound-window.lowerBound)
        let left = plotLeft, w = plotWidth, h = bounds.height
        let head = d.cursor+shift
        let channels = reportChannels ?? d.displayed
        let rows: [Channel?] = channels.map { c in
            if !second { return c }
            let matches = s.info.channels.filter { $0.name == c.name && $0.unit == c.unit && $0.categorical == c.categorical }
            return matches.first { $0.source == c.source } ?? (matches.count == 1 ? matches.first : nil)
        }
        func x(_ t: Double) -> Double { left+w*(t-window.lowerBound)/span }
        let key = "\(s.info.id)-\(window)-\(w)-\(h)-\(dark)-\(channels.map(\.id))-\(s.info.count)-\(s.annotations.offsets)"
        if cacheKey != key {
            cacheKey = key; points = [:]; traces = [:]
            do {
                let last = report && window.upperBound < s.info.duration ? max(window.lowerBound,window.upperBound.nextDown) : window.upperBound
                for c in rows.compactMap({$0}) {
                    points[c.id] = try s.plot(c,window.lowerBound...last,pixels:Int(w*1.5))
                }
                if !report,let first = rows.compactMap({$0}).first {
                    overview = try s.plot(first,0...max(1,s.info.duration),pixels:Int(w))
                }
            } catch { DispatchQueue.main.async { d.message = "Damaged interval • "+error.localizedDescription } }
        }
        let marks = s.events.filter { $0.time <= window.upperBound && ($0.end ?? $0.time) >= window.lowerBound }
        laneHeight = max(1,(h-margin-bottom)/Double(max(1,rows.count)))
        fill(0,0,bounds.width,margin,light)
        for y in [27.0,55.0,margin,h-bottom] { fill(0,y,bounds.width,1,line) }
        text("ELAPSED",14,7,10,sub,true)
        text("Events",14,33,12,ink,true)
        text("USB",14,62,12,ink,true)
        if !marks.contains(where:{$0.kind == "usb"}) {
            text(s.events.contains(where:{$0.kind == "usb"}) ? "No USB events here" : "No events imported",left+9,62,11,sub)
        }
        let ticks = max(2,Int(w/89))
        for i in 0...ticks {
            let t = window.lowerBound+Double(i)/Double(ticks)*span, px = x(t)
            fill(round(px),27,0.7,h-bottom-27,line)
            let labelX = min(bounds.width-61,max(left,px-23))
            if !window.contains(head) || abs(labelX+25-x(head)) > 72 {
                text(elapsed(t),labelX,6,11,sub,false,true,62)
            }
        }
        for (i,row) in rows.enumerated() {
            let y = margin+laneHeight*Double(i)
            fill(0,y,bounds.width,0.75,line)
            guard let c = row else { text("No match",14,y+12,12,sub); continue }
            let color = channelTint(c,dark)
            if c == d.selected && !report {
                fill(0,y+1,left,laneHeight-1,color.withAlphaComponent(0.055)); fill(0,y+1,3,laneHeight-1,color)
            }
            let pts = points[c.id] ?? []
            let lower = pts.map(\.y).min() ?? 0, upper = pts.map(\.y).max() ?? 1
            let amp = max(0.00001,upper-lower)
            let missing = s.gaps(c).contains { $0.time <= head && ($0.end ?? .infinity) > head }
            let label = redacted ? safeField(c) : c.name
            let top = y+max(7,(laneHeight-53)/2)
            text(label,13,top,13,ink,true,false,left-17)
            let sample = s.current(c,head)
            text(missing ? "No data" : (redacted ? publicValue(sample,c,window) : valueString(sample,c,precise:d.revealGPS && !report)),
                 13,top+19,left < 110 ? 12 : 14,missing ? amber : color,true,true,left-17)
            if laneHeight >= 70 {
                text(redacted ? (reportSources?[c.source] ?? "Source") : c.source,13,top+40,10.5,sub,false,false,left-17)
            }
            for j in 1...3 { fill(left,y+laneHeight*Double(j)/4,w,0.55,line.withAlphaComponent(0.72)) }
            for m in s.gaps(c) {
                let start = max(left,x(m.time)), end = min(left+w,x(m.end ?? s.info.duration))
                if end > start {
                    fill(start,y+1,end-start,laneHeight-1,amber.withAlphaComponent(0.105))
                    if end-start > 86 { text("GAP  "+decimal((m.end ?? s.info.duration)-m.time,1)+" s",start+9,y+10,11,amber,true,true) }
                }
            }
            trace(c.id,rect:CGRect(x:left,y:y,width:w,height:laneHeight),count:pts.count) {
                let path = NSBezierPath()
                NSGraphicsContext.saveGraphicsState()
                NSRect(x:left,y:y+1,width:w,height:laneHeight-1).clip()
                for (j,p) in pts.enumerated() {
                    let norm = upper == lower ? 0.5 : (p.y-lower)/amp
                    let pos = NSPoint(x:x(p.t),y:y+laneHeight*(0.83-0.66*norm))
                    if p.broken || j == 0 { path.move(to:pos) } else { path.line(to:pos) }
                    if pts.count < 64 || p.broken {
                        color.setFill()
                        NSBezierPath(ovalIn:NSRect(x:pos.x-2,y:pos.y-2,width:4,height:4)).fill()
                    }
                }
                path.lineWidth = pts.count > Int(w) ? 1.1 : 1.7; path.lineJoinStyle = .round
                color.setStroke(); path.stroke()
                if pts.isEmpty { text(c.categorical ? "Categorical • step to inspect" : "Waiting for samples",left+10,y+12,12,sub) }
                NSGraphicsContext.restoreGraphicsState()
            }
            if !pts.isEmpty && laneHeight > 72 && (!c.coordinate || d.revealGPS) {
                text(String(format:"%.3g",upper),left+5,y+3,10,sub,false,true,60)
                text(String(format:"%.3g",lower),left+5,y+laneHeight-15,10,sub,false,true,60)
            }
        }
        fill(left,0,1,h-bottom,line)
        if rows.isEmpty { text("Waiting for channels",left+20,margin+30,14,sub) }
        for (i,m) in marks.enumerated() {
            let px = max(left,x(m.time)), usb = m.kind == "usb"
            let cy = usb ? 70.0 : 41.0
            let color = m.kind == "gap" || m.title.contains("disconnected") ? amber : blue
            let next = marks.dropFirst(i+1).first { ($0.kind == "usb") == usb }
            let space = min(bounds.width-4,next.map { x($0.time) } ?? bounds.width)-px-13
            fill(px,cy-8,2,16,color)
            fill(px,cy-8,6,5,color)
            let title = usb ? (m.title.components(separatedBy:" • ").first ?? "USB") : m.title
            let visibleTitle = redacted ? publicKind(m) : title
            if space > 44 { text(visibleTitle,px+9,cy-8,11,color,true,false,space) }
            else if i == 0 && px > left+130 { text(visibleTitle,px-116,cy-8,11,color,true,false,111) }
        }
        if let interval = d.selection {
            let l = max(left,x(interval.lowerBound+shift)), u = min(left+w,x(interval.upperBound+shift))
            if u>l { fill(l,margin,u-l,h-bottom-margin,blue.withAlphaComponent(0.045)) }
        }
        for (name,t) in [("A",d.a),("B",d.b)] {
            if let t = t,window.contains(t+shift) {
                let px = x(t+shift)
                fill(px,margin,1,h-bottom-margin,blue)
                fill(px-7,h-bottom-15,15,15,blue); text(name,px-3.5,h-bottom-15,10,.white,true)
            }
        }
        if let a = down, let b = drag { fill(min(a.x,b.x),margin,abs(b.x-a.x),h-bottom-margin,blue.withAlphaComponent(0.16)) }
        if window.contains(head) {
            let px = x(head)
            fill(px,25,1.25,h-bottom-25,ink.withAlphaComponent(0.8))
            let bx = min(bounds.width-72,max(left,px-34))
            fill(bx,2,70,22,ink); text(elapsed(head),bx+10,5,12,paper,true,true,60)
        }
        if report {
            text("Elapsed s • UTC "+utcString(s.info.utc)+" • aligned elapsed • uncertainty varies per channel",14,h-31,12,ink,false,false,bounds.width-28)
        } else {
            text("Overview",14,h-48,12,sub,true)
            text(elapsed(s.info.duration),14,h-30,11,sub,false,true)
            fill(left,h-53,w,40,light)
            let maxT = max(s.info.duration,1)
            let lo = overview.map(\.y).min() ?? 0, hi = overview.map(\.y).max() ?? 1
            trace(-1,rect:CGRect(x:left,y:h-53,width:w,height:40),count:overview.count) {
                let path = NSBezierPath()
                for (i,p) in overview.enumerated() {
                    let pos = NSPoint(x:left+w*p.t/maxT,y:h-19-28*(p.y-lo)/max(0.0001,hi-lo))
                    if i == 0 || p.broken { path.move(to:pos) } else { path.line(to:pos) }
                }
                sub.withAlphaComponent(0.65).setStroke(); path.stroke()
            }
            let l = left+max(0,window.lowerBound/maxT)*w, right = left+min(1,window.upperBound/maxT)*w
            if right>l {
                fill(l,h-53,right-l,40,blue.withAlphaComponent(0.1))
                blue.setStroke(); NSBezierPath(rect:NSRect(x:l,y:h-53,width:right-l,height:40)).stroke()
            }
            fill(left+w*head/maxT,h-53,1.5,40,ink)
        }
    }
}
