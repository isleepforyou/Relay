import AppKit
import ServiceManagement
import AVFoundation
import Security
import ApplicationServices

struct Tap {
    var pending: TimeInterval?
    var activity: UInt32 = 0
    mutating func update(_ key: UInt16, _ flags: NSEvent.ModifierFlags, _ time: TimeInterval, activity current: UInt32 = 0) -> Bool {
        let start = pending
        pending = nil
        guard key == 61, flags.intersection([.control, .command, .shift, .function]).isEmpty else { return false }
        if flags.contains(.option) { pending = time; activity = current; return false }
        guard let start = start, activity == current else { return false }
        return time - start <= 0.45
    }
    // Only sample counters at the edges of a Right Option tap. No ordinary
    // keystroke or click needs to wake the app to reject a shortcut chord.
    static func activityCount() -> UInt32 {
        var n: UInt32 = 0
        for type: CGEventType in [.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown] {
            n &+= CGEventSource.counterForEventType(.combinedSessionState,eventType:type)
        }
        return n
    }
}

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Vault {
    static let item: [String:Any] = [
        kSecClass as String:kSecClassGenericPassword,
        kSecAttrService as String:"com.isleepforyou.Relay",
        kSecAttrAccount as String:"API keys"
    ]
    static func load() throws -> [String] {
        var query = item
        query[kSecReturnData as String] = true
        var output: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &output)
        if status == errSecItemNotFound { return [""] }
        guard status == errSecSuccess, let data = output as? Data else { throw Failure("Could not read Relay keys from Keychain.") }
        return try JSONDecoder().decode([String].self, from:data)
    }
    static func save(_ keys: [String]) throws {
        let attrs = [kSecValueData as String:try JSONEncoder().encode(keys)]
        var status = SecItemUpdate(item as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(item.merging(attrs) { _, new in new } as CFDictionary, nil)
        }
        if status != errSecSuccess { throw Failure("Keychain could not save the keys.") }
    }
}

func clean(_ text: String) -> String {
    text.components(separatedBy:.controlCharacters.union(.newlines)).joined(separator:" ")
        .trimmingCharacters(in:.whitespacesAndNewlines)
}

struct Segments {
    static let limit = 600
    static let quietLimit = 120
    var bytes = 0
    var silence = 0
    var abandoned: Bool { silence >= Self.quietLimit*32000 }
    var quiet = 0
    var pending = 0
    mutating func add(_ size: Int, silent: Bool = false) -> Bool {
        bytes += size
        quiet = silent ? quiet + size : 0
        silence = silent ? silence + size : 0
        if bytes < 30*32000 && (bytes < 18*32000 || quiet < 6400) { return false }
        return end()
    }
    mutating func end() -> Bool {
        guard bytes > 0 else { return false }
        bytes = 0
        quiet = 0
        pending += 1
        return true
    }
}
final class Stream {
    var timeout: Timer?
    var segments = Segments()
    var engine: AVAudioEngine?
    var observer: NSObjectProtocol?
    let socket: URLSessionWebSocketTask
    var active = 0
    var ended = false
    var text = [String]()
    var abandoned: (() -> Void)?
    var done: ((Result<String,Error>) -> Void)?
    init(_ key: String, cleanup: Bool) {
        let url = URL(string:"wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live&audio_format=pcm_16000&multilang_mode=true&commit_strategy=manual" + (cleanup ? "&no_verbatim=true" : ""))!
        var request = URLRequest(url:url)
        request.setValue(key,forHTTPHeaderField:"xi-api-key")
        socket = URLSession.shared.webSocketTask(with:request)
    }
    func start() throws {
        try openMic()
        socket.resume()
        receive()
    }
    // A fresh engine picks up the current default microphone and its format.
    func openMic() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let pcm = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false),
              let converter = AVAudioConverter(from:format,to:pcm) else { throw Failure("Check the default microphone.") }
        var scratch: AVAudioPCMBuffer?
        // 100 ms is the shortest supported tap. Fewer packets mean fewer CPU and Wi-Fi wakeups.
        input.installTap(onBus:0,bufferSize:AVAudioFrameCount(format.sampleRate/10),format:format) { [weak self] buffer,_ in
            let size = AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/format.sampleRate)) + 32
            if (scratch?.frameCapacity ?? 0) < size {
                scratch = AVAudioPCMBuffer(pcmFormat:pcm,frameCapacity:size)
            }
            guard let out = scratch else { return }
            out.frameLength = 0
            var supplied = false
            var error: NSError?
            let state = converter.convert(to:out,error:&error) { _,status in
                if supplied { status.pointee = .noDataNow; return nil }
                supplied = true
                status.pointee = .haveData
                return buffer
            }
            guard state != .error, let samples = out.int16ChannelData?[0] else {
                DispatchQueue.main.async { self?.finish(.failure(Failure("Audio conversion failed."))) }; return
            }
            let count = Int(out.frameLength)
            if count == 0 { return }
            let data = Data(bytes:samples,count:count*2)
            var energy = 0.0
            for i in 0..<count { let x = Double(samples[i]); energy += x*x }
            let loud = energy > Double(count)*12100
            DispatchQueue.main.async {
                guard let self = self, !self.ended else { return }
                if loud { self.active += count }
                self.send(data,self.segments.add(data.count,silent: !loud))
                if self.segments.abandoned { self.abandoned?() }
            }
        }
        self.engine = engine
        observer = NotificationCenter.default.addObserver(forName:.AVAudioEngineConfigurationChange,object:engine,queue:nil) { [weak self, weak engine] _ in
            // Never rebuild the engine on its own notification thread.
            DispatchQueue.main.async {
                guard let self = self, let engine = engine, self.engine === engine, !engine.isRunning else { return }
                self.restartMic(8)
            }
        }
        try engine.start()
    }
    // Connecting or removing a headset stops the engine. The new device can need a moment to settle.
    func restartMic(_ attempts: Int) {
        guard !ended else { return }
        stopMic()
        do { try openMic() } catch {
            stopMic()
            guard attempts > 0 else { finish(.failure(error)); return }
            DispatchQueue.main.asyncAfter(deadline:.now()+0.25) { [weak self] in self?.restartMic(attempts-1) }
        }
    }
    private static let header = Data(#"{"message_type":"input_audio_chunk","sample_rate":16000,"audio_base_64":""#.utf8)
    private static let more = Data(#"","commit":false}"#.utf8)
    private static let finalFrame = Data(#"","commit":true}"#.utf8)
    static func packet(_ data: Data, _ commit: Bool) -> String {
        // Standard Base64 has neither quotes nor backslashes, so it is safe inside a JSON string.
        var bytes = Data(capacity:header.count + 4*((data.count+2)/3) + more.count)
        bytes.append(header)
        bytes.append(data.base64EncodedData())
        bytes.append(commit ? finalFrame : more)
        return String(decoding:bytes,as:UTF8.self)
    }
    func send(_ data: Data, _ commit: Bool) {
        socket.send(.string(Self.packet(data,commit))) { [weak self] error in
            if let err = error { DispatchQueue.main.async { self?.finish(.failure(err)) } }
        }
    }
    func receive() {
        socket.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self, self.done != nil else { return }
                do {
                    let data: Data
                    switch try result.get() {
                    case .string(let s): data = Data(s.utf8)
                    case .data(let d): data = d
                    @unknown default: throw Failure("Unexpected Scribe reply.")
                    }
                    let msg = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                    let type = msg?["message_type"] as? String ?? "unknown"
                    switch type {
                    case "committed_transcript":
                        self.text.append(clean(msg?["text"] as? String ?? ""))
                        self.segments.pending = max(0,self.segments.pending-1)
                        if self.ended && self.segments.pending == 0 { self.finish(.success(clean(self.text.joined(separator:" ")))); return }
                    case "session_started","partial_transcript","committed_transcript_with_timestamps": break
                    default: throw Failure("Scribe returned \(type). Check API access and credits.")
                    }
                    self.receive()
                } catch { self.finish(.failure(error)) }
            }
        }
    }
    func stopMic() {
        if let observer = observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine = engine { engine.stop(); engine.inputNode.removeTap(onBus:0) }
        engine = nil
    }
    func stop() {
        // The tap holds up to 100 ms of speech. Let it arrive so the last word is not clipped.
        DispatchQueue.main.asyncAfter(deadline:.now()+0.2) { [weak self] in self?.complete() }
    }
    func complete() {
        guard !ended else { return }
        ended = true
        stopMic()
        if active < 1920 { finish(.success("")); return }
        if segments.end() { send(Data(count:6400),true) }
        if segments.pending == 0 { finish(.success(clean(text.joined(separator:" ")))); return }
        timeout = Timer.scheduledTimer(withTimeInterval:15,repeats:false) { [weak self] _ in
            self?.finish(.failure(Failure("Scribe timed out.")))
        }
        timeout?.tolerance = 0.5
    }
    func finish(_ result: Result<String,Error>) {
        timeout?.invalidate()
        timeout = nil
        let callback = done
        done = nil
        ended = true
        stopMic()
        socket.cancel(with:.normalClosure,reason:nil)
        callback?(result)
    }
}

@MainActor
final class SettingsWindow: NSWindow {
    var pasteKey: (() -> Void)?
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers?.lowercased() == "v",
           let editor = firstResponder as? NSTextView, editor.isFieldEditor,
           let pasteKey = pasteKey {
            pasteKey()
            return true
        }
        return super.performKeyEquivalent(with:event)
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    let autoItem = NSMenuItem(title:"Automatic Updates",action:#selector(App.toggleUpdates),keyEquivalent:"")
    let checkItem = NSMenuItem(title:"Check for Updates…",action:#selector(App.checkNow),keyEquivalent:"")
    var updateTimer: Timer?
    var pendingUpdate: Release.Package?
    var checking = false
    var installing = false
    let window = SettingsWindow(contentRect:NSRect(x:0,y:0,width:480,height:372),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    let login = NSButton(checkboxWithTitle:"Open in background at login",target:nil,action:nil)
    let api = NSSecureTextField()
    let test = NSButton(checkboxWithTitle:"Try sample text without a mic or API key", target:nil, action:nil)
    let cleanup = NSButton(checkboxWithTitle:"Remove fillers, stumbles and false starts", target:nil, action:nil)
    let status = NSTextField(wrappingLabelWithString:"")
    let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    var monitor: Any?
    var deadline: Timer?
    var activity: NSObjectProtocol?
    var tap = Tap()
    var key = ""
    var practice = false
    var last = ""
    var active = false
    var stream: Stream?
    var target: pid_t = 0
    var changed = false
    var busy = false
    var generation = 0
    var focused: CFTypeRef?
    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "Relay • Bilingual dictation"
        window.isReleasedWhenClosed = false
        window.center()
        func add(_ view:NSView, _ y:Int, _ height:Int=26) {
            view.frame = NSRect(x:24,y:y,width:432,height:height)
            window.contentView?.addSubview(view)
        }
        let title = NSTextField(labelWithString:"Tap Right Option to start and stop")
        title.font = .boldSystemFont(ofSize:19)
        add(title,319,30)
        add(NSTextField(labelWithString:"Dictate in French, English or both."),292)
        add(NSTextField(labelWithString:"ElevenLabs API key"),252)
        add(api,225)
        api.frame.size.width = 336
        let paste = NSButton(title:"Paste",target:self,action:#selector(pasteKey))
        paste.frame = NSRect(x:368,y:223,width:88,height:30)
        window.contentView?.addSubview(paste)
        window.pasteKey = { [weak self] in self?.pasteKey() }
        add(test,196)
        add(cleanup,169)
        add(login,139)
        add(status,66,70)
        add(NSButton(title:"Save and hide",target:self,action:#selector(save)),24,34)
        let menu = NSMenu()
        for (title,action) in [("Settings…",#selector(show)),("Copy Last",#selector(copyLast)),("Cancel Recording",#selector(cancel)),("Quit Relay",#selector(quit))] {
            let entry = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            entry.target = self
        }
        item.menu = menu
        ready()
        if CommandLine.arguments.contains("--idle-metrics") {
            // Isolated smoke test. Never read Keychain or ask for permissions on CI.
            let listening = listen()
            DispatchQueue.main.asyncAfter(deadline:.now()+4) {
                let start = clock()
                let wall = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.asyncAfter(deadline:.now()+35) {
                    let used = Double(clock()-start)/Double(CLOCKS_PER_SEC)
                    let duration = ProcessInfo.processInfo.systemUptime-wall
                    precondition(!self.active && self.stream == nil && self.deadline == nil && !self.window.isVisible)
                    print("Relay idle: \(used) CPU seconds in \(duration)s, monitor installed: \(listening), AX trusted: \(AXIsProcessTrusted())")
                    NSApp.terminate(nil)
                }
            }
            return
        }
        configureUpdates(menu)
        NotificationCenter.default.addObserver(self,selector:#selector(settingsClosing),name:NSWindow.willCloseNotification,object:window)
        do {
            key = try Vault.load().first ?? ""
            api.stringValue = key
        } catch { status.stringValue = error.localizedDescription }
        practice = UserDefaults.standard.bool(forKey:"practice")
        test.state = practice ? .on : .off
        cleanup.state = UserDefaults.standard.bool(forKey:"verbatim") ? .off : .on
        let configured = UserDefaults.standard.bool(forKey:"loginConfigured")
        login.state = !configured || SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval ? .on : .off
        if configured && (practice || !key.isEmpty) && AXIsProcessTrusted() &&
            (practice || AVCaptureDevice.authorizationStatus(for:.audio) == .authorized) && listen() {
            return
        }
        show()
    }
    @objc func settingsClosing() {
        DispatchQueue.main.async { [weak self] in self?.installIfIdle() }
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }
    @objc func pasteKey() {
        guard let value = NSPasteboard.general.string(forType:.string)?.trimmingCharacters(in:.whitespacesAndNewlines),
              !value.isEmpty, !value.contains(where: { $0.isWhitespace }) else {
            status.stringValue = "Copy just the ElevenLabs API key and try again."
            return
        }
        window.makeFirstResponder(nil)
        api.stringValue = value
        status.stringValue = "Key pasted. Choose Save and hide to store it in Keychain."
    }
    func configureLogin() -> String? {
        let service = SMAppService.mainApp
        do {
            if login.state == .on {
                if service.status != .enabled && service.status != .requiresApproval { try service.register() }
                if service.status == .requiresApproval {
                    return "Approve Relay in System Settings → General → Login Items, then save again."
                }
                guard service.status == .enabled else { return "Check Login Items in System Settings or uncheck Open in background." }
            } else if service.status == .enabled || service.status == .requiresApproval {
                try service.unregister()
            }
            UserDefaults.standard.set(true,forKey:"loginConfigured")
            return nil
        } catch {
            return "Move Relay to Applications and retry, or uncheck Open in background and add Relay in System Settings → General → Login Items."
        }
    }
    @objc func switched() {
        if active && NSWorkspace.shared.frontmostApplication?.processIdentifier != target { changed = true }
    }
    @objc func sleeping() {
        guard active else { return }
        let partial = clean(stream?.text.joined(separator:" ") ?? "")
        if !partial.isEmpty { last = partial }
        cancel()
        status.stringValue = "Dictation stopped when the Mac went to sleep. Copy Last has any completed segments."
    }
    @objc func show() {
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(api)
    }
    static func badge(_ label:String,_ color:NSColor?) -> NSImage? {
        guard let image = NSImage(systemSymbolName:color == nil ? "waveform" : "waveform.circle.fill",accessibilityDescription:label) else { return nil }
        guard let color = color else { image.isTemplate = true; return image }
        let tinted = image.withSymbolConfiguration(.init(paletteColors:[.white,color]))
        tinted?.isTemplate = false
        return tinted
    }
    // A compact icon stays visible beside a MacBook notch, where a wide title can be hidden.
    func indicate(_ label:String,_ color:NSColor? = nil) {
        let image = Self.badge(label,color)
        item.button?.image = image
        item.button?.title = image == nil ? label : ""
        item.button?.toolTip = label
        item.button?.setAccessibilityLabel(label)
    }
    func ready() {
        indicate("Relay | Ready")
        status.stringValue = "Audio goes to ElevenLabs. Allow Accessibility for shortcuts and typing. Stops after 10 minutes."
    }
    @objc func save() {
        guard !active else { status.stringValue = "Finish recording first."; return }
        let newKey = api.stringValue.trimmingCharacters(in:.whitespacesAndNewlines)
        let trial = test.state == .on
        if !trial && newKey.isEmpty { status.stringValue = "Enter an ElevenLabs key or use sample text."; return }
        do { if newKey != key { try Vault.save([newKey]); key = newKey } }
        catch { status.stringValue = error.localizedDescription; return }
        practice = trial
        UserDefaults.standard.set(trial,forKey:"practice")
        UserDefaults.standard.set(cleanup.state == .off,forKey:"verbatim")
        let options = ["AXTrustedCheckOptionPrompt":true] as CFDictionary
        guard AXIsProcessTrustedWithOptions(options) else {
            status.stringValue = "Enable Relay under Privacy & Security → Accessibility, then return and save again. Relaunch if needed."
            return
        }
        if !trial && AVCaptureDevice.authorizationStatus(for:.audio) != .authorized {
            AVCaptureDevice.requestAccess(for:.audio) { granted in
                DispatchQueue.main.async {
                    if granted { self.save() }
                    else { self.status.stringValue = "Allow Relay under Privacy & Security → Microphone." }
                }
            }
            return
        }
        guard listen() else { status.stringValue = "Cannot monitor shortcuts. Check Accessibility and relaunch."; return }
        if let error = configureLogin() { status.stringValue = error; return }
        ready()
        window.orderOut(nil)
        NSApp.hide(nil)
        installIfIdle()
    }
    func listen() -> Bool {
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching:.flagsChanged) { [weak self] event in
                guard let self = self else { return }
                guard event.keyCode == 61 else { self.tap.pending = nil; return }
                if self.tap.update(event.keyCode,event.modifierFlags,event.timestamp,activity:Tap.activityCount()) { self.toggle() }
            }
        }
        return monitor != nil
    }
    @objc func copyLast() {
        if !last.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(last,forType:.string) }
    }
    @objc func cancel() {
        deadline?.invalidate()
        deadline = nil
        NSWorkspace.shared.notificationCenter.removeObserver(self,name:NSWorkspace.didActivateApplicationNotification,object:nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self,name:NSWorkspace.willSleepNotification,object:nil)
        if let activity = activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        generation += 1
        stream?.done = nil
        stream?.finish(.failure(Failure("Cancelled")))
        stream = nil
        active = false
        busy = false
        ready()
        DispatchQueue.main.async { [weak self] in self?.installIfIdle() }
    }
    @objc func quit() { cancel(); NSApp.terminate(nil) }
    func warn(_ message:String) { cancel(); status.stringValue = message; show() }
    func focus() -> CFTypeRef? {
        var element: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),kAXFocusedUIElementAttribute as CFString,&element)
        return element
    }
    func toggle() {
        guard !busy && !installing else { return }
        if active { stop(); return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier else { return }
        target = pid
        focused = focus()
        changed = false
        active = true
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(switched),name:NSWorkspace.didActivateApplicationNotification,object:nil)
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(sleeping),name:NSWorkspace.willSleepNotification,object:nil)
        // Prevent App Nap only while dictating. When idle, macOS can nap Relay freely.
        activity = ProcessInfo.processInfo.beginActivity(options:.userInitiatedAllowingIdleSystemSleep,reason:"Dictation")
        generation += 1
        let id = generation
        indicate("Relay | Recording",.systemRed)
        if !practice {
            let session = Stream(key,cleanup: !UserDefaults.standard.bool(forKey:"verbatim"))
            stream = session
            session.abandoned = { [weak self] in
                guard let self = self, self.generation == id else { return }
                self.stop()
            }
            session.done = { [weak self] result in
                guard let self = self, self.generation == id else { return }
                switch result {
                case .success(let value):
                    self.stream = nil
                    self.deliver(value,id)
                case .failure(let err):
                    let partial = clean(self.stream?.text.joined(separator:" ") ?? "")
                    self.stream = nil
                    if !partial.isEmpty {
                        self.last = partial
                        self.warn("Connection interrupted. Copy Last has completed segments.")
                    } else { self.warn(err.localizedDescription) }
                }
            }
            do { try session.start() } catch { warn(error.localizedDescription); return }
        }
        let timer = Timer(fire:Date(timeIntervalSinceNow:Double(Segments.limit)),interval:0,repeats:false) { [weak self] _ in
            Task { @MainActor in
                if self?.generation == id && self?.busy == false { self?.stop() }
            }
        }
        deadline = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    func stop() {
        guard active && !busy else { return }
        deadline?.invalidate()
        deadline = nil
        busy = true
        indicate("Relay | Processing",.systemOrange)
        if practice { deliver("Bonjour, ready to play ?",generation) } else { stream?.stop() }
    }
    func deliver(_ text:String,_ id:Int) {
        guard !text.isEmpty else { cancel(); return }
        last = text
        Task { @MainActor in
            do {
                for _ in 0..<20 {
                    if NSEvent.modifierFlags.intersection([.command,.shift,.option,.control]).isEmpty { break }
                    try await Task.sleep(nanoseconds:50_000_000)
                }
                guard id == generation else { return }
                guard !changed, NSWorkspace.shared.frontmostApplication?.processIdentifier == target,
                      NSEvent.modifierFlags.intersection([.command,.shift,.option,.control]).isEmpty,
                      AXIsProcessTrusted() else { warn("Focus changed or modifier held. Use Copy Last."); return }
                if let original = focused {
                    guard let now = focus(), CFEqual(original,now) else { warn("Field changed. Use Copy Last."); return }
                }
                for scalar in last.unicodeScalars {
                    guard NSWorkspace.shared.frontmostApplication?.processIdentifier == target else { break }
                    let units = Array(String(scalar).utf16)
                    for down in [true,false] {
                        guard let event = CGEvent(keyboardEventSource:nil,virtualKey:0,keyDown:down) else { continue }
                        event.flags = []
                        event.keyboardSetUnicodeString(stringLength:units.count,unicodeString:units)
                        event.postToPid(target)
                    }
                }
                cancel()
            } catch { if generation == id { warn(error.localizedDescription) } }
        }
    }
}

func checkShortcuts() {
    var idle = Segments()
    for _ in 0..<1199 { _ = idle.add(3200,silent:true) }
    precondition(!idle.abandoned)
    _ = idle.add(3200)
    precondition(!idle.abandoned)
    for _ in 0..<1200 { _ = idle.add(3200,silent:true) }
    precondition(idle.abandoned)
    var parts = Segments()
    for _ in 0..<3000 { _ = parts.add(3200) }
    precondition(Segments.limit > 300 && parts.pending == 10 && !parts.end())
    _ = parts.add(3200)
    precondition(parts.end() && parts.pending == 11)
    precondition(!parts.add(18*32000) && parts.add(6400,silent:true))
    var tap = Tap()
    precondition(!tap.update(61,.option,0) && tap.update(61,[],0.1))
    precondition(!tap.update(61,.option,0,activity:17) && !tap.update(61,[],0.1,activity:18))
    for flags: NSEvent.ModifierFlags in [.shift,.command,.control] {
        precondition(!tap.update(61,flags.union(.option),0))
        precondition(!tap.update(61,flags,0.1))
    }
    precondition(!tap.update(61,.option,0) && !tap.update(61,[],1))
    precondition(clean("déjà\nready") == "déjà ready")
    print("Mac shortcut and text checks passed")
    let block = Data((0..<3200).map { UInt8(truncatingIfNeeded:$0) })
    for commit in [true,false] {
        let data = Data(Stream.packet(block,commit).utf8)
        let object = try! JSONSerialization.jsonObject(with:data) as! [String:Any]
        precondition(object["commit"] as? Bool == commit && object["sample_rate"] as? Int == 16000)
        precondition(Data(base64Encoded:object["audio_base_64"] as! String) == block)
    }
    func measure(_ label:String,_ encode:(Data,Bool)->String) {
        let start = clock()
        var bytes = 0
        for n in 0..<6000 {
            bytes += autoreleasepool { encode(block,n%250 == 249).utf8.count }
        }
        print("Relay encoding \(label): \(Double(clock()-start)/Double(CLOCKS_PER_SEC)) CPU seconds for 6000 frames, \(bytes) bytes")
    }
    func baseline(_ data:Data,_ commit:Bool) -> String {
        let packet: [String:Any] = ["message_type":"input_audio_chunk","sample_rate":16000,"commit":commit,"audio_base_64":data.base64EncodedString()]
        return String(decoding:try! JSONSerialization.data(withJSONObject:packet),as:UTF8.self)
    }
    for round in 0..<3 {
        if round == 1 { measure("optimized",Stream.packet) }
        measure("baseline",baseline)
        if round != 1 { measure("optimized",Stream.packet) }
    }
}

@main
enum RelayMain {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--verify-feed") {
            Task {
                do {
                    guard let package = try await Release.latest(current:"0.0.0"), package.version == Release.installed else {
                        throw Failure("Unexpected public release")
                    }
                    try Release.verifyPackage(package)
                    print("Verified public release from GitHub")
                    exit(0)
                } catch { print(error.localizedDescription); exit(1) }
            }
            RunLoop.main.run()
            exit(1)
        }
        if CommandLine.arguments.contains("--check") {
            checkShortcuts()
            precondition(App.badge("Ready",nil) != nil && App.badge("Recording",.systemRed) != nil)
            try! Release.test()
            return
        }
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--verify-update" {
            try! Release.verifyPublished(URL(fileURLWithPath:CommandLine.arguments[2]))
            return
        }
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
