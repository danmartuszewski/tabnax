import AppKit
import ApplicationServices
import TabnaxCore
import os
import Combine
import ServiceManagement
import CoreServices
import CryptoKit
import Darwin

/// Keep the inode and descriptor alive across the whole app session. Removing
/// the file on exit would allow a competing process to lock a different inode.
final class InstanceLease {
    private let descriptor: Int32
    private init(_ descriptor: Int32) { self.descriptor = descriptor }
    static func waitForExit(of pid: pid_t, timeout: TimeInterval = 5) -> Bool {
        guard pid > 0, pid != getpid() else { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while kill(pid, 0) == 0 && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
        return kill(pid, 0) == -1 && errno == ESRCH
    }
    static func acquire(at url: URL) throws -> InstanceLease? {
        let descriptor = Darwin.open(url.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno; Darwin.close(descriptor)
            if error == EWOULDBLOCK || error == EAGAIN { return nil }
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(error))
        }
        return InstanceLease(descriptor)
    }
    deinit { flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
}

/// The system owns login-item state; the saved preference records successful requests.
@MainActor struct LoginItemService {
    var status: () -> SMAppService.Status = { SMAppService.mainApp.status }
    var register: () throws -> Void = { try SMAppService.mainApp.register() }
    var unregister: () throws -> Void = { try SMAppService.mainApp.unregister() }
    var repairRegistration: () throws -> Void = {
        let result = LSRegisterURL(Bundle.main.bundleURL as CFURL, true)
        guard result == noErr else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(result)) }
    }

    func setEnabled(_ enabled: Bool) throws {
        let current = status()
        if enabled {
            if current == .enabled || current == .requiresApproval { return }
            // Development bundles can be replaced at the same path. Refresh their
            // Launch Services record before asking Service Management to find them.
            if current == .notFound { try repairRegistration() }
            do { try register() }
            catch {
                // macOS may report denial while retaining an approval-pending item.
                guard status() == .requiresApproval else { throw error }
            }
            guard status() == .enabled || status() == .requiresApproval else {
                throw SettingsError.invalid("macOS could not enable Launch at login. Check Login Items in System Settings, then retry. If this copy was moved or rebuilt, reopen it from its current location when convenient.")
            }
        } else {
            if current == .notRegistered || current == .notFound { return }
            try unregister()
            guard status() == .notRegistered || status() == .notFound else {
                throw SettingsError.invalid("macOS has not disabled Launch at login. Check Login Items in System Settings, then retry.")
            }
        }
    }
}

/// Only immutable values cross the AX/input/UI boundaries. Mutable storage below
/// is always protected by this lock; no caller performs IPC inside withValue.
final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func withValue<T>(_ body: (inout Value) -> T) -> T {
        lock.lock(); defer { lock.unlock() }; return body(&value)
    }
}
/// NSWorkspace icon lookups decode/render an icon on every call; Settings UI can
/// otherwise trigger this repeatedly per keystroke (refreshPreview, view bodies).
/// All call sites are already main-thread Settings/UI code.
@MainActor enum IconCache {
    private static var cache: [String: NSImage] = [:]
    static func icon(forFile path: String) -> NSImage {
        if let cached = cache[path] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: path)
        cache[path] = icon
        return icon
    }
    /// Fixed copies bound memory whatever artwork an app ships: 64 px for rows, 176 px for
    /// Reel's largest icon on a Retina display. AppKit draws from whichever fits.
    static func raster(_ source: NSImage) -> NSImage {
        let image = NSImage(size: NSSize(width: 32, height: 32))
        for pixels in [64, 176] {
            guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
                  let context = NSGraphicsContext(bitmapImageRep: bitmap) else { continue }
            NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = context
            context.imageInterpolation = .high
            source.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels))
            NSGraphicsContext.restoreGraphicsState()
            bitmap.size = image.size; image.addRepresentation(bitmap)
        }
        return image
    }
}
enum Trace {
    static let log = Logger(subsystem: "pl.tabnax.Tabnax", category: "health")
    static let signposter = OSSignposter(subsystem: "pl.tabnax.Tabnax", category: .pointsOfInterest)
}
struct Shortcut: Sendable, Equatable {
    var keyCode: UInt16 = 49 // Space, deliberately requires two modifiers.
    var modifiers: CGEventFlags = [.maskControl, .maskAlternate]
    static let choices: [(String, Shortcut)] = [
        ("⌃⌥ Space", Shortcut()),
        ("⌃⇧ Space", Shortcut(modifiers: [.maskControl, .maskShift])),
        ("⌥⇧ Space", Shortcut(modifiers: [.maskAlternate, .maskShift]))
    ]
    static let relevant: CGEventFlags = [.maskControl, .maskAlternate, .maskCommand, .maskShift]
}
@MainActor final class Preferences: ObservableObject {
    @Published private(set) var document: SettingsDocument
    @Published private(set) var message = "Changes are saved automatically."
    @Published private(set) var canUndo = false
    /// Set before `message`, whose change is what redraws the status line.
    private(set) var messageIsError = false
    /// Consecutive commits with one key are a single gesture and share an Undo checkpoint.
    private var coalesceKey: String?
    func endCoalescing() { coalesceKey = nil }
    private let defaults: UserDefaults
    @Published private(set) var searchMemory: SearchMemory?
    var onSearchMemoryChange: ((SearchMemory?) -> Void)?
    static let searchMemoryKey = "searchChoices.v1"
    func clearSearchChoices() {
        searchMemory = document.rememberSearchChoices ? SearchMemory() : nil
        defaults.removeObject(forKey: Self.searchMemoryKey)
        onSearchMemoryChange?(searchMemory)
        report("Remembered search choices cleared.")
    }
    func saveSearchChoices(_ memory: SearchMemory) {
        // A delayed selection callback cannot repopulate memory after Clear/off/reset.
        guard !readOnly, document.rememberSearchChoices, let current = searchMemory, current.salt == memory.salt,
              memory.revision >= current.revision else { return }
        guard let data = try? JSONEncoder().encode(memory) else { return }
        searchMemory = memory; defaults.set(data, forKey: Self.searchMemoryKey)
    }
    private func applySearchConsent() {
        if document.rememberSearchChoices {
            if searchMemory == nil { searchMemory = SearchMemory() }
        } else {
            searchMemory = nil; defaults.removeObject(forKey: Self.searchMemoryKey)
        }
        onSearchMemoryChange?(searchMemory)
    }
    private var undoStack: [(SettingsDocument, (() -> Void)?)] = []
    private(set) var readOnly = false
    var onChange: ((SettingsDocument, SettingsDocument) -> Void)?
    var prepareCommit: ((SettingsDocument, SettingsDocument) throws -> Void)?
    var captureRuntime: (() -> (() -> Void))?
    var mode: DisplayMode { document.mode }
    var alphabet: String { document.selection.alphabet }
    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var value = SettingsDocument()
        var loadError: String?
        if let data = defaults.data(forKey:"settingsDocument.v1") {
            do { value = try JSONDecoder().decode(SettingsDocument.self,from:data).validated() }
            catch { loadError = error.localizedDescription; readOnly = true }
        } else {
            value.mode = DisplayMode(saved:defaults.string(forKey:"displayMode") ?? "") ?? .shore
            if let saved = defaults.string(forKey:"alphabet"), (try? AddressBook(alphabet:saved)) != nil {
                value.selection.alphabet = saved
                let hand = [HandPreset.right,.left,.both].first { $0.alphabet == saved }
                value.selection.hand = hand ?? .custom; value.selection.baseHand = hand ?? (saved == "asdfwercvq" ? .left : .right)
            }
            // Only a pre-document install chose a Space chord; a fresh one keeps Command–Tab.
            if defaults.object(forKey:"shortcut") != nil {
                let index = min(2,max(0,defaults.integer(forKey:"shortcut")))
                value.activation.keyCode = Shortcut.choices[index].1.keyCode
                value.activation.modifiers = Shortcut.choices[index].1.modifiers.rawValue
            }
        }
        document = value
        if value.rememberSearchChoices && !readOnly {
            let data = defaults.data(forKey: Self.searchMemoryKey)
            // Reject unexpectedly large/corrupt state independently of settings.
            if let data, data.count <= 64_000, let decoded = try? JSONDecoder().decode(SearchMemory.self, from: data) {
                searchMemory = decoded
                if let bounded = try? JSONEncoder().encode(decoded) { defaults.set(bounded, forKey: Self.searchMemoryKey) }
            } else {
                searchMemory = SearchMemory(); defaults.removeObject(forKey: Self.searchMemoryKey)
            }
        } else if !readOnly { defaults.removeObject(forKey: Self.searchMemoryKey) }
        if let loadError { message = loadError + " Saved data is preserved; settings are read-only." }
    }
    @discardableResult func commit(_ candidate: SettingsDocument, message: String = "Saved", forceCheckpoint: Bool = false, coalescing key: String? = nil) -> Bool {
        guard !readOnly else { return false }
        do {
            let checked = try candidate.validated()
            if checked == document && !forceCheckpoint { return true }
            let data = try JSONEncoder().encode(checked)
            let old = document
            try prepareCommit?(checked,old)
            if key == nil || key != coalesceKey {
                undoStack.append((old,captureRuntime?())); if undoStack.count > 20 { undoStack.removeFirst() }
            }
            coalesceKey = key
            defaults.set(data,forKey:"settingsDocument.v1")
            document = checked; canUndo = true; report(message)
            applySearchConsent()
            onChange?(checked,old)
            return true
        } catch { report(error.localizedDescription,isError:true); return false }
    }
    func undo() {
        guard !readOnly, let (old,restore) = undoStack.last, let data = try? JSONEncoder().encode(old) else { return }
        do { try prepareCommit?(old,document) } catch { report(error.localizedDescription,isError:true); return }
        undoStack.removeLast(); coalesceKey = nil
        let current = document; defaults.set(data,forKey:"settingsDocument.v1"); document = old
        applySearchConsent()
        onChange?(old,current); restore?(); canUndo = !undoStack.isEmpty
        report("Undone. Letters are restored for windows that are still open.")
    }
    func report(_ value: String, isError: Bool = false) { messageIsError = isError; message = value }
}

/// AX handles are immutable after their timeout has been configured. Public AX
/// calls may overlap between bounded discovery and focus lanes; timeout settings
/// are never changed on a shared handle. CFEqual is used only within a lifetime.
final class AXHandle: @unchecked Sendable {
    let element: AXUIElement
    convenience init(_ element: AXUIElement) { self.init(element, timeout: 0.08) }
    init(_ element: AXUIElement, timeout: Float) {
        self.element = element
        AXUIElementSetMessagingTimeout(element, timeout)
    }
}
struct ProcessInfo: Sendable {
    let token: UUID
    let pid: pid_t
    let name: String
    let app: AXHandle
    /// A second handle on the same app for the focus lane. Discovery keeps its short timeout so
    /// a busy app cannot stall the catalogue; confirming a switch the user asked for can wait
    /// a little longer for that same busy app to answer.
    let focusApp: AXHandle
    let launchDate: Date?
    init(token: UUID, pid: pid_t, name: String, app: AXHandle, launchDate: Date? = nil) {
        self.token = token; self.pid = pid; self.name = name; self.app = app; self.launchDate = launchDate
        focusApp = AXHandle(AXUIElementCreateApplication(pid), timeout: 0.25)
    }
}
struct WindowRecord: Sendable {
    let id: TargetID
    let handle: AXHandle
    var title: String
    var minimized: Bool
    var available: Bool
    var bounds: CGRect? = nil
    /// Still answering, but absent from its app's window list: on another Space or full screen.
    var elsewhere = false
}
func axValue(_ element: AXUIElement, _ attribute: String) -> (AXError, CFTypeRef?) {
    let interval = Trace.signposter.beginInterval("axCall")
    defer { Trace.signposter.endInterval("axCall", interval) }
    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    return (error, value)
}
func axElement(_ value: CFTypeRef?) -> AXUIElement? {
    guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return unsafeDowncast(value, to: AXUIElement.self)
}


struct CapturedDiagnostics: Codable, Sendable {
    var text: String
    var status: String
    var truncated: Bool
}
struct DiagnosticCrash: Codable, Sendable {
    var filename: String
    var content: String
    var truncated: Bool
}
struct DiagnosticReport: Codable, Sendable {
    var schemaVersion = 1
    var collectedAt: String
    var bundleID: String
    var version: String
    var build: String
    var os: String
    var architecture: String
    var executableSHA256: String
    var log: CapturedDiagnostics
    var crashes: [DiagnosticCrash]
    var crashCollectionStatus: String
    func write(to url: URL) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}

enum Diagnostics {
    /// Run on the utility lane for GUI export. File-backed output prevents a full
    /// pipe from blocking the collector; retain only the newest bounded excerpt.
    static func capture(_ executable: URL, arguments: [String], timeout: TimeInterval = 10,
                        limit: Int = 1_048_576) -> CapturedDiagnostics {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("tabnax-diagnostics-\(UUID()).log")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            guard FileManager.default.createFile(atPath: file.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            let process = Process(); process.executableURL = executable; process.arguments = arguments
            process.standardOutput = output; process.standardError = output
            try process.run()
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
            let timedOut = process.isRunning
            if timedOut {
                process.terminate()
                let grace = Date().addingTimeInterval(0.25)
                while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.02) }
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            process.waitUntilExit()
            let input = try FileHandle(forReadingFrom: file)
            defer { try? input.close() }
            let length = try input.seekToEnd(), maximum = UInt64(max(1, limit))
            try input.seek(toOffset: length > maximum ? length - maximum : 0)
            let data = try input.read(upToCount: Int(maximum)) ?? Data()
            return CapturedDiagnostics(text: String(decoding: data, as: UTF8.self),
                                       status: timedOut ? "timed out" : process.terminationStatus == 0 ? "complete" : "exit \(process.terminationStatus)",
                                       truncated: length > maximum)
        } catch {
            return CapturedDiagnostics(text: error.localizedDescription, status: "unavailable", truncated: false)
        }
    }

    static func report(log: CapturedDiagnostics, crashDirectory: URL, bundle: Bundle = .main) -> DiagnosticReport {
        var crashes: [DiagnosticCrash] = [], crashStatus = "complete"
        do {
            let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            let files = try FileManager.default.contentsOfDirectory(at: crashDirectory, includingPropertiesForKeys: Array(keys))
                .filter { $0.lastPathComponent.hasPrefix("Tabnax-") && $0.pathExtension == "ips" }
                .compactMap { url -> (URL, URLResourceValues)? in
                    guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true,
                          values.isSymbolicLink != true else { return nil }
                    return (url, values)
                }
                .sorted { ($0.1.contentModificationDate ?? .distantPast) > ($1.1.contentModificationDate ?? .distantPast) }
            for (url, values) in files.prefix(5) {
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                let data = try input.read(upToCount: 1_048_576) ?? Data()
                crashes.append(DiagnosticCrash(filename: url.lastPathComponent, content: String(decoding: data, as: UTF8.self),
                                               truncated: (values.fileSize ?? 0) > data.count))
            }
            if files.count > 5 { crashStatus = "newest 5 of \(files.count) reports" }
        } catch { crashStatus = "unavailable: \(error.localizedDescription)" }
        let executable = bundle.executableURL.flatMap { try? Data(contentsOf: $0) }
        let hash = executable.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } ?? "unavailable"
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        return DiagnosticReport(collectedAt: ISO8601DateFormatter().string(from: Date()),
                                bundleID: bundle.bundleIdentifier ?? "unknown",
                                version: bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                                build: bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
                                os: Foundation.ProcessInfo.processInfo.operatingSystemVersionString,
                                architecture: architecture, executableSHA256: hash, log: log, crashes: crashes,
                                crashCollectionStatus: crashStatus)
    }

    static func collect() -> DiagnosticReport {
        let log = capture(URL(fileURLWithPath: "/usr/bin/log"), arguments: ["show", "--last", "1d", "--info", "--style", "compact",
                          "--predicate", "subsystem == 'pl.tabnax.Tabnax'"])
        return report(log: log, crashDirectory: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true))
    }

    static func export(to url: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                do { try collect().write(to: url); continuation.resume() }
                catch { continuation.resume(throwing: error) }
            }
        }
    }
}
