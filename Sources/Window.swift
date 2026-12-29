import SwiftUI

struct Caption: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text.uppercased()).font(.system(size:10,weight:.semibold)).tracking(1).foregroundColor(.secondary)
    }
}
struct Tool: View {
    let name,icon: String
    var active: Bool
    let action: ()->Void
    init(_ name: String,_ icon: String,active: Bool = false,_ perform: @escaping ()->Void) {
        self.name = name; self.icon = icon; self.active = active; action = perform
    }
    var body: some View {
        Button(action:action) {
            Image(systemName:icon).font(.system(size:14,weight:.medium)).frame(width:25,height:25)
                .foregroundColor(active ? Color(nsColor:NSColor(rgb:0x3786b5)) : .primary).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(name).help(name)
    }
}

struct Console: View {
    @ObservedObject var d: Desk
    @Environment(\.colorScheme) var scheme
    var body: some View {
        GeometryReader { frame in
            let right = !d.focus && d.inspection && (frame.size.width >= 1190 || d.forcedInspector)
            VStack(spacing:0) {
                header(right)
                Divider()
                if !d.message.isEmpty || !d.faults.isEmpty { warning }
                if !d.loading.isEmpty {
                    ProgressView(d.loading).frame(maxWidth:.infinity,maxHeight:.infinity)
                } else if let s = d.session {
                    HStack(spacing:0) {
                        if !d.focus && (!right || frame.size.width > 980) {
                            Rail(d:d,s:s).frame(width:191); Divider()
                        }
                        VStack(spacing:0) {
                            HStack(spacing:0) {
                                if let other = d.other {
                                    VStack { Text(s.title).bold(); Timeline(desk:d) }
                                    Divider()
                                    VStack { Text(other.title).bold(); Timeline(desk:d,second:true) }
                                } else { Timeline(desk:d) }
                            }
                            Divider()
                            transport
                        }.frame(maxWidth:.infinity,maxHeight:.infinity)
                        if right { Divider(); Inspector(d:d,s:s).frame(width:260) }
                    }
                } else { welcome }
            }.background(Color(nsColor:.windowBackgroundColor)).accentColor(Color(nsColor:NSColor(rgb:scheme == .dark ? 0x71b7e6 : 0x12699e)))
        }.frame(minWidth:880,minHeight:570)
        .sheet(isPresented:$d.showLibrary) { LibraryView(d:d) }
        .sheet(isPresented:$d.showSettings) { SettingsView(d:d) }
        .sheet(isPresented:$d.showExport) { ExportView(d:d) }
    }
    var warningText: String {
        guard d.message.isEmpty, let name = d.faults.keys.sorted().first else { return d.message }
        let healthy = d.sources.filter { d.faults[$0] == nil }.joined(separator:", ")
        let problem = d.faults[name] ?? "Disconnected"
        let working = healthy.isEmpty ? "none" : healthy
        return "\(name) • \(problem). Check connection. Still receiving from \(working)."
    }
    var warning: some View {
        HStack {
            Image(systemName:d.other == nil ? "exclamationmark.triangle.fill" : "info.circle").foregroundColor(d.other == nil ? .orange : .blue)
            Text(warningText).lineLimit(3)
            Spacer()
            if !d.message.isEmpty { Tool("Dismiss","xmark") { d.message = "" } }
        }.font(.callout).padding(.horizontal,14).padding(.vertical,6).background((d.other == nil ? Color.orange : .blue).opacity(0.1))
    }
    func header(_ right: Bool) -> some View {
        HStack(spacing:12) {
            Tool("Recording library","books.vertical") { d.browse() }.disabled(d.recording)
            Divider().frame(height:20)
            VStack(alignment:.leading,spacing:3) {
                Text(d.session?.title ?? "Blackbox").font(.system(size:15,weight:.semibold)).lineLimit(1)
                if let s = d.session {
                    Text(utcString(s.info.utc).replacingOccurrences(of:"T",with:" ").prefix(19)+" UTC")
                        .font(.caption.monospacedDigit()).foregroundColor(.secondary).lineLimit(1)
                }
            }.contextMenu { Button("Recording details…") { d.rename() }.disabled(d.recording || d.session == nil) }
            if d.session != nil {
                HStack(spacing:5) {
                    Image(systemName:d.recording ? "circle.fill" : "play.circle")
                    Text(d.state).font(.system(size:10,weight:.bold)).tracking(0.5)
                }.foregroundColor(d.recording ? (d.paused ? Color.orange : Color(nsColor:NSColor(rgb:0xd7492c))) : .secondary)
                    .fixedSize()
            }
            Spacer()
            if d.session != nil {
                if d.recording {
                    Button("Capture incident") { d.capture?.trigger() }
                } else {
                    Menu {
                        Button("Import PortPilot events…") { d.usb() }
                        if d.session?.info.demo == true {
                            Button("Try bundled USB events…") { d.usb(fixture) }
                        }
                        Button("Align USB events…") { d.align("PortPilot USB") }
                        Divider()
                        Button("Recording details…") { d.rename() }
                        Button("Bookmark interval…") { d.note() }
                        Button(d.other == nil ? "Compare runs…" : "Close comparison") { d.compare(); if d.other == nil { d.focus = false } }
                    } label: { Label("Session",systemImage:"ellipsis.circle") }.fixedSize()
                    Tool("Export selection","square.and.arrow.up") { d.showExport = true }
                }
                Tool("Focus timeline","rectangle.expand.vertical",active:d.focus) { d.focus.toggle() }
                Tool("Toggle inspector","sidebar.right",active:right) { d.focus = false; d.forcedInspector = true; d.inspection = !right }
                Divider().frame(height:20)
            }
            Tool("Add source","plus") { d.setup() }.disabled(d.recording)
            Button { d.record() } label: {
                HStack(spacing:6) {
                    Image(systemName:d.recording ? "stop.fill" : "circle.fill").font(.system(size:10))
                        .foregroundColor(d.recording ? Color(nsColor:NSColor(rgb:0xd7492c)) : .primary)
                    Text(d.recording ? "Stop" : "Record").fontWeight(.medium)
                }.frame(minWidth:65)
            }.controlSize(.large).disabled(!d.loading.isEmpty)
        }.padding(.horizontal,16).frame(height:57)
    }
    var transport: some View {
        HStack(spacing:6) {
            Group {
            Tool("Previous sample","backward.end.fill") { d.step(false) }.disabled(d.recording)
            Tool(d.recording ? "Pause or resume recording" : "Play or pause","\(d.playing || (d.recording && !d.paused) ? "pause" : "play").fill") { d.play() }
            Tool("Next sample","forward.end.fill") { d.step(true) }.disabled(d.recording)
            Tool("Next event","flag") { d.next() }.disabled(d.recording)
            Menu(String(format:"%g×",d.speed)) {
                ForEach([0.1,0.25,0.5,1,2,4,8,16],id:\.self) { n in
                    Button(String(format:"%g×",n)) { d.speed = n }
                }
            }.frame(width:59).disabled(d.recording)
            }
            Spacer(minLength:1)
            Text(elapsed(d.cursor)).font(.system(size:15,weight:.medium).monospacedDigit()).fixedSize()
            Spacer(minLength:1)
            HStack(spacing:8) {
                Button("A") { d.a = d.cursor }.help("Start cursor • Shift-click")
                Button("B") { d.b = d.cursor }.help("End cursor • Option-click")
                if d.a != nil || d.b != nil {
                    Tool("Clear cursors","xmark") { d.a = nil; d.b = nil; d.selectedEvent = nil }
                }
            }.controlSize(.small)
            Button(d.recording ? "Live" : "Fit") { d.fit() }.help("Fit session")
            Tool("Add marker • M","bookmark") { d.mark() }
        }.padding(.horizontal,13).frame(height:49)
    }
    var welcome: some View {
        VStack(alignment:.leading,spacing:19) {
            Spacer()
            HStack(spacing:17) {
                Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:72,height:72)
                VStack(alignment:.leading,spacing:5) {
                    Text("Blackbox").font(.system(size:28,weight:.semibold))
                    Text("Record and replay instruments on one timeline.").foregroundColor(.secondary)
                }
            }
            Divider()
            if !d.profiles.isEmpty || d.simulator {
                Caption("Ready to record")
                if d.simulator { Text("Simulated bench • 4 sources") }
                else {
                    ScrollView {
                    ForEach(d.profiles) { p in
                        HStack {
                            Text(p.name).lineLimit(1); Spacer(); Text(p.transport.rawValue).foregroundColor(.secondary)
                            Tool("Remove source","minus.circle") { d.profiles.removeAll { $0.id == p.id } }
                        }
                    }
                    }.frame(height:min(100,CGFloat(d.profiles.count)*32))
                }
            }
            Group {
            action("Try a sample recording","Bench test 07  ·  90 seconds, four sources","waveform.path.ecg") { d.bench() }
            action("Connect a source","Preview a serial device, Pi or network feed","cable.connector") { d.setup() }
            action("Open recording","Blackbox session, CSV, JSON Lines or NMEA","folder") { d.open() }
            }
            Divider()
            HStack {
                Button("Run live simulator") { d.setup(true) }
                Button("Recent recordings") { d.browse() }
                Spacer()
                Tool("Settings","gearshape") { d.showSettings = true }
            }
            Text("Plots use each channel’s units. Time starts at zero on this Mac. Source clocks and uncertainty appear in the inspector.")
                .font(.callout).foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            Spacer()
        }.frame(width:436).frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    func action(_ title: String,_ subtitle: String,_ icon: String,_ perform: @escaping ()->Void) -> some View {
        Button(action:perform) {
            HStack(spacing:16) {
                Image(systemName:icon).font(.system(size:21)).foregroundColor(.accentColor).frame(width:30)
                VStack(alignment:.leading,spacing:4) {
                    Text(title).font(.system(size:15,weight:.medium))
                    Text(subtitle).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundColor(.secondary)
            }.padding(.vertical,3).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct Rail: View {
    @ObservedObject var d: Desk
    let s: Archive
    @Environment(\.colorScheme) var scheme
    @State var expanded = Set<String>()
    var body: some View {
        VStack(spacing:0) {
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    HStack { Caption("Sources"); Spacer(); Text("\(d.sources.count)").foregroundColor(.secondary) }
                    ForEach(d.sources,id:\.self) { name in source(name) }
                    Divider()
                    Caption("Channels")
                    ForEach(d.displayed,id:\.id) { c in item(c) }
                    Menu("Show channel") {
                        ForEach(d.channels.filter { !d.visible.contains($0.id) },id:\.id) { c in
                            Button(c.key+" • "+c.unit) { d.toggle(c) }
                        }
                    }.disabled(d.channels.count == d.visible.count)
                }.padding(13)
            }
            Divider()
            HStack {
                Tool("Settings","gearshape") { d.showSettings = true }
                Spacer()
                Text(d.recording ? "Local capture" : s.info.state).font(.caption).foregroundColor(.secondary)
            }.padding(.horizontal,13).frame(height:49)
        }
    }
    func source(_ name: String) -> some View {
        let list = d.channels.filter { $0.source == name }
        let issue = s.events.first { $0.kind == "gap" && $0.channel == nil && $0.source == name && $0.time <= d.cursor && ($0.end ?? .infinity)>d.cursor }
        let failed = issue != nil || d.faults[name] != nil
        return VStack(alignment:.leading,spacing:7) {
            Button {
                if expanded.contains(name) { expanded.remove(name) } else { expanded.insert(name) }
            } label: {
                HStack(spacing:8) {
                    Image(systemName:failed ? "exclamationmark.triangle" : (list.isEmpty ? "clock" : "checkmark.circle"))
                        .foregroundColor(failed ? .orange : .secondary)
                    VStack(alignment:.leading,spacing:3) {
                        Text(name).fontWeight(.medium).lineLimit(1).help(name)
                        Text(failed ? "Signal lost" : (list.isEmpty ? "Waiting" : "\(list.count) channels · "+(d.recording ? "Live" : "Recorded")))
                            .font(.caption).foregroundColor(failed ? .orange : .secondary)
                    }
                    Spacer(minLength:0)
                    Image(systemName:expanded.contains(name) ? "chevron.down" : "chevron.right").font(.caption2)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if expanded.contains(name) {
                ForEach(list,id:\.id) { c in
                    Button { d.toggle(c) } label: {
                        Label(c.name+" "+c.unit,systemImage:d.visible.contains(c.id) ? "checkmark.square" : "square").lineLimit(1)
                    }.buttonStyle(.plain).font(.caption)
                }
            }
        }
    }
    func item(_ c: Channel) -> some View {
        Button { d.selected = c } label: {
            HStack(spacing:8) {
                Rectangle().fill(Color(nsColor:channelTint(c,scheme == .dark))).frame(width:8,height:8)
                Text(c.name).lineLimit(1)
                Spacer(minLength:0)
                if d.pinned.contains(c.id) { Image(systemName:"pin.fill").font(.caption) }
                Image(systemName:"ellipsis").foregroundColor(.secondary)
            }.contentShape(Rectangle()).padding(.vertical,3)
        }.buttonStyle(.plain).help("Select • right-click to reorder, pin or hide")
        .contextMenu {
            Button(d.pinned.contains(c.id) ? "Unpin" : "Pin to top") {
                if d.pinned.contains(c.id) { d.pinned.remove(c.id) } else { d.pinned.insert(c.id) }
            }
            Button("Move up") { d.move(c.id,-1) }
            Button("Move down") { d.move(c.id,1) }
            Button("Hide") { d.toggle(c) }
        }
    }
}
