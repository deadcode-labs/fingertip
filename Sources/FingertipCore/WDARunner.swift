//
//  WDARunner.swift
//  FingertipCore
//
//  WebDriverAgent on one phone: built from the vendored source with the developer's team,
//  started as a long-lived `xcodebuild test-without-building`, reached through `iproxy`.
//  One runner per phone for the whole process, not per driver: `connect` makes a new driver
//  every time, and WDA must survive that. The runner outlives the MCP too: its port and
//  PIDs go to a file, and the next process adopts a server that still answers.
//

import Darwin
import Foundation

actor WDARunner {
    private static let registry = Registry()

    /// The runner of the phone with `udid`, the same one for every driver in this process.
    static func forDevice(_ udid: String) async -> WDARunner {
        await registry.runner(udid)
    }

    private actor Registry {
        private var runners: [String: WDARunner] = [:]

        func runner(_ udid: String) -> WDARunner {
            if let runner = runners[udid] { return runner }
            let runner = WDARunner(udid: udid)
            runners[udid] = runner
            return runner
        }
    }

    let udid: String
    /// The phone's name, for messages; set by the driver's preflight.
    var name: String

    private var baseURL: URL?
    private var sessionID: String?
    private var building: Task<Void, Never>?
    private var buildFailure: DeviceError?
    private var runner: Process?
    private var forward: Process?
    /// The last app launched through the driver: whether it still runs is `vanishedApps`.
    private(set) var lastLaunched: String?
    /// Why readings leave the locked phone locked, until it is seen unlocked: the agent locked
    /// it (`press_button lock`), or unlocking just failed. `connect` and launching an app try anyway.
    enum LeftLocked { case byAgent, unlockFailed }
    private(set) var leftLocked: LeftLocked?

    private init(udid: String) {
        self.udid = udid
        self.name = udid
    }

    func setName(_ name: String) { self.name = name }
    func setLastLaunched(_ bundleID: String?) { lastLaunched = bundleID }
    func setLeftLocked(_ reason: LeftLocked?) { leftLocked = reason }

    private var unlocking = false
    /// False when an unlock attempt already runs in this process.
    func beginUnlock() -> Bool {
        guard !unlocking else { return false }
        unlocking = true
        return true
    }
    func endUnlock() { unlocking = false }

    // MARK: - Paths

    fileprivate static let root = URL.applicationSupportDirectory.appending(path: "fingertip/wda", directoryHint: .isDirectory)
    fileprivate static func folder(_ udid: String) -> URL { root.appending(path: "devices/\(udid)", directoryHint: .isDirectory) }
    private var folder: URL { Self.folder(udid) }
    /// Present from the moment a passcode starts being typed until the phone unlocks.
    static func unlockAttemptFile(_ udid: String) -> URL { folder(udid).appending(path: "unlock-attempt") }
    private var derivedData: URL { folder.appending(path: "DerivedData", directoryHint: .isDirectory) }
    private var stampFile: URL { folder.appending(path: "stamp.txt") }
    private var stateFile: URL { folder.appending(path: "state.json") }
    private var buildLog: URL { folder.appending(path: "build.log") }
    private var runnerLog: URL { folder.appending(path: "runner.log") }

    // MARK: - Server

    /// The server's address, starting it (and building it first) if needed. While the first
    /// build runs this throws `wda_building` at once: one tool call must not block for minutes.
    func ensureRunning() async throws -> URL {
        if let baseURL { return baseURL }
        if let adopted = await adoptLeftover() {
            baseURL = adopted
            return adopted
        }
        let xctestrun = try await ensureBuilt()
        // Checked here and not before the build, which doesn't need the phone unlocked.
        // XCTest can't start on a locked phone, and `xcodebuild` would wait for it forever.
        if try await Devicectl.isLocked(udid: udid) { throw DeviceError.lockedBeforeStart(name) }
        try await launch(xctestrun)
        return baseURL!
    }

    /// The WDA session, created on first use. Session-bound routes need one.
    func session() async throws -> (URL, String) {
        let base = try await ensureRunning()
        if let sessionID { return (base, sessionID) }
        let value = try await WDAClient.call(base, "POST", "/session", body: ["capabilities": [String: Any]()])
        guard let id = (value as? [String: Any])?["sessionId"] as? String else {
            throw DeviceError.wda("no sessionId in the reply to POST /session")
        }
        sessionID = id
        return (base, id)
    }

    func dropSession() { sessionID = nil }

    /// Forgets a server that stopped answering and stops what is left of it, so the next
    /// call starts it again.
    func invalidate() {
        baseURL = nil
        sessionID = nil
        stopProcesses()
    }

    // MARK: - Build

    /// The `.xctestrun` of a build that matches this Xcode, the vendored commit and the team.
    private func ensureBuilt() async throws -> URL {
        if building != nil { throw DeviceError.building(name) }
        if let buildFailure {
            self.buildFailure = nil
            throw buildFailure
        }
        let team = try SigningTeam.chosen()
        let (source, commit) = try Self.vendoredSource()
        let stamp = "\(try await Self.xcodeVersion())\n\(commit)\n\(team.id)\n"
        if (try? String(contentsOf: stampFile, encoding: .utf8)) == stamp, let xctestrun = findXctestrun() {
            return xctestrun
        }

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: stampFile)
        let name = self.name
        building = Task {
            do {
                try await self.compile(source: source, commit: commit, team: team)
                try stamp.write(to: self.stampFile, atomically: true, encoding: .utf8)
            } catch let error as DeviceError {
                self.buildFailure = error
            } catch {
                self.buildFailure = .buildFailed(detail: error.localizedDescription, log: self.buildLog)
            }
            self.building = nil
            FileHandle.standardError.write(Data("wda: build for \(name) ended\(self.buildFailure == nil ? "" : " with an error")\n".utf8))
        }
        throw DeviceError.building(name)
    }

    private func compile(source: URL, commit: String, team: SigningTeam) async throws {
        // Built from a copy: the app bundle must not be written into (it would break its signature).
        let copy = Self.root.appending(path: "source/\(commit)", directoryHint: .isDirectory)
        if !FileManager.default.fileExists(atPath: copy.path) {
            // Copied aside and moved in whole, so a copy cut short is never taken for a complete one.
            let partial = copy.deletingLastPathComponent().appending(path: "partial-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: partial)
            try FileManager.default.moveItem(at: partial, to: copy)
        }
        let started = ContinuousClock.now
        let result = try await Subprocess.run(
            URL(filePath: "/usr/bin/xcodebuild"),
            ["build-for-testing", "-quiet",
             "-project", copy.appending(path: "WebDriverAgent.xcodeproj").path,
             "-scheme", "WebDriverAgentRunner",
             "-destination", "id=\(udid)",
             "-derivedDataPath", derivedData.path,
             "-allowProvisioningUpdates",
             "DEVELOPMENT_TEAM=\(team.id)", "CODE_SIGN_STYLE=Automatic",
             "PRODUCT_BUNDLE_IDENTIFIER=\(Self.bundleID(team: team))"],
            label: "xcodebuild build-for-testing", timeout: .seconds(20 * 60), isRead: true
        )
        let output = result.stdout + result.stderr
        try? output.write(to: buildLog)
        FileHandle.standardError.write(Data("wda: build-for-testing exit \(result.status) in \(ContinuousClock.now - started)\n".utf8))
        guard result.status == 0, findXctestrun() != nil else {
            throw DeviceError.buildFailed(detail: Self.errorLines(in: output), log: buildLog)
        }
    }

    /// `com.facebook.*` belongs to another team; a team id is unique, so it makes a bundle id
    /// no one else owns.
    private static func bundleID(team: SigningTeam) -> String {
        "\(team.id.lowercased()).fingertip.WebDriverAgentRunner"
    }

    /// Its name carries the SDK version (`WebDriverAgentRunner_iphoneos27.0-arm64.xctestrun`).
    private func findXctestrun() -> URL? {
        let products = derivedData.appending(path: "Build/Products", directoryHint: .isDirectory)
        let files = (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? []
        return files.first { $0.lastPathComponent.hasPrefix("WebDriverAgentRunner_") && $0.pathExtension == "xctestrun" }
    }

    /// Next to the executable in the app (`Contents/Resources`), or `Vendor/` above it in a
    /// checkout (`.build/release/fingertip-mcp`).
    private static func vendoredSource() throws -> (URL, String) {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { throw DeviceError.sourceNotFound }
        var directory = executable.deletingLastPathComponent()
        var candidates = [directory, directory.deletingLastPathComponent().appending(path: "Resources")]
        while directory.path != "/" {
            candidates.append(directory.appending(path: "Vendor"))
            directory = directory.deletingLastPathComponent()
        }
        for candidate in candidates {
            let source = candidate.appending(path: "WebDriverAgent", directoryHint: .isDirectory)
            if FileManager.default.fileExists(atPath: source.appending(path: "WebDriverAgent.xcodeproj").path),
               let commit = try? String(contentsOf: candidate.appending(path: "WebDriverAgent.commit"), encoding: .utf8) {
                return (source, commit.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        throw DeviceError.sourceNotFound
    }

    private static func xcodeVersion() async throws -> String {
        let result = try await Subprocess.run(
            URL(filePath: "/usr/bin/xcodebuild"), ["-version"], label: "xcodebuild -version", timeout: .seconds(30), isRead: true
        )
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
    }

    // MARK: - Launch

    private func launch(_ xctestrun: URL) async throws {
        guard let iproxy = Self.iproxyPath() else { throw DeviceError.iproxyNotInstalled }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: runnerLog.path, contents: nil)
        let started = ContinuousClock.now

        // To a file, not a pipe: WDA logs every request, and a pipe nobody drains fills and
        // blocks the runner.
        let log = try FileHandle(forWritingTo: runnerLog)
        let runner = Process()
        runner.executableURL = URL(filePath: "/usr/bin/xcodebuild")
        runner.arguments = ["test-without-building", "-xctestrun", xctestrun.path, "-destination", "id=\(udid)"]
        runner.standardOutput = log
        runner.standardError = log
        runner.standardInput = FileHandle.nullDevice
        try runner.run()
        self.runner = runner

        let port = Self.freePort()
        let forward = Process()
        forward.executableURL = iproxy
        forward.arguments = ["\(port)", "8100", "-u", udid]
        forward.standardOutput = FileHandle.nullDevice
        forward.standardError = FileHandle.nullDevice
        forward.standardInput = FileHandle.nullDevice
        try forward.run()
        self.forward = forward
        saveState(State(port: port, runnerPID: runner.processIdentifier, forwardPID: forward.processIdentifier, name: name))

        let base = URL(string: "http://127.0.0.1:\(port)")!
        let deadline = ContinuousClock.now + .seconds(90)
        while ContinuousClock.now < deadline {
            if await WDAClient.isAlive(base) {
                baseURL = base
                FileHandle.standardError.write(Data("wda: \(name) answered after \(ContinuousClock.now - started)\n".utf8))
                return
            }
            let output = (try? String(contentsOf: runnerLog, encoding: .utf8)) ?? ""
            if let known = knownFailure(in: output) {
                invalidate()
                throw known
            }
            if !runner.isRunning {
                invalidate()
                throw DeviceError.launchFailed(detail: Self.errorLines(in: Data(output.utf8)), log: runnerLog)
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        invalidate()
        throw DeviceError.launchFailed(detail: "no answer from the phone within 90 s", log: runnerLog)
    }

    /// What `xcodebuild` prints for the cases the person fixes on the phone.
    private func knownFailure(in log: String) -> DeviceError? {
        if log.contains("because the device is locked") || log.contains("to Continue\"") && log.contains("Unlock") {
            return .lockedBeforeStart(name)
        }
        if log.contains("profile has not been explicitly trusted") || log.contains("Untrusted Developer") || log.contains("is not trusted") {
            return .untrustedDeveloper(name)
        }
        if log.contains("UI Automation") || log.contains("Enable UI Automation") {
            return .uiAutomationDisabled(name)
        }
        return nil
    }

    // MARK: - Leftovers

    fileprivate struct State: Codable {
        var port: Int
        var runnerPID: Int32
        var forwardPID: Int32
        /// The phone's name, for the app's menu; absent in files from 0.9.x.
        var name: String?
    }

    private func saveState(_ state: State) {
        try? JSONEncoder().encode(state).write(to: stateFile, options: .atomic)
    }

    /// A server an earlier process left running and that still answers; else stops what is
    /// left of it and returns `nil`.
    private func adoptLeftover() async -> URL? {
        guard let data = try? Data(contentsOf: stateFile), let state = try? JSONDecoder().decode(State.self, from: data) else {
            return nil
        }
        let base = URL(string: "http://127.0.0.1:\(state.port)")!
        if await WDAClient.isAlive(base) {
            // A file from 0.9.x has no name, which the app's menu shows.
            if state.name == nil, name != udid {
                var named = state
                named.name = name
                saveState(named)
            }
            FileHandle.standardError.write(Data("wda: reusing the server on port \(state.port) for \(name)\n".utf8))
            return base
        }
        Self.kill(state.runnerPID, named: "xcodebuild")
        Self.kill(state.forwardPID, named: "iproxy")
        try? FileManager.default.removeItem(at: stateFile)
        return nil
    }

    private func stopProcesses() {
        if let runner, runner.isRunning { runner.terminate() }
        if let forward, forward.isRunning { forward.terminate() }
        runner = nil
        forward = nil
        if let data = try? Data(contentsOf: stateFile), let state = try? JSONDecoder().decode(State.self, from: data) {
            Self.kill(state.runnerPID, named: "xcodebuild")
            Self.kill(state.forwardPID, named: "iproxy")
        }
        try? FileManager.default.removeItem(at: stateFile)
    }

    /// Only if the PID still belongs to that program: a PID is reused after its process exits.
    fileprivate static func kill(_ pid: Int32, named expected: String) {
        guard isRunning(pid, named: expected) else { return }
        Darwin.kill(pid, SIGTERM)
    }

    static func isRunning(_ pid: Int32, named expected: String) -> Bool {
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 && String(cString: buffer) == expected
    }

    // MARK: - Utilities

    fileprivate static func iproxyPath() -> URL? {
        let fromPath = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return (fromPath + ["/opt/homebrew/bin", "/usr/local/bin"])
            .map { URL(filePath: $0).appending(path: "iproxy") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// A port the kernel picks as free, released at once for iproxy to take.
    private static func freePort() -> Int {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        defer { close(socket) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        address.sin_port = 0
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socket, $0, length) == 0 ? getsockname(socket, $0, &length) : -1
            }
        }
        let port = Int(UInt16(bigEndian: address.sin_port))
        return port == 0 ? 8100 : port
    }

    /// The `error:` lines of an xcodebuild log, else its last lines.
    private static func errorLines(in output: Data) -> String {
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        let errors = lines.filter { $0.contains("error:") || $0.contains("Error Domain=") }
        let picked = errors.isEmpty ? Array(lines.suffix(8)) : Array(errors.prefix(8))
        return picked.joined(separator: "\n")
    }
}

// MARK: - For the app

/// What the app shows about WDA without asking it anything: the state file the MCP keeps and
/// whether its runner PID is still `xcodebuild`. Cheap enough to read each time a menu opens.
public nonisolated enum WDAServer {
    public struct Running: Sendable, Hashable, Identifiable {
        public let udid: String
        public let name: String
        public let port: Int
        public var id: String { udid }
    }

    /// Every phone WDA runs on now.
    public static func running() -> [Running] {
        let devices = WDARunner.root.appending(path: "devices", directoryHint: .isDirectory)
        let udids = (try? FileManager.default.contentsOfDirectory(atPath: devices.path)) ?? []
        return udids.sorted().compactMap { udid in
            guard let state = state(udid), isOurs(state.runnerPID, named: "xcodebuild", udid: udid) else { return nil }
            return Running(udid: udid, name: state.name ?? udid, port: state.port)
        }
    }

    /// Where `iproxy` is, or nil when it isn't installed.
    public static func iproxy() -> URL? { WDARunner.iproxyPath() }

    /// The team WDA is signed with, as "id (name)"; throws what the person must fix.
    public static func signingTeam() throws -> String {
        let team = try SigningTeam.chosen()
        return team.name == team.id ? team.id : "\(team.id) (\(team.name))"
    }

    /// Stops WDA on the phone. An MCP using it gets no answer on its next call and starts it again.
    public static func stop(udid: String) {
        guard let state = state(udid) else { return }
        if isOurs(state.runnerPID, named: "xcodebuild", udid: udid) { WDARunner.kill(state.runnerPID, named: "xcodebuild") }
        if isOurs(state.forwardPID, named: "iproxy", udid: udid) { WDARunner.kill(state.forwardPID, named: "iproxy") }
        try? FileManager.default.removeItem(at: WDARunner.folder(udid).appending(path: "state.json"))
    }

    /// The PID still runs that program and started before the state file was written: a PID
    /// reused by another `xcodebuild` after WDA's died started later.
    private static func isOurs(_ pid: Int32, named expected: String, udid: String) -> Bool {
        guard WDARunner.isRunning(pid, named: expected) else { return false }
        let file = WDARunner.folder(udid).appending(path: "state.json")
        guard let written = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return false }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        let started = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec))
        return started <= written.addingTimeInterval(1)
    }

    private static func state(_ udid: String) -> WDARunner.State? {
        guard let data = try? Data(contentsOf: WDARunner.folder(udid).appending(path: "state.json")) else { return nil }
        return try? JSONDecoder().decode(WDARunner.State.self, from: data)
    }
}

// MARK: - HTTP

/// WebDriverAgent's HTTP API. Every reply is `{"value": …, "sessionId": …}`; an error is a
/// `value` with `error` and `message`.
nonisolated enum WDAClient {
    nonisolated struct InvalidSession: Error {}

    /// The reply's `value`. A connection failure is `device_disconnected`; WDA's own errors
    /// are `wda_error`, or `InvalidSession` when the session expired.
    static func call(_ base: URL, _ method: String, _ path: String, body: Any? = nil, timeout: TimeInterval = 60) async throws -> Any? {
        var request = URLRequest(url: URL(string: base.absoluteString + path)!, timeoutInterval: timeout)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let data: Data
        do {
            (data, _) = try await URLSession.shared.data(for: request)
        } catch let error as URLError {
            throw DeviceError.disconnected(error.localizedDescription)
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let value = json?["value"]
        if let failure = value as? [String: Any], let error = failure["error"] as? String {
            if error == "invalid session id" { throw InvalidSession() }
            throw DeviceError.wda((failure["message"] as? String).map { "\(error): \($0)" } ?? error)
        }
        // POST /session puts the id beside `value`, not in it.
        if path == "/session", let sessionID = json?["sessionId"] as? String {
            return ["sessionId": sessionID]
        }
        return value
    }

    static func isAlive(_ base: URL) async -> Bool {
        (try? await call(base, "GET", "/status", timeout: 2)) != nil
    }
}
