import Foundation
import AppKit
import ServiceManagement
import Combine

enum LidState { case awake, ready, paused, warning, pending }

struct Reading: Codable, Equatable {
    let active: Bool
    let reason: String
    let tasks, codex, claude, percent: Int
    let ac: Bool
    let thermal: Int
    let closed: Bool

    static func waiting(_ text: String = "starting") -> Self {
        .init(active: false, reason: text, tasks: -1, codex: -1, claude: -1, percent: -1, ac: false, thermal: -1, closed: false)
    }

    var state: LidState {
        if active { return .awake }
        switch reason {
        case "paused", "no apps selected": return .paused
        case "no active tasks", "external display on power": return .ready
        case "starting": return .pending
        default: return .warning
        }
    }
    var title: String {
        if active { return "Keeping Mac awake" }
        switch reason {
        case "paused": return "Paused"
        case "starting": return "Checking tasks…"
        case "external display on power": return "Using external display"
        case "battery reserve": return "Battery reserve reached"
        case "thermal limit": return "Cooling down"
        case "no active tasks": return "Ready for tasks"
        case "no apps selected": return "No apps selected"
        case "task status unavailable": return "Can’t check tasks"
        case "battery unavailable": return "Battery unavailable"
        case "invalid settings": return "Check settings"
        case "conflict": return "Helper already running"
        default: return "Helper unavailable"
        }
    }
    var detail: String {
        if active {
            let source = codex > 0 && claude > 0 ? "" : (claude > 0 ? "Claude " : "Codex ")
            let message = "\(tasks) \(source)" + (tasks == 1 ? "task is running." : "tasks are running.")
            return message + (closed ? " The lid is closed." : " You can close the lid.")
        }
        switch reason {
        case "paused": return "Normal lid sleep is on, even during tasks."
        case "starting": return "Wait for the sparkle before closing the lid."
        case "external display on power": return "macOS controls sleep while you’re docked."
        case "battery reserve": return "Normal sleep is on to save battery."
        case "thermal limit": return "Normal sleep is on until your Mac cools down."
        case "no active tasks": return "Your Mac can sleep until a local task starts."
        case "no apps selected": return "Turn on Codex or Claude below to keep your Mac awake during tasks."
        case "task status unavailable": return "Keep the lid open until the sparkle appears."
        case "battery unavailable": return "Keep the lid open. Battery status is missing."
        case "invalid settings": return "Check the values in settings.plist."
        case "conflict": return "Quit the other copy before restarting this app."
        default: return "Keep the lid open and check the activity log."
        }
    }
    var thermalText: String {
        switch thermal {
        case 0: return "Normal"
        case 1: return "Warm"
        case 2: return "Serious"
        case 3: return "Critical"
        default: return "Unknown"
        }
    }
}

@MainActor
final class Engine: ObservableObject {
    static let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Stay On"
    static let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Stay On", isDirectory: true)
    static let file = support.appendingPathComponent("settings.plist")
    static let log = support.appendingPathComponent("activity.log")
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    @Published private(set) var settings: [String: Int] = [:]
    @Published private(set) var reading = Reading.waiting()
    @Published private(set) var login = false
    @Published var error: String? { didSet { resize?() } }
    @Published var page = false
    @Published var focus: String?
    @Published var advanced = false
    @Published var exporting = false
    @Published var updates = UpdateState.idle { didSet { changed?() } }
    @Published var confirmUpdate = false { didSet { resize?() } }
    var lastUpdateAttempt = Date.distantPast
    var updateGate: Pipe?
    var changed: (() -> Void)?
    var dismiss: (() -> Void)?
    var resize: (() -> Void)?
    var toggleEnabled: Bool { settings["Enabled"] == 1 }
    var version: String { Engine.version }
    private var worker: Process?
    private var input: Pipe?
    private var closing = false
    private var retry: DispatchWorkItem?
    private var lastReply = ProcessInfo.processInfo.systemUptime
    private var checkTimer: Timer?
    private var config: [String: Any] = [:]

    func start() {
        do {
            try StayOnStorage.prepare(Self.support)
            if !FileManager.default.fileExists(atPath: Self.file.path) {
                guard let defaults = Bundle.main.url(forResource: "Defaults", withExtension: "plist") else { throw CocoaError(.fileNoSuchFile) }
                try FileManager.default.copyItem(at: defaults, to: Self.file)
            }
            try refresh()
        } catch {
            self.error = "Couldn’t read settings. Check the file in Application Support."
        }
        if CommandLine.arguments.contains("--restore-login") && SMAppService.mainApp.status != .enabled && SMAppService.mainApp.status != .requiresApproval { setLogin(true) }
        refreshLogin()
        launch()
        checkIfDue()
        checkTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.check() }
        }
    }

    private func check() {
        checkIfDue()
        if worker?.isRunning == true, ProcessInfo.processInfo.systemUptime - lastReply > Double(settings["WatchdogSeconds"] ?? 15) {
            receive(.waiting("worker timeout"))
            worker?.terminate()
        }
    }
    private func receive(_ value: Reading) {
        lastReply = ProcessInfo.processInfo.systemUptime
        if value != reading { reading = value; changed?() }
        try? refresh()
    }
    func refresh() throws {
        let fileData = try Data(contentsOf: Self.file)
        guard let dictionary = try PropertyListSerialization.propertyList(from: fileData, format: nil) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        config = dictionary
        let values = dictionary.compactMapValues { ($0 as? NSNumber)?.intValue }
        if settings != values { settings = values; resize?() }
    }
    func set(_ key: String, _ number: Int) {
        do {
            try refresh()
            var updated = config
            if ["Enabled","MonitorCodex","MonitorClaude"].contains(key) { updated[key] = (number != 0) } else { updated[key] = number }
            let data = try PropertyListSerialization.data(fromPropertyList: updated, format: .xml, options: 0)
            try data.write(to: Self.file, options: .atomic)
            try refresh()
            error = nil
        } catch { self.error = "Couldn’t save this change." }
    }
    func monitors(_ key: String) -> Bool { settings[key] != 0 }
    func switchSource(_ key:String) { set(key, monitors(key) ? 0 : 1) }
    func toggle() { set("Enabled", toggleEnabled ? 0 : 1) }
    func refreshLogin() { login = SMAppService.mainApp.status == .enabled }
    func setLogin(_ on: Bool) {
        do {
            let service = SMAppService.mainApp
            if on && service.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            } else if on { try service.register() } else { try service.unregister() }
            refreshLogin()
            error = on && !login ? "Allow \(Self.appName) in System Settings › Login Items." : nil
        } catch { self.error = "Login item unavailable. Run the app from Applications." }
    }
    func showSettings(_ show: Bool) {
        refreshLogin()
        confirmUpdate = false
        page = show
        advanced = false
        focus = nil
        resize?()
    }
    func openLog() {
        dismiss?()
        if !NSWorkspace.shared.open(Self.log) { NSWorkspace.shared.open(Self.support) }
    }
    func exportApp() {
        guard !exporting, updates != .installing else { return }
        exporting = true
        error = nil
        let bundle = Bundle.main.bundleURL
        let name = Self.appName + " " + version + ".zip"
        let directory = Self.support.appendingPathComponent("Exports", isDirectory: true)
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let fm = FileManager.default
                try fm.createDirectory(at:directory,withIntermediateDirectories:true)
                let build = directory.appendingPathComponent(UUID().uuidString, isDirectory:true)
                try fm.createDirectory(at:build,withIntermediateDirectories:false)
                defer { try? fm.removeItem(at:build) }
                let temp = build.appendingPathComponent(name)
                let zip = Process()
                zip.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
                zip.arguments = ["-c","-k","--keepParent","--norsrc",bundle.path,temp.path]
                try zip.run()
                zip.waitUntilExit()
                guard zip.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
                var file = directory.appendingPathComponent(name)
                var i = 1
                while fm.fileExists(atPath:file.path) {
                    i += 1
                    file = directory.appendingPathComponent(String(name.dropLast(4)) + " (\(i)).zip")
                }
                try fm.moveItem(at:temp,to:file)
                let saved = file
                DispatchQueue.main.async {
                    self.exporting = false
                    self.dismiss?()
                    NSWorkspace.shared.activateFileViewerSelecting([saved])
                }
            } catch {
                DispatchQueue.main.async {
                    self.exporting = false
                    self.error = "Couldn’t create the ZIP. Check available disk space."
                    self.resize?()
                }
            }
        }
    }
    private func launch() {
        guard !closing, worker == nil else { return }
        let process = Process(), output = Pipe(), control = Pipe()
        process.executableURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/StayOnHelper")
        process.arguments = ["--app"]
        process.standardInput = control
        process.standardOutput = output
        worker = process
        input = control
        lastReply = ProcessInfo.processInfo.systemUptime
        process.terminationHandler = { [weak self] child in
            DispatchQueue.main.async { self?.stopped(child) }
        }
        do { try process.run() } catch {
            worker = nil
            receive(.waiting("worker error"))
            self.error = "Couldn’t launch the bundled helper. Reopen the app."
            return
        }
        let stream = output.fileHandleForReading
        DispatchQueue.global(qos: .utility).async { [weak self, weak process] in
            var pending = Data()
            while true {
                let chunk = stream.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                while let boundary = pending.firstIndex(of: 10) {
                    let line = pending[..<boundary]
                    if let value = try? JSONDecoder().decode(Reading.self, from: line) {
                        DispatchQueue.main.async { [weak self, weak process] in
                            guard let self, let process, self.worker === process else { return }
                            self.receive(value)
                        }
                    }
                    pending.removeSubrange(...boundary)
                }
            }
        }
    }
    private func stopped(_ child: Process) {
        guard worker === child, !closing else { return }
        worker = nil
        input = nil
        receive(.waiting(child.terminationStatus == 73 ? "conflict" : "worker error"))
        let next = DispatchWorkItem { [weak self] in self?.launch() }
        retry = next
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(max(1,min(settings["CheckSeconds"] ?? 2,10))), execute: next)
    }
    func stop() {
        closing = true
        retry?.cancel()
        checkTimer?.invalidate()
        try? input?.fileHandleForWriting.close()
        if let process = worker, process.isRunning {
            process.terminate()
            process.waitUntilExit()
        }
        try? updateGate?.fileHandleForWriting.close()
    }
}
