import AppKit
import CryptoKit

enum Release {
    static let repo = "isleepforyou/Relay"
    static let name = "Relay-macOS.zip"
    static let fm = FileManager.default
    static var installed: String {
        Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    }
    static func version(_ text:String) -> [Int]? {
        let parts = text.components(separatedBy:".")
        guard parts.count == 3 else { return nil }
        let numbers = parts.compactMap { Int($0) }
        guard numbers.count == 3, numbers.allSatisfy({ $0 >= 0 }),
              numbers.map({String($0)}).joined(separator:".") == text else { return nil }
        return numbers
    }
    static func newer(_ candidate:String, than current:String) -> Bool {
        guard let a = version(current), let b = version(candidate) else { return false }
        return a.lexicographicallyPrecedes(b)
    }
    struct Info: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
    }
    struct Package {
        let version: String
        let archive: Data
        let signature: Data
    }
    static func fetch(_ url:String, max:Int) async throws -> Data {
        var req = URLRequest(url:URL(string:url)!,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:40)
        req.setValue("Relay-macOS",forHTTPHeaderField:"User-Agent")
        let (data,response) = try await URLSession.shared.data(for:req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", data.count <= max else {
            throw Failure("Cannot download the update. Try again later.")
        }
        return data
    }
    static func latest(current:String) async throws -> Package? {
        let metadata = try await fetch("https://api.github.com/repos/\(repo)/releases/latest",max:1_000_000)
        let info = try JSONDecoder().decode(Info.self,from:metadata)
        let v = String(info.tag_name.dropFirst())
        guard !info.draft, !info.prerelease, info.tag_name == "v"+v, newer(v,than:current) else { return nil }
        let url = "https://github.com/\(repo)/releases/download/v\(v)/\(name)"
        let signature = try await fetch(url+".sig",max:256)
        let archive = try await fetch(url,max:32*1024*1024)
        return Package(version:v,archive:archive,signature:signature)
    }
    static func check(_ data:Data,_ signature:Data,publicKey:Data) throws {
        let key = try P256.Signing.PublicKey(derRepresentation:publicKey)
        let sig = try P256.Signing.ECDSASignature(derRepresentation:signature)
        guard key.isValidSignature(sig,for:data) else { throw Failure("Invalid update signature.") }
    }
    static func run(_ path:String,_ args:[String]) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath:path)
        proc.arguments = args
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else { throw Failure("Update validation failed.") }
    }
    static func unpack(_ package:Package,in dir:URL) throws -> URL {
        guard let base64 = Bundle.main.object(forInfoDictionaryKey:"RelayUpdateKey") as? String,
              let key = Data(base64Encoded:base64) else { throw Failure("Missing Relay public key.") }
        try check(package.archive,package.signature,publicKey:key)
        let zip = dir.appendingPathComponent(name)
        try package.archive.write(to:zip,options:.atomic)
        try run("/usr/bin/ditto",["-x","-k",zip.path,dir.path])
        let app = dir.appendingPathComponent("Relay.app")
        let info = try Data(contentsOf:app.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from:info,format:nil) as? [String:Any]
        guard plist?["CFBundleIdentifier"] as? String == "com.isleepforyou.Relay",
              plist?["CFBundleShortVersionString"] as? String == package.version,
              plist?["CFBundleExecutable"] as? String == "Relay",
              app.resolvingSymlinksInPath().path == app.standardizedFileURL.path else {
            throw Failure("Unexpected Relay version or application.")
        }
        try run("/usr/bin/codesign",["--verify","--strict","--deep",app.path])
        return app
    }
    static func swap(_ a:URL,_ b:URL) throws {
        guard renamex_np(a.path,b.path,UInt32(RENAME_SWAP)) == 0 else {
            throw Failure("Cannot replace Relay. Install it in a writable Applications folder.")
        }
    }
    static func test() throws {
        precondition(newer("0.10.0",than:"0.9.9"))
        precondition(!newer("0.8.0",than:"0.8.0") && !newer("0.7.9",than:"0.8.0"))
        precondition(!newer("9.0.0-beta",than:"0.8.0"))
        let signer = P256.Signing.PrivateKey()
        let data = Data("Relay test".utf8)
        let sig = try signer.signature(for:data).derRepresentation
        try check(data,sig,publicKey:signer.publicKey.derRepresentation)
        precondition((try? check(data + Data([0]),sig,publicKey:signer.publicKey.derRepresentation)) == nil)
        print("Update version and signature checks passed")
    }
    // CI uses the actual signed release and a disposable copy, never the installed app.
    static func verifyPublished(_ archive:URL) throws {
        try verifyPackage(Package(version:installed,archive:Data(contentsOf:archive),signature:Data(contentsOf:archive.appendingPathExtension("sig"))))
    }
    static func verifyPackage(_ pack:Package) throws {
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        let newApp = try unpack(pack,in:dir.resolvingSymlinksInPath())
        let old = dir.appendingPathComponent("Old.app")
        try fm.createDirectory(at:old,withIntermediateDirectories:false)
        try swap(old,newApp)
        try run(old.appendingPathComponent("Contents/MacOS/Relay").path,["--check"])
        try swap(old,newApp)
        precondition(fm.fileExists(atPath:newApp.appendingPathComponent("Contents/Info.plist").path))
        print("Signed release extraction, swap, executable and rollback verified")
    }
}

@MainActor
extension App {
    var automatic: Bool { !UserDefaults.standard.bool(forKey:"disableUpdates") }
    func configureUpdates(_ menu:NSMenu) {
        autoItem.target = self
        autoItem.state = automatic ? .on : .off
        checkItem.target = self
        menu.insertItem(checkItem,at:1)
        menu.insertItem(autoItem,at:2)
        scheduleUpdates()
    }
    @objc func toggleUpdates() {
        guard !installing else { return }
        let enable = !automatic
        UserDefaults.standard.set(!enable,forKey:"disableUpdates")
        autoItem.state = enable ? .on : .off
        if !enable { pendingUpdate = nil; checkItem.title = "Check for Updates…" }
        scheduleUpdates()
    }
    func scheduleUpdates() {
        updateTimer?.invalidate()
        updateTimer = nil
        guard automatic else { return }
        let timer = Timer(timeInterval:86400,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.check(manual:false) }
        }
        timer.fireDate = Date(timeIntervalSinceNow:12)
        timer.tolerance = 3600
        updateTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    @objc func checkNow() { check(manual:true) }
    func check(manual:Bool) {
        guard !checking && !installing else { return }
        if pendingUpdate != nil { installIfIdle(); return }
        checking = true
        checkItem.title = "Checking for Updates…"
        Task {
            defer { checking = false }
            do {
                let next = try await Release.latest(current:Release.installed)
                guard manual || automatic else { checkItem.title = "Check for Updates…"; return }
                if let next = next {
                    pendingUpdate = next
                    installIfIdle()
                } else {
                    checkItem.title = manual ? "Up to Date (\(Release.installed)) · Check Again" : "Check for Updates…"
                }
            } catch { checkItem.title = "Update Check Failed · Retry" }
        }
    }
    func installIfIdle() {
        guard let pack = pendingUpdate, !installing else { return }
        guard !active && !busy && !window.isVisible else {
            checkItem.title = "Update Ready · Waiting for Relay to Be Idle"
            return
        }
        let current = Bundle.main.bundleURL
        let parent = current.deletingLastPathComponent().standardizedFileURL.path
        guard parent == "/Applications" || parent == FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path else {
            checkItem.title = "Move Relay to Applications to Update"
            return
        }
        pendingUpdate = nil
        installing = true
        checkItem.title = "Installing Relay \(pack.version)…"
        Task {
            var staging:URL?
            do {
                let dir = try Release.fm.url(for:.itemReplacementDirectory,in:.userDomainMask,appropriateFor:current,create:true).resolvingSymlinksInPath()
                staging = dir
                defer { if let safe = staging { try? Release.fm.removeItem(at:safe) } }
                let candidate = try await Task.detached(priority:.utility) { try Release.unpack(pack,in:dir) }.value
                if active || busy || window.isVisible {
                    installing = false
                    pendingUpdate = pack
                    checkItem.title = "Update Ready · Waiting for Relay to Be Idle"
                    return
                }
                try Release.swap(current,candidate)
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                configuration.activates = false
                do {
                    let app = try await NSWorkspace.shared.openApplication(at:current,configuration:configuration)
                    guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { throw Failure("Restart required.") }
                } catch {
                    do { try Release.swap(current,candidate) } catch { staging = nil }
                    throw error
                }
                try? Release.fm.removeItem(at:dir)
                staging = nil
                NSApp.terminate(nil)
            } catch {
                installing = false
                checkItem.title = "Update Failed · Retry"
                status.stringValue = "Update failed. \(error.localizedDescription)"
            }
        }
    }
}
