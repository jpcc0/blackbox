import SwiftUI

private let setupAccent = Color(nsColor: NSColor(name: nil) { look in
    if look.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua {
        return NSColor(red: 0.35, green: 0.81, blue: 0.84, alpha: 1)
    }
    return NSColor(red: 0, green: 0.39, blue: 0.43, alpha: 1)
})

private extension Transport {
    var heading: String {
        switch self {
        case .serial: return "USB serial"
        case .pi: return "Raspberry Pi"
        case .file: return "Import file"
        default: return rawValue
        }
    }

    var icon: String {
        switch self {
        case .serial: return "cable.connector"
        case .http: return "globe"
        case .webSocket: return "bolt.horizontal"
        case .udp: return "antenna.radiowaves.left.and.right"
        case .mqtt: return "point.3.connected.trianglepath.dotted"
        case .pi: return "cpu"
        case .file: return "doc.badge.plus"
        }
    }

    var placeholder: String {
        switch self {
        case .http: return "https://sensor.example/data"
        case .webSocket: return "wss://sensor.example/stream"
        case .udp: return "127.0.0.1:8010"
        case .mqtt: return "mqtts://broker.example"
        case .pi: return "instrument-pi"
        default: return ""
        }
    }
}

private struct Heading: View {
    let label: String
    init(_ label: String) { self.label = label }
    var body: some View {
        Text(label.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(1.1)
            .foregroundColor(.secondary)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text)
            .font(.system(size: 12))
            .lineSpacing(2).foregroundColor(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct SourceForm: View {
    @ObservedObject var model: PreviewModel
    let save: (Bool) -> Void
    let cancel: () -> Void
    @State private var deleting = false
    @State private var expanded = false
    private var transport: Transport { model.profile.transport }
    private var isFile: Bool { !model.simulator && transport == .file }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 162)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if model.simulator { simulationInfo } else { configuration }
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                SignalPreview(model: model)
                    .frame(minWidth: 306, maxWidth: 370)
                    .background(Color(nsColor: .textBackgroundColor))
            }
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(minWidth: 840, idealWidth: 880, minHeight: 580, idealHeight: 630)
        .onChange(of: model.profile) { _ in model.reset() }
        .onChange(of: model.password) { _ in model.reset() }
        .onChange(of: model.forgetSecret) { _ in model.reset() }
        .onChange(of: model.profile.id) { _ in expanded = false }
        .alert("Remove this profile?", isPresented: $deleting) {
            Button("Cancel", role: .cancel) { }
            Button("Remove", role: .destructive) { model.removeSaved() }
        } message: {
            Text("The saved settings and any Keychain token will be removed. Existing recordings are unaffected.")
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Add source").font(.system(size: 19, weight: .semibold))
            Spacer()
            if !model.profiles.isEmpty {
                Menu("Saved profiles") {
                    ForEach(model.profiles) { p in
                        Button("\(p.name) · \(p.transport.rawValue)") { model.load(p) }
                    }
                }.fixedSize()
            }
        }
        .padding(.horizontal, 22)
        .frame(height: 58)
    }

    private func item(_ label: String, _ icon: String, _ selected: Bool,
                      action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .frame(width: 18)
                    .foregroundColor(selected ? setupAccent : .secondary)
                    .accessibilityHidden(true)
                Text(label).fontWeight(selected ? .semibold : .regular)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 33)
            .background(selected ? setupAccent.opacity(0.13) : .clear)
            .cornerRadius(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Heading("Input").padding(.leading, 10).padding(.bottom, 6)
            ForEach(Transport.allCases.filter { $0 != .file }, id: \.self) { t in
                item(t.heading, t.icon, t == transport && !model.simulator) { model.choose(t) }
            }
            Divider().padding(9)
            item("Import file", Transport.file.icon, isFile) { model.choose(.file) }
            item("Simulator", "waveform.path.ecg", model.simulator) { model.chooseSimulator() }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 24)
        .background(Color.primary.opacity(0.028))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if model.editingSaved {
                Button("Remove profile…") { deleting = true }
            } else {
                Label(model.simulator ? "Demo data only" : "Saved on this Mac", systemImage: model.simulator ? "waveform" : "internaldrive")
                    .font(.callout).foregroundColor(.secondary)
            }
            Spacer(minLength: 0)
            Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
            if !isFile {
                Button(model.simulator ? "Add simulator" : model.editingSaved ? "Update source" : "Save source") { save(false) }
            }
            Button(isFile ? "Import" : model.simulator ? "Record" : "Save & Record") { save(true) }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.count == 0)
                .help(model.count == 0 ? "Preview a valid sample first" : isFile ? "Import selected file" : "Start recording")
        }
        .padding(.horizontal, 22)
        .frame(height: 58)
    }

    private var simulationInfo: some View {
        Group {
            Heading("Local simulator")
            Text("Bench test 07").font(.title2.weight(.semibold))
            Hint("A 90-second run with four synchronized sources. Preview shows the motion sensor. Recording includes all four.")
            VStack(spacing: 0) {
                benchRow("move.3d", Bench.imu, "100 Hz")
                Divider()
                benchRow("bolt", Bench.power, "10 Hz")
                Divider()
                benchRow("location", Bench.gps, "1 Hz")
                Divider()
                benchRow("cpu", Bench.pi, "1 Hz")
            }
            Divider()
            Label("What to watch", systemImage: "bookmark")
                .font(.headline)
            Hint("At +42 s the GPS stops for three seconds. Compare motion and voltage during the gap to see what kept recording.")
        }
    }

    private func benchRow(_ symbol: String, _ label: String, _ rate: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 18).foregroundColor(setupAccent)
            Text(label)
            Spacer()
            Text(rate).foregroundColor(.secondary).monospacedDigit()
        }.frame(height: 39)
    }

    private var templates: [String] {
        SourceProfile.presets.filter { name in
            if name == "Raspberry Pi" { return transport == .pi }
            if name == "HTTP telemetry" { return transport == .http }
            return transport != .http || !["NMEA GPS", "CSV sensor"].contains(name)
        }
    }

    private var configuration: some View {
        Group {
            Heading(transport == .pi ? "SSH collector" : "Configuration")
            VStack(alignment: .leading, spacing: 9) {
                if transport != .pi {
                    Picker("Preset", selection: Binding(get: { model.preset }, set: model.apply)) {
                        if model.preset.isEmpty { Text("Saved settings").tag("") }
                        ForEach(templates, id: \.self) { Text($0).tag($0) }
                    }
                }
                labeled("Name") {
                    TextField("Source name", text: $model.profile.name).help(model.profile.name)
                }
                endpoint
            }
            Divider()
            if transport != .pi { mapping }
            DisclosureGroup("Advanced settings", isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 12) {
                    if transport == .serial { serialSettings }
                    if transport == .pi {
                        Text("Optional serial feed").fontWeight(.medium)
                        mapping
                    }
                    if transport != .pi && [.csv, .json].contains(model.profile.format) {
                        timingSettings
                    }
                    if model.auth { authSettings }
                    Toggle("Keep raw payloads", isOn: $model.profile.preserveRaw)
                    Hint("Raw data may include locations and identifiers.")
                }
                .padding(.vertical, 10)
            }
        }
    }

    private func labeled<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack {
            Text(label)
            Spacer(minLength: 7)
            content().accessibilityLabel(label)
        }
    }

    @ViewBuilder private var endpoint: some View {
        switch transport {
        case .serial:
            HStack {
                Picker("Device", selection: $model.profile.endpoint) {
                    Text("Select a port").tag("")
                    if !model.profile.endpoint.isEmpty && !model.serial.contains(model.profile.endpoint) {
                        Text("Unavailable · \(model.profile.endpoint)").tag(model.profile.endpoint)
                    }
                    ForEach(model.serial, id: \.self) { Text($0).tag($0) }
                }
                .help(model.profile.endpoint)
                Button { model.serial = SourceProfile.serialPaths() } label: {
                    Image(systemName: "arrow.clockwise")
                }.help("Refresh serial ports").accessibilityLabel("Refresh serial ports")
            }
            if model.serial.isEmpty { Hint("Plug in a serial device, then refresh the list.") }
            Hint("Opening a port for preview or recording may reset some boards through the control lines.")
        case .file:
            HStack {
                Button("Choose file…") { model.selectFile() }
                if !model.profile.endpoint.isEmpty {
                    Text(URL(fileURLWithPath: model.profile.endpoint).lastPathComponent)
                        .lineLimit(1).truncationMode(.middle).help(model.profile.endpoint)
                }
            }
            number("Fallback interval", $model.profile.interval)
            Hint("Preview reads up to 5,000 records. Rows without source time use the fallback interval.")
        case .http, .webSocket, .mqtt:
            labeled("URL") { TextField(transport.placeholder, text: $model.profile.endpoint).help(model.profile.endpoint) }
            if transport == .mqtt { labeled("Topic") { TextField("bench/telemetry", text: $model.profile.topic) } }
            if transport == .http {
                number("Poll interval", $model.profile.interval)
                number("Timeout", $model.profile.timeout)
            }
            Hint("Use Advanced settings for credentials. Endpoint URLs are saved in plain text.")
        case .udp:
            labeled("Bind to") { TextField(transport.placeholder, text: $model.profile.endpoint).help(model.profile.endpoint) }
            Toggle("Allow listening outside loopback", isOn: $model.profile.network)
            Hint("Use 127.0.0.1 for local data. A network interface can receive data from other machines.")
        case .pi:
            labeled("SSH alias") { TextField(transport.placeholder, text: $model.profile.endpoint).help(model.profile.endpoint) }
            Hint("Set up the collector and verify the host in SSH first. Blackbox uses your SSH identity and checks the saved host key.")
            Hint("CPU, memory, temperature, disk, network and uptime are sampled by the collector. Configure its optional serial stream under Advanced settings.")
        }
    }

    private func number(_ label: String, _ value: Binding<Double>) -> some View {
        labeled(label) {
            TextField(label, value: value, format: .number)
                .multilineTextAlignment(.trailing).frame(width: 85)
            Text("s")
        }
    }

    private var mapping: some View {
        VStack(alignment: .leading, spacing: 8) {
            if transport != .http {
                Picker("Format", selection: $model.profile.format) {
                    ForEach(DataFormat.allCases.filter { transport != .pi || $0 != .binary }, id: \.self) {
                        Text($0.rawValue).tag($0)
                    }
                }
            }
            if model.profile.format == .nmea {
                Hint("GGA and RMC give fix quality, UTC, position and motion. Invalid fixes produce no position. Coordinates stay hidden in preview.")
            } else {
                Text("Field mapping").fontWeight(.medium)
                Hint("One line per channel. Scale and offset are optional.")
                Text("Key, Name, Unit, Scale, Offset")
                    .font(.system(size: 11, design: .monospaced))
                TextEditor(text: $model.profile.fields)
                    .font(.system(size: 12, design: .monospaced))
                    .padding(4)
                    .frame(height: model.preset == "Six-axis IMU" ? 106 : 84)
                    .background(Color(nsColor: .textBackgroundColor))
                    .border(Color(nsColor: .separatorColor))
                    .accessibilityLabel("Field mappings, one per line")
                Hint(mappingHint)
            }
        }
    }

    private var mappingHint: String {
        switch model.profile.format {
        case .json: return "Use a dot path like env.temp,Temperature,°C or leave blank for automatic mapping."
        case .csv: return "Use a column number starting at 1 or a header name."
        case .binary: return "Use a byte number starting at 1. Frames begin with AA 55 and a two-byte big-endian length."
        case .nmea: return ""
        }
    }

    private var serialSettings: some View {
        Group {
            labeled("Baud") {
                TextField("Baud", value: $model.profile.baud, format: .number.grouping(.never))
                    .frame(width: 96)
            }
            Picker("Parity", selection: $model.profile.parity) {
                ForEach(["None", "Even", "Odd"], id: \.self) { Text($0) }
            }
            Picker("Data bits", selection: $model.profile.bits) {
                ForEach(5...8, id: \.self) { Text(String($0)) }
            }
            Picker("Stop bits", selection: $model.profile.stops) {
                Text("1").tag(1)
                Text("2").tag(2)
            }
            Picker("Flow control", selection: $model.profile.flow) {
                ForEach(["None", "RTS/CTS", "XON/XOFF"], id: \.self) { Text($0) }
            }
            if model.profile.format != .binary {
                Picker("Line ending", selection: $model.profile.delimiter) {
                    ForEach(["LF", "CRLF", "CR"], id: \.self) { Text($0) }
                }
            }
        }
    }

    private var timingSettings: some View {
        Group {
            labeled("Timestamp") { TextField("Optional key", text: $model.profile.timestampKey) }
            Picker("Time unit", selection: $model.profile.timeUnit) {
                ForEach(["s","ms","us","ns","ISO8601"], id: \.self) { Text($0) }
            }
            labeled("Sequence") { TextField("Optional key", text: $model.profile.sequenceKey) }
            Hint("Without source time, Blackbox uses arrival time. Transport delay is unknown.")
        }
    }

    private var authSettings: some View {
        Group {
            if transport == .mqtt {
                labeled("Username") { TextField("Optional", text: $model.profile.username) }
            }
            labeled(transport == .mqtt ? "Password" : "Bearer token") {
                SecureField(model.editingSaved && !model.endpointChanged ? "Unchanged" : "Optional", text: $model.password)
                    .disabled(model.forgetSecret)
            }
            if model.endpointChanged {
                Hint("The destination or username changed. Enter a new credential or leave it blank to remove the old one when saving.")
            }
            if model.editingSaved { Toggle("Forget stored credential", isOn: $model.forgetSecret) }
            Hint("Secrets are stored in Keychain. Use TLS or a loopback endpoint.")
        }
    }
}

private struct SignalPreview: View {
    @ObservedObject var model: PreviewModel
    private var frame: Frame? { model.frames.last }
    private var late: Bool { model.working && model.stale }

    private var status: String {
        if !model.working { return model.count > 0 ? "Stopped" : "Ready to preview" }
        if !model.error.isEmpty { return "Check source" }
        if model.count == 0 { return "Waiting for a sample" }
        if late { return "Stale readings" }
        if model.simulator { return "Simulated" }
        if model.profile.transport == .file { return "From file" }
        return "Incoming"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Heading("Sample preview")
                Spacer()
                Button(model.working ? "Stop" : "Preview") {
                    if model.working { model.stop() } else { model.preview() }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }.padding(.bottom, 16)
            HStack {
                Image(systemName: late ? "clock.badge.exclamationmark" : model.working ? "waveform" : "circle.dashed")
                    .accessibilityHidden(true)
                Text(status).fontWeight(.medium)
                Spacer(minLength: 0)
                if model.count > 0 {
                    Text(model.count == 1 ? "1 sample" : "\(model.count) samples").monospacedDigit().foregroundColor(.secondary)
                }
            }.foregroundColor(late || !model.error.isEmpty ? .orange : setupAccent)
            if !model.error.isEmpty {
                Hint(model.error)
                    .padding(9)
                    .background(Color.orange.opacity(0.12))
                    .padding(.top, 12)
                    .accessibilityLabel("Preview message. " + model.error)
            }
            if let frame = frame {
                sample(frame)
            } else {
                Spacer()
                VStack(spacing: 12) {
                    Image(systemName: model.working ? "clock" : "waveform")
                        .font(.system(size: 32, weight: .light)).foregroundColor(.secondary)
                    Text(model.working ? "Listening" : "Check the signal").font(.headline)
                    Hint(emptyHint)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12)
                Spacer()
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyHint: String {
        if model.working {
            if model.profile.transport == .file { return "Check the file type and mapping if no readings appear." }
            return "Check the endpoint and field mapping if no readings arrive."
        }
        if model.simulator { return "Click Preview to see motion data. No equipment or connection needed." }
        return "Preview shows incoming values and units. No samples are saved until you start a recording or import."
    }

    private func sample(_ f: Frame) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            if !model.signal.isEmpty {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.signal).font(.headline).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(reading(f, model.signal)).monospacedDigit().lineLimit(1)
                }.padding(.top, 14)
                PreviewGraph(frames: model.frames, signal: model.signal)
                    .frame(minHeight: 50, idealHeight: 92, maxHeight: 112)
                    .accessibilityLabel("Latest \(model.frames.count) samples of \(model.signal)")
            }
            HStack {
                Heading("Channel")
                Spacer()
                Heading("Latest")
            }.padding(.top, 9)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.available, id: \.self) { key in
                        Divider()
                        let numeric = f.values[key] != nil
                        Button {
                            if numeric { model.signal = key }
                        } label: {
                            HStack {
                                if key == model.signal {
                                    Image(systemName: "waveform").font(.system(size: 11))
                                        .foregroundColor(setupAccent).accessibilityHidden(true)
                                }
                                Text(key).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(reading(f, key)).monospacedDigit().lineLimit(1)
                            }
                            .frame(height: 27)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(numeric ? "Plot " + key : key)
                        .accessibilityAddTraits(key == model.signal ? .isSelected : [])
                    }
                }
            }.frame(minHeight: 62)
            if !f.flags.isEmpty && !model.simulator {
                Text(f.flags).font(.caption).lineLimit(2).help(f.flags)
            }
            Divider()
            Text(timing(f)).font(.callout.monospacedDigit()).foregroundColor(.secondary)
                .lineLimit(2)
        }
    }

    private func timing(_ f: Frame) -> String {
        if model.simulator { return "Run time  +" + elapsed(f.time ?? 0) + "    ·    100 Hz" }
        if let stamp = f.stamp { return "Source time  " + stamp + " " + f.stampUnit }
        return "Arrival time only · delay unknown"
    }

    private func reading(_ f: Frame, _ key: String) -> String {
        if let y = f.values[key] {
            let number = (abs(y) >= 1e6 || (y != 0 && abs(y) < 0.001))
                ? String(format: "%.3g", y) : decimal(y, 3)
            if let unit = f.units[key], !unit.isEmpty { return number + " " + unit }
            return number
        }
        return f.labels[key] ?? "—"
    }
}

private struct PreviewGraph: View {
    let frames: [Frame]
    let signal: String

    var body: some View {
        Canvas { context, size in
            let series = frames.map { $0.values[signal] }
            let valid = series.compactMap { $0 }
            guard let lo = valid.min(), let hi = valid.max() else { return }
            var grid = Path()
            for i in 0...4 {
                let y = size.height * CGFloat(i) / 4
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
            }
            for i in 0...8 {
                let x = size.width * CGFloat(i) / 8
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            context.stroke(grid, with: .color(Color.primary.opacity(0.12)), lineWidth: 0.65)
            let range = hi - lo
            var curve = Path()
            var drawing = false
            for (i, value) in series.enumerated() {
                guard let y = value else { drawing = false; continue }
                let ratio = range > 0 && range.isFinite ? (hi - y) / range : 0.5
                let x = size.width * CGFloat(i) / CGFloat(max(1, series.count - 1))
                let point = CGPoint(x: x, y: 5 + (size.height - 10) * CGFloat(ratio))
                if drawing { curve.addLine(to: point) }
                else { curve.move(to: point) }
                drawing = true
            }
            context.stroke(curve, with: .color(setupAccent), lineWidth: 1.5)
        }
    }
}
