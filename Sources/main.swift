import SwiftUI

final class Command: NSMenuItem {
    let performAction: ()->Void
    init(_ title: String,_ key: String = "",_ action: @escaping ()->Void) {
        performAction = action
        super.init(title:title,action:#selector(invoke),keyEquivalent:key)
        target = self
    }
    required init(coder:NSCoder) { fatalError() }
    @objc func invoke() { performAction() }
}

final class BlackboxApp: NSObject, NSApplicationDelegate {
    let d = Desk()
    var window: NSWindow!
    var bar: NSStatusItem?
    var recordingItem: Command?
    var keys: Any?
    let arguments = CommandLine.arguments
    func applicationDidFinishLaunching(_ notification: Notification) {
        #if TESTS
        runTests()
        return
        #else
        let w = NSWindow(contentRect:NSRect(x:0,y:0,width:1280,height:790),
                         styleMask:[.titled,.closable,.miniaturizable,.resizable],backing:.buffered,defer:false)
        window = w; d.window = w; w.isReleasedWhenClosed = false
        w.title = "Blackbox"; w.contentView = NSHostingView(rootView:Console(d:d))
        w.setContentSize(NSSize(width:1280,height:790)); w.contentMinSize = NSSize(width:880,height:570)
        w.center()
        #if MEDIA
        Timer.scheduledTimer(withTimeInterval:0.05,repeats:false) { _ in
            do { try renderMedia(self); exit(0) }
            catch { fputs("Capture failed • \(error)\n",stderr); exit(1) }
        }
        return
        #else
        if let frame = NSScreen.main?.visibleFrame {
            w.setContentSize(NSSize(width:min(1350,frame.width-52),height:min(850,frame.height-76))); w.center()
        }
        menus()
        d.animate(); d.status = { [weak self] in self?.refreshBar() }
        keys = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let owner = self, event.window == owner.window, owner.window.attachedSheet == nil,
                  !(owner.window.firstResponder is NSTextView), owner.d.session != nil,
                  event.modifierFlags.intersection([.command,.control,.option]).isEmpty else { return event }
            let d = owner.d
            switch event.keyCode {
            case 49: d.play()
            case 123: if !d.recording { d.step(false) }
            case 124: if !d.recording { d.step(true) }
            default:
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "m": d.mark()
                case "f": d.fit()
                case "a": d.a = d.cursor
                case "b": d.b = d.cursor
                case "n": d.next()
                default: return event
                }
            }
            return nil
        }
        show()
        if arguments.contains("--demo") || arguments.contains("--smoke") { d.bench() }
        if arguments.contains("--smoke") { smoke() }
        #endif
        #endif
    }
    func smoke() {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.25) {
            if !self.d.loading.isEmpty { self.smoke(); return }
            guard let s = self.d.session, s.info.count == 56589,let gap = s.events.first(where:{$0.kind == "gap"}),
                  files.fileExists(atPath:fixture.path) else { fputs("Smoke check failed\n",stderr); exit(1) }
            self.d.jump(gap); self.d.seek(43.5); self.window.displayIfNeeded()
            print("PASS packaged native window, bundled fixture, 56,589 readings and incident playback")
            exit(0)
        }
    }
    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps:true)
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        show(); return true
    }
    func application(_ application:NSApplication,open urls:[URL]) {
        if let first = urls.first { d.open(first); show() }
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !d.recording { return .terminateNow }
        guard dialog("Stop recording and quit?","Blackbox will finalize the current recording first.",action:"Stop and quit") != nil else { return .terminateCancel }
        d.quitting = true; d.capture?.stop(); return .terminateLater
    }
    func refreshBar() {
        let label = d.recording ? (d.paused ? " Ⅱ " : " ● ")+elapsed(d.duration) : ""
        bar?.button?.title = label; bar?.button?.toolTip = "Blackbox • "+d.state
        recordingItem?.title = d.recording ? "Stop recording" : "Record"
    }
    func menus() {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem(); let menu = NSMenu(title:title)
            item.submenu = menu; main.addItem(item); return menu
        }
        let app = submenu("Blackbox")
        app.addItem(withTitle:"About Blackbox",action:#selector(NSApplication.orderFrontStandardAboutPanel(_:)),keyEquivalent:"")
        app.addItem(Command("Settings…",",") { self.show(); self.d.showSettings = true })
        app.addItem(.separator())
        app.addItem(withTitle:"Hide Blackbox",action:#selector(NSApplication.hide(_:)),keyEquivalent:"h")
        app.addItem(withTitle:"Quit Blackbox",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        let file = submenu("File")
        file.addItem(Command("Open recording…","o") { self.d.open() })
        file.addItem(Command("Library…","l") { if !self.d.recording { self.d.browse() } })
        file.addItem(Command("Add source…","n") { self.d.setup() })
        file.addItem(Command("Try a sample recording") { self.d.bench() })
        file.addItem(Command("Run live simulator") { self.d.setup(true) })
        file.addItem(Command("Import PortPilot events…") { self.d.usb() })
        file.addItem(Command("Export…","e") { if self.d.session != nil && !self.d.recording { self.d.showExport = true } })
        file.addItem(withTitle:"Close",action:#selector(NSWindow.performClose(_:)),keyEquivalent:"w")
        let edit = submenu("Edit")
        for (name,key,selector) in [("Undo","z","undo:"),("Cut","x","cut:"),("Copy","c","copy:"),("Paste","v","paste:"),("Select all","a","selectAll:")] {
            edit.addItem(withTitle:name,action:NSSelectorFromString(selector),keyEquivalent:key)
        }
        let transport = submenu("Transport")
        transport.addItem(Command("Start or stop recording","r") { self.d.record() })
        transport.addItem(Command("Add marker","m") { self.d.mark() })
        transport.addItem(Command("Capture incident","i") { self.d.capture?.trigger() })
        transport.addItem(Command("Focus timeline","f") { self.d.focus.toggle() })
        NSApp.mainMenu = main
        let menu = NSMenu()
        menu.addItem(Command("Show Blackbox") { self.show() })
        let rec = Command("Record") { self.show(); self.d.record() }
        recordingItem = rec; menu.addItem(rec)
        menu.addItem(Command("Add marker") { self.d.mark() })
        menu.addItem(withTitle:"Quit Blackbox",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"")
        bar = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
        bar?.button?.image = NSImage(systemSymbolName:"waveform.path.ecg.rectangle",accessibilityDescription:"Blackbox")
        bar?.button?.imagePosition = .imageLeading; bar?.menu = menu
        refreshBar()
    }
}

let application = NSApplication.shared
let delegate = BlackboxApp()
application.delegate = delegate
#if TESTS || MEDIA
application.setActivationPolicy(.accessory)
#else
application.setActivationPolicy(.regular)
#endif
application.run()
