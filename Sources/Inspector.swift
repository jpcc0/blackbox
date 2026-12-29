import SwiftUI

struct PathFix {
    var t,x,y,distance: Double
    var start: Bool
}

struct RouteView: View {
    @ObservedObject var d: Desk
    let lat,lon: Channel
    @State private var route = [PathFix]()
    @Environment(\.colorScheme) var scheme
    private var current: PathFix? {
        guard d.session?.current(lat,d.cursor) != nil else { return nil }
        return route.last { $0.t <= d.cursor }
    }
    func reload() {
        guard let s = d.session else { return }
        let gaps = s.gaps(lat)
        var fixes = [PathFix](), distance = 0.0
        let lats = (try? s.plot(lat,0...max(1,d.duration),pixels:2000)) ?? []
        guard let origin = lats.first,let lng = s.nearest(lon,origin.t)?.y else { route = []; return }
        for row in lats {
            guard let b = s.nearest(lon,row.t),let v = b.y,abs(b.t-row.t) < 0.01 else { continue }
            let x = (v-lng)*111320*cos(origin.y*Double.pi/180), y = (row.y-origin.y)*111320
            let start = row.broken || (fixes.last.map { p in gaps.contains { $0.time > p.t && $0.time <= row.t } } ?? true)
            if let p = fixes.last,!start { distance += hypot(x-p.x,y-p.y) }
            fixes.append(PathFix(t:row.t,x:x,y:y,distance:distance,start:start))
        }
        route = fixes
    }
    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            HStack {
                Caption("Local route")
                Spacer()
                Text(current == nil ? "No position" : "Offline").font(.caption).foregroundColor(current == nil ? .orange : .secondary)
            }
            Canvas { context,size in
                let minX = route.map(\.x).min() ?? 0, maxX = route.map(\.x).max() ?? 0
                let minY = route.map(\.y).min() ?? 0, maxY = route.map(\.y).max() ?? 0
                let scale = min((size.width-40)/max(1,maxX-minX),(size.height-42)/max(1,maxY-minY))
                func pos(_ p: PathFix) -> CGPoint {
                    CGPoint(x:size.width/2+(p.x-(minX+maxX)/2)*scale,y:size.height/2-(p.y-(minY+maxY)/2)*scale)
                }
                var grid = Path()
                for n in stride(from:0.0,through:max(size.width,size.height),by:21) {
                    grid.move(to:CGPoint(x:0,y:n)); grid.addLine(to:CGPoint(x:size.width,y:n))
                    grid.move(to:CGPoint(x:n,y:0)); grid.addLine(to:CGPoint(x:n,y:size.height))
                }
                context.stroke(grid,with:.color(.secondary.opacity(0.15)),lineWidth:0.6)
                var trace = Path(), traveled = Path()
                for (i,p) in route.enumerated() {
                    if i == 0 || p.start { trace.move(to:pos(p)) } else { trace.addLine(to:pos(p)) }
                    if p.t <= d.cursor {
                        if i == 0 || p.start { traveled.move(to:pos(p)) } else { traveled.addLine(to:pos(p)) }
                    }
                }
                context.stroke(trace,with:.color(.secondary.opacity(0.6)),lineWidth:2)
                context.stroke(traveled,with:.color(.teal),lineWidth:2.5)
                if let p = current {
                    let pt = pos(p)
                    let circle = Path(ellipseIn:CGRect(x:pt.x-5,y:pt.y-5,width:10,height:10))
                    context.fill(circle,with:.color(.blue)); context.stroke(circle,with:.color(.white),lineWidth:2)
                }
                let meters = pow(10,floor(log10(65/scale)))
                context.fill(Path(CGRect(x:9,y:size.height-7,width:meters*scale,height:1.5)),with:.color(.secondary))
                context.draw(Text(decimal(meters,meters<1 ? 2 : 0)+" m").font(.caption2),at:CGPoint(x:9,y:size.height-15),anchor:.leading)
                context.draw(Text("↑ N").font(.caption.bold()),at:CGPoint(x:size.width-19,y:13))
            }.frame(height:134).background(Color.secondary.opacity(0.05)).accessibilityLabel("Offline GPS route")
            HStack {
                Text(decimal((route.last {$0.t <= d.cursor}?.distance ?? 0),0)+" m")
                Spacer()
                ForEach(["Speed","Altitude"],id:\.self) { field in
                    if let c = d.channels.first(where:{$0.source == lat.source && $0.name == field}) {
                        Text(valueString(d.session?.current(c,d.cursor),c))
                    }
                }
            }.font(.caption.monospacedDigit())
            if d.revealGPS {
                Text(valueString(d.session?.current(lat,d.cursor),lat,precise:true)+"  "+valueString(d.session?.current(lon,d.cursor),lon,precise:true)).font(.caption.monospacedDigit())
            }
        }.onAppear(perform:reload).onChange(of:Int(d.duration)) { _ in reload() }
        .onChange(of:d.session?.annotations.offsets ?? [:]) { _ in reload() }
    }
}

struct Inspector: View {
    @ObservedObject var d: Desk
    let s: Archive
    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:14) {
                HStack {
                    Caption("Inspector")
                    Spacer()
                    Text(elapsed(d.cursor)).font(.system(size:13,weight:.semibold).monospacedDigit())
                }
                if let m = d.currentEvent { incident(m) }
                if let range = d.selection,let c = d.selected { interval(c,range) }
                if let lat = d.channels.first(where:{ ["lat","latitude"].contains($0.name.lowercased()) }),
                   let lon = d.channels.first(where:{ $0.source == lat.source && ["longitude","lon","lng"].contains($0.name.lowercased()) }) {
                    Divider()
                    RouteView(d:d,lat:lat,lon:lon).id(s.info.id)
                }
                if let c = d.selected { details(c) }
                Divider()
                Group {
                Caption("Event log")
                ForEach(s.events.prefix(150)) { m in
                    Button { d.jump(m) } label: {
                        HStack(alignment:.top,spacing:8) {
                            Text(elapsed(m.time)).monospacedDigit().foregroundColor(.secondary)
                            Text(m.title).lineLimit(3).multilineTextAlignment(.leading)
                            Spacer(minLength:0)
                        }
                    }.buttonStyle(.plain).font(.caption)
                }
                if s.events.isEmpty { Text("No events yet").foregroundColor(.secondary) }
                Divider()
                Text("Host UTC  "+utcString(s.info.utc)).font(.caption).textSelection(.enabled)
                Text("\(s.info.count) readings · \(s.info.dropped) dropped\n\(s.info.missing) missing · \(s.info.duplicates) duplicates\n\(s.info.late) out of order · peak write \(decimal(s.info.maxCommitMS,1)) ms").font(.caption).foregroundColor(.secondary)
                }
            }.padding(15).frame(maxWidth:.infinity,alignment:.leading)
        }
    }
    @ViewBuilder func details(_ c: Channel) -> some View {
        let sample = s.current(c,d.cursor)
        let stale = sample.map { d.cursor - $0.t > 2.5 } ?? false
        Divider()
        HStack {
            Text(c.name).fontWeight(.semibold).lineLimit(1)
            Spacer()
            Text(stale ? "Stale" : valueString(sample,c,precise:d.revealGPS)).monospacedDigit().lineLimit(1)
        }
        VStack(alignment:.leading,spacing:5) {
            Text(sample?.uncertainty.map { "Timing ±"+decimal(1000*$0,1)+" ms" } ?? "Timing approximate • unknown error")
            if let v = sample {
                Text("Arrival  "+elapsed(v.received-s.info.anchor)+"   #"+String(v.seq))
                if let stamp = v.stamp { Text("Source  "+stamp+" "+v.stampUnit) }
                if !v.flags.isEmpty { Text(v.flags) }
                if let raw = v.raw {
                    DisclosureGroup("Raw message") {
                        Text(String(decoding:raw.prefix(2048),as:UTF8.self)).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                    }
                }
            }
            if let fix = d.channels.first(where:{$0.source == c.source && $0.name == "Fix"}) {
                Text("GPS fix  "+valueString(s.current(fix,d.cursor),fix))
            }
            if !d.recording {
                Button("Align source  "+decimal(s.offset(c),3)+" s") { d.align(c.source) }.buttonStyle(.link)
            }
        }.font(.caption).foregroundColor(.secondary)
    }
    @ViewBuilder func incident(_ m: Mark) -> some View {
        let end = m.end ?? m.time+0.1
        Divider()
        Text(m.title).font(.headline)
        if let utc = m.utc {
            Text(utc).font(.caption)
            Text("USB offset \(decimal(s.annotations.usbOffset,3)) s · "+(s.annotations.usbUncertainty.map { "±\(decimal($0,3)) s" } ?? "approximate")).font(.caption)
        }
        VStack(spacing:6) {
            HStack {
                Text("Samples"); Spacer()
                ForEach(["Before","During","After"],id:\.self) { Text($0).frame(width:40) }
            }.foregroundColor(.secondary)
            ForEach(d.displayed.prefix(6),id:\.id) { c in
                HStack {
                    Text(c.name).lineLimit(1); Spacer()
                    let width = max(0.1,end-m.time)
                    ForEach([m.time-width,m.time,end],id:\.self) { start in
                        let count = s.stats(c,start...(start+width)).count
                        Text(String(count)).monospacedDigit().foregroundColor(count == 0 ? .orange : .primary).frame(width:40)
                    }
                }
            }
        }.font(.caption)
        Text("Equal windows • timing alone cannot establish cause.").font(.caption).foregroundColor(.secondary)
    }
    @ViewBuilder func interval(_ c: Channel, _ r: ClosedRange<Double>) -> some View {
        let stats = s.stats(c,r)
        Divider()
        HStack { Caption("A – B"); Spacer(); Text("Δ "+decimal(r.upperBound-r.lowerBound,3)+" s").bold() }
        VStack(alignment:.leading,spacing:4) {
            Text(elapsed(r.lowerBound)+"  →  "+elapsed(r.upperBound))
            Text("\(c.name) · \(stats.count) samples · \(decimal(stats.missing,1)) s missing")
            if let l = stats.low,let h = stats.high,let avg = stats.mean,!c.coordinate || d.revealGPS {
                Text("Min \(decimal(l))   Max \(decimal(h))   Mean \(decimal(avg))")
            }
            if !d.recording { Button("Bookmark interval…") { d.note() }.buttonStyle(.link) }
        }.font(.caption.monospacedDigit())
    }
}
