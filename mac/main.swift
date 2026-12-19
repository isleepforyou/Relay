import AppKit
import AVFoundation
import Security
import ApplicationServices

enum Mode: String {
    case original = "Dictate", english = "English", french = "French"
    var sample: String {
        switch self {
        case .original: return "Bonjour, ready to play ?"
        case .english: return "Hello, ready to play?"
        case .french: return "Bonjour, prêt à jouer ?"
        }
    }
}

struct Tap {
    var pending: (TimeInterval, Mode)?
    mutating func update(_ key: UInt16, _ flags: NSEvent.ModifierFlags, _ time: TimeInterval) -> Mode? {
        let previous = pending
        pending = nil
        guard key == 61 else { return nil } // right Option
        let other = flags.intersection([.control, .command, .shift, .function])
        let mode: Mode
        switch other {
        case []: mode = .original
        case .shift: mode = .english
        case .command: mode = .french
        default: return nil
        }
        if flags.contains(.option) { pending = (time,mode); return nil }
        guard let (start,kind) = previous, time - start <= 0.45, kind == mode else { return nil }
        return mode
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
        if status == errSecItemNotFound { return ["",""] }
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

func translate(_ text: String, _ mode: Mode, _ key: String) async throws -> String {
    let host = key.hasSuffix(":fx") ? "api-free.deepl.com" : "api.deepl.com"
    var req = URLRequest(url: URL(string:"https://\(host)/v2/translate")!, timeoutInterval:15)
    req.httpMethod = "POST"
    req.setValue("DeepL-Auth-Key " + key, forHTTPHeaderField:"Authorization")
    req.setValue("application/json", forHTTPHeaderField:"Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject:["text":[text], "target_lang":mode == .english ? "EN-US" : "FR"] as [String:Any])
    let (data,response) = try await URLSession.shared.data(for:req)
    guard (response as? HTTPURLResponse)?.statusCode == 200,
          let dict = try JSONSerialization.jsonObject(with:data) as? [String:Any],
          let items = dict["translations"] as? [[String:Any]],
          let result = items.first?["text"] as? String else { throw Failure("Check DeepL key and quota. Copy Last has the original.") }
    return clean(result)
}

struct Segments {
    static let limit = 600
    var bytes = 0
    var quiet = 0
    var pending = 0
    mutating func add(_ size: Int, silent: Bool = false) -> Bool {
        bytes += size
        quiet = silent ? quiet + size : 0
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
    var segments = Segments()
    let engine = AVAudioEngine()
    let socket: URLSessionWebSocketTask
    var active = 0
    var ended = false
    var installed = false
    var text = [String]()
    var done: ((Result<String,Error>) -> Void)?
    init(_ key: String, cleanup: Bool) {
        let url = URL(string:"wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=scribe_v3_live&audio_format=pcm_16000&multilang_mode=true&commit_strategy=manual" + (cleanup ? "&no_verbatim=true" : ""))!
        var request = URLRequest(url:url)
        request.setValue(key,forHTTPHeaderField:"xi-api-key")
        socket = URLSession.shared.webSocketTask(with:request)
    }
    func start() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus:0)
        guard format.sampleRate > 0, format.channelCount > 0,
              let pcm = AVAudioFormat(commonFormat:.pcmFormatInt16,sampleRate:16000,channels:1,interleaved:false),
              let converter = AVAudioConverter(from:format,to:pcm) else { throw Failure("Check the default microphone.") }
        input.installTap(onBus:0,bufferSize:2048,format:format) { [weak self] buffer,_ in
            let size = AVAudioFrameCount(ceil(Double(buffer.frameLength)*16000/format.sampleRate)) + 32
            guard let out = AVAudioPCMBuffer(pcmFormat:pcm,frameCapacity:size) else { return }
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
            }
        }
        installed = true
        socket.resume()
        receive()
        try engine.start()
    }
    func send(_ data: Data, _ commit: Bool) {
        let packet: [String:Any] = ["message_type":"input_audio_chunk","sample_rate":16000,"commit":commit,"audio_base_64":data.base64EncodedString()]
        guard let json = try? JSONSerialization.data(withJSONObject:packet) else { return }
        socket.send(.string(String(decoding:json,as:UTF8.self))) { [weak self] error in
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
        if installed { engine.stop(); engine.inputNode.removeTap(onBus:0); installed = false }
    }
    func stop() {
        ended = true
        stopMic()
        if active < 1920 { finish(.failure(Failure("No clear speech detected."))); return }
        if segments.end() { send(Data(count:6400),true) }
        if segments.pending == 0 { finish(.success(clean(text.joined(separator:" ")))); return }
        DispatchQueue.main.asyncAfter(deadline:.now()+15) { [weak self] in self?.finish(.failure(Failure("Scribe timed out."))) }
    }
    func finish(_ result: Result<String,Error>) {
        let callback = done
        done = nil
        ended = true
        stopMic()
        socket.cancel(with:.normalClosure,reason:nil)
        callback?(result)
    }
}

@MainActor
final class App: NSObject, NSApplicationDelegate {
    let window = NSWindow(contentRect:NSRect(x:0,y:0,width:480,height:405),styleMask:[.titled,.closable],backing:.buffered,defer:false)
    let api = NSSecureTextField()
    let deep = NSSecureTextField()
    let test = NSButton(checkboxWithTitle:"Try sample text without a mic or API key", target:nil, action:nil)
    let cleanup = NSButton(checkboxWithTitle:"Remove fillers, stumbles and false starts", target:nil, action:nil)
    let status = NSTextField(wrappingLabelWithString:"")
    let item = NSStatusBar.system.statusItem(withLength:NSStatusItem.variableLength)
    var monitor: Any?
    var tap = Tap()
    var keys = ["",""]
    var practice = false
    var last = ""
    var mode: Mode?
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
        add(title,352,30)
        add(NSTextField(labelWithString:"Hold Shift for English or Command for French while tapping."),325)
        add(NSTextField(labelWithString:"ElevenLabs API key"),285)
        add(api,258)
        add(NSTextField(labelWithString:"DeepL API key (optional for translation)"),222)
        add(deep,195)
        add(test,166)
        add(cleanup,139)
        add(status,66,70)
        add(NSButton(title:"Save and hide",target:self,action:#selector(save)),24,34)
        let menu = NSMenu()
        for (title,action) in [("Settings…",#selector(show)),("Copy Last",#selector(copyLast)),("Cancel Recording",#selector(cancel)),("Quit Relay",#selector(quit))] {
            let entry = menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            entry.target = self
        }
        item.menu = menu
        ready()
        do {
            let pair = try Vault.load()
            if pair.count == 2 { keys = pair; api.stringValue = keys[0]; deep.stringValue = keys[1] }
        } catch { status.stringValue = error.localizedDescription }
        practice = UserDefaults.standard.bool(forKey:"practice")
        test.state = practice ? .on : .off
        cleanup.state = UserDefaults.standard.bool(forKey:"verbatim") ? .off : .on
        NSWorkspace.shared.notificationCenter.addObserver(self,selector:#selector(switched),name:NSWorkspace.didActivateApplicationNotification,object:nil)
        show()
    }
    @objc func switched() {
        if mode != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier != target { changed = true }
    }
    @objc func show() {
        NSApp.activate(ignoringOtherApps:true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(api)
    }
    func ready() {
        item.button?.title = "Relay"
        status.stringValue = "Audio goes to ElevenLabs. Translation sends text to DeepL. Allow Accessibility for shortcuts and typing. Stops after 10 minutes."
    }
    @objc func save() {
        guard mode == nil else { status.stringValue = "Finish recording first."; return }
        let pair = [api.stringValue,deep.stringValue].map { $0.trimmingCharacters(in:.whitespacesAndNewlines) }
        let trial = test.state == .on
        if !trial && pair[0].isEmpty { status.stringValue = "Enter an ElevenLabs key or use sample text."; return }
        do { if pair != keys { try Vault.save(pair); keys = pair } }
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
        if monitor == nil {
            monitor = NSEvent.addGlobalMonitorForEvents(matching:[.flagsChanged,.keyDown,.leftMouseDown,.rightMouseDown,.otherMouseDown]) { [weak self] event in
                guard let self = self else { return }
                guard event.type == .flagsChanged else { self.tap.pending = nil; return }
                if let kind = self.tap.update(event.keyCode,event.modifierFlags,event.timestamp) { self.toggle(kind) }
            }
        }
        guard monitor != nil else { status.stringValue = "Cannot monitor shortcuts. Check Accessibility and relaunch."; return }
        ready()
        window.orderOut(nil)
        NSApp.hide(nil)
    }
    @objc func copyLast() {
        if !last.isEmpty { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(last,forType:.string) }
    }
    @objc func cancel() {
        generation += 1
        stream?.done = nil
        stream?.finish(.failure(Failure("Cancelled")))
        stream = nil
        mode = nil
        busy = false
        ready()
    }
    @objc func quit() { cancel(); NSApp.terminate(nil) }
    func warn(_ message:String) { cancel(); status.stringValue = message; show() }
    func focus() -> CFTypeRef? {
        var element: CFTypeRef?
        AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(),kAXFocusedUIElementAttribute as CFString,&element)
        return element
    }
    func toggle(_ kind: Mode) {
        guard !busy else { return }
        if let current = mode {
            if current == kind { stop() }
            return
        }
        if !practice && kind != .original && keys[1].isEmpty { warn("Enter a DeepL API key to translate."); return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier, pid != ProcessInfo.processInfo.processIdentifier else { return }
        target = pid
        focused = focus()
        changed = false
        mode = kind
        generation += 1
        let id = generation
        item.button?.title = "● " + kind.rawValue
        if !practice {
            let session = Stream(keys[0],cleanup: !UserDefaults.standard.bool(forKey:"verbatim"))
            stream = session
            session.done = { [weak self] result in
                guard let self = self, self.generation == id else { return }
                let partial = clean(self.stream?.text.joined(separator:" ") ?? "")
                self.stream = nil
                switch result {
                case .success(let value): self.deliver(value,kind,id)
                case .failure(let err):
                    if !partial.isEmpty {
                        self.last = partial
                        self.warn("Connection interrupted. Copy Last has completed segments.")
                    } else { self.warn(err.localizedDescription) }
                }
            }
            do { try session.start() } catch { warn(error.localizedDescription); return }
        }
        DispatchQueue.main.asyncAfter(deadline:.now()+Double(Segments.limit)) { [weak self] in
            if self?.generation == id && self?.busy == false { self?.stop() }
        }
    }
    func stop() {
        guard let kind = mode else { return }
        busy = true
        item.button?.title = "Relay…"
        if practice { deliver(kind.sample,kind,generation) } else { stream?.stop() }
    }
    func deliver(_ text:String,_ kind:Mode,_ id:Int) {
        guard !text.isEmpty else { warn("No clear speech."); return }
        last = text
        Task { @MainActor in
            do {
                if !practice && kind != .original {
                    let result = try await translate(text,kind,keys[1])
                    guard id == generation else { return }
                    last = result
                }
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
    var parts = Segments()
    for _ in 0..<3000 { _ = parts.add(3200) }
    precondition(Segments.limit > 300 && parts.pending == 10 && !parts.end())
    _ = parts.add(3200)
    precondition(parts.end() && parts.pending == 11)
    precondition(!parts.add(18*32000) && parts.add(6400,silent:true))
    var tap = Tap()
    for (flags,mode): (NSEvent.ModifierFlags,Mode) in [([],.original),(.shift,.english),(.command,.french)] {
        precondition(tap.update(61,flags.union(.option),0) == nil)
        precondition(tap.update(61,flags,0.1) == mode)
    }
    _ = tap.update(61,.option,0)
    precondition(tap.update(61,[],1) == nil)
    precondition(clean("déjà\nready") == "déjà ready")
    print("Mac shortcut and text checks passed")
}

@main
enum RelayMain {
    @MainActor static func main() {
        if CommandLine.arguments.contains("--check") { checkShortcuts(); return }
        let app = NSApplication.shared
        let delegate = App()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
