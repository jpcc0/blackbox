import SwiftUI

struct LibraryView: View {
    @ObservedObject var d: Desk
    @State private var query = ""
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Recording library").font(.title2.bold())
            TextField("Search names, tags and notes",text:$query)
            if d.library.isEmpty { Text("No local recordings yet. Start a session or try a sample.").foregroundColor(.secondary) }
            List(d.library.filter { query.isEmpty || ($0.name+" "+$0.notes.tags+" "+$0.notes.notes).localizedCaseInsensitiveContains(query) }) { item in
                Button {
                    d.showLibrary = false; d.open(item.id)
                } label: {
                    VStack(alignment:.leading,spacing:5) {
                        HStack { Text(item.name).fontWeight(.medium); Spacer(); Text(elapsed(item.info.duration)).monospacedDigit() }
                        Text("\(Set(item.info.channels.map(\.source)).count) sources  ·  "+(item.info.state == "Recording" ? "Recovery needed" : item.info.state)+"  ·  "+utcString(item.info.utc)).foregroundColor(.secondary)
                        if !item.notes.tags.isEmpty || !item.notes.notes.isEmpty { Text(item.notes.tags+" "+item.notes.notes).font(.caption).lineLimit(2) }
                    }.padding(.vertical,5).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.open(home) }
                Spacer()
                Button("Done") { d.showLibrary = false }.keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width:570,height:420)
    }
}

struct SettingsView: View {
    @ObservedObject var d: Desk
    func number(_ title: String,_ value: Binding<Double>,_ limits: ClosedRange<Double> = 0...3600) -> some View {
        HStack {
            Text(title); Spacer()
            TextField(title,value:value,format:.number).labelsHidden().multilineTextAlignment(.trailing).frame(width:72)
            Stepper(title,value:value,in:limits,step:0.1).labelsHidden()
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Recording settings").font(.title2.bold())
            Toggle("Incident capture only",isOn:$d.rules.armed)
            Text("For the next recording, keep a bounded rolling buffer and save only trigger windows. Overlapping windows extend automatically.").foregroundColor(.secondary).fixedSize(horizontal:false,vertical:true)
            Group {
            number("Pre-roll (s)",$d.rules.pre)
            number("Post-roll (s)",$d.rules.post)
            Divider()
            HStack { Toggle("Source loss",isOn:$d.rules.loss); Toggle("Invalid GPS fix",isOn:$d.rules.fix) }
            HStack { Toggle("",isOn:$d.rules.voltage).accessibilityLabel("Voltage trigger"); number("Voltage below (V)",$d.rules.low) }
            HStack { Toggle("",isOn:$d.rules.motion).accessibilityLabel("Motion trigger"); number("Horizontal acceleration above (g)",$d.rules.spike) }
            }
            Group {
                number("Minimum threshold duration (s)",$d.rules.duration)
                number("Hysteresis (channel units)",$d.rules.hysteresis)
                number("Cooldown (s)",$d.rules.cooldown)
                Divider()
                Toggle("Reveal precise GPS in this window",isOn:$d.revealGPS)
                HStack {
                    Text("Shareable exports omit precise GPS.").font(.caption).foregroundColor(.secondary)
                    Spacer()
                    Button("Done") {
                        do {
                            try files.createDirectory(at:home,withIntermediateDirectories:true)
                            try writeJSON(d.rules,home.appendingPathComponent("triggers.json"))
                        } catch { d.message = error.localizedDescription }
                        d.showSettings = false
                    }.keyboardShortcut(.defaultAction)
                }
            }
        }.padding(22).frame(width:460)
    }
}
