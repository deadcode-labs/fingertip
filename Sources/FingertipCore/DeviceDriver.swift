//
//  DeviceDriver.swift
//  FingertipCore
//
//  A physical iPhone through WebDriverAgent. The screen is `GET /source` (the real
//  accessibility tree, in points), actions are WDA's touch and keyboard routes. The server
//  belongs to `WDARunner`, shared by every driver of the same phone. See docs/device.md.
//

import CoreGraphics
import Darwin
import Foundation

public nonisolated struct DeviceDriver: ScreenDriver {
    public let udid: String

    public init(udid: String) {
        self.udid = udid
    }

    public var name: String { "WebDriverAgent" }

    private func runner() async -> WDARunner { await WDARunner.forDevice(udid) }

    /// Checks the phone can be driven, then makes sure WDA runs on it. The first time that
    /// starts a build and fails with `wda_building` until it ends.
    public func preflight() async throws {
        guard let device = try await Devicectl.list().first(where: { $0.udid == udid }) else {
            throw DeviceError.notFound(udid)
        }
        guard device.isPaired else { throw DeviceError.notPaired(device.name) }
        guard device.isDeveloperModeOn else { throw DeviceError.developerModeOff(device.name) }
        guard device.isConnected else { throw DeviceError.notConnected(device.name) }
        let runner = await runner()
        await runner.setName(device.name)
        _ = try await runner.ensureRunning()
        try await unlockIfLocked(force: true)
    }

    // MARK: - Reading

    /// Attributes that cost time to compute and that the reading doesn't use. Visibility is
    /// the expensive one; elements off the screen are dropped by their frame instead.
    private static let excluded = "visible,accessible,focused,placeholderValue,nativeFrame,traits,minValue,maxValue,customActions,nativeAccessibilityElement,frame"

    public func describeUI() async throws -> ScreenHierarchy {
        try await unlockIfLocked(force: false)
        let tree = try await call("GET", "/source?format=json&excluded_attributes=\(Self.excluded)", retries: true)
        guard let root = tree as? [String: Any] else { throw DeviceError.wda("`/source` didn't return a tree") }
        let screen = Self.rect(root["rect"]) ?? .zero

        var elements: [UIElement] = []
        Self.flatten(root, region: "Content", screen: screen, into: &elements)
        for index in elements.indices { elements[index].alias = index + 1 }

        let app = try await call("GET", "/wda/activeAppInfo", retries: true) as? [String: Any]
        var vanished: [String] = []
        if let launched = await runner().lastLaunched, try await isNotRunning(launched) {
            vanished = [launched]
        }
        return ScreenHierarchy(
            elements: elements,
            screenSize: screen.size,
            appLabel: (root["label"] as? String)?.nilIfEmpty ?? (app?["name"] as? String)?.nilIfEmpty,
            appPackage: (app?["bundleId"] as? String)?.nilIfEmpty,
            vanishedApps: vanished
        )
    }

    /// Depth first, so the list reads top to bottom like sim-use's. Bars set the region of
    /// what they contain; only elements with something to tell them apart, inside the screen,
    /// are kept.
    private static func flatten(_ node: [String: Any], region: String, screen: CGRect, into elements: inout [UIElement]) {
        let type = node["type"] as? String ?? "Other"
        let region = switch type {
        case "NavigationBar", "StatusBar": "Top"
        case "TabBar", "Toolbar", "Keyboard": "Bottom"
        default: region
        }
        if let bounds = rect(node["rect"]), type != "Application" {
            let label = (node["label"] as? String)?.nilIfEmpty
            var text = (node["value"] as? String)?.nilIfEmpty
            var shownLabel = label
            // On a StaticText the visible text is its label, and WDA often repeats it as the value.
            if type == "StaticText" || type == "TextView", text == nil {
                text = label
                shownLabel = nil
            }
            if shownLabel == text { shownLabel = nil }
            let element = UIElement(
                alias: nil,
                identifier: (node["rawIdentifier"] as? String)?.nilIfEmpty,
                text: text,
                label: shownLabel,
                type: type,
                region: region,
                bounds: bounds,
                isEnabled: (node["isEnabled"] as? String) != "0"
            )
            // A bare `Other` with only an identifier is layout (`label-view`), and a scroll bar is
            // chrome: nothing to read or tap.
            let isLayout = type == "Other" && (label == nil && text == nil || label?.contains("scroll bar") == true)
            if element.hasIdentity, !isLayout, !bounds.isEmpty, screen.isEmpty || screen.intersects(bounds) {
                elements.append(element)
            }
        }
        for child in node["children"] as? [[String: Any]] ?? [] {
            flatten(child, region: region, screen: screen, into: &elements)
        }
    }

    private static func rect(_ value: Any?) -> CGRect? {
        guard let rect = value as? [String: Any] else { return nil }
        func number(_ key: String) -> Double { (rect[key] as? NSNumber)?.doubleValue ?? 0 }
        return CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
    }

    /// `apps/state` 1 is "not running". In the foreground or not, any other state is alive.
    private func isNotRunning(_ bundleID: String) async throws -> Bool {
        let state = try await call("POST", "/wda/apps/state", body: ["bundleId": bundleID], session: true, retries: true)
        return (state as? NSNumber)?.intValue == 1
    }

    // MARK: - Actions

    @discardableResult
    public func perform(_ action: DeviceAction) async throws -> [DeliveryStep] {
        switch action {
        case .tap(_, let point):
            // The inspector re-read just before, so the point is the element's centre now.
            _ = try await call("POST", "/wda/tap", body: ["x": point.x, "y": point.y], session: true)
        case .inputText(let text):
            _ = try await call("POST", "/wda/keys", body: ["value": text.map(String.init)], session: true)
        case .eraseText(let characters):
            _ = try await call("POST", "/wda/keys", body: ["value": Array(repeating: "\u{8}", count: characters)], session: true)
        case .submit:
            _ = try await call("POST", "/wda/keys", body: ["value": ["\n"]], session: true)
        case .swipe(let from, let to):
            // W3C actions, not `dragfromtoforduration`: that one presses for its duration before
            // moving, which a list takes as a long press.
            let finger: [String: Any] = [
                "type": "pointer", "id": "finger", "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": from.x, "y": from.y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pointerMove", "duration": 400, "x": to.x, "y": to.y],
                    ["type": "pointerUp", "button": 0],
                ],
            ]
            _ = try await call("POST", "/actions", body: ["actions": [finger]], session: true)
        case .pressButton(let button):
            switch button {
            // `/wda/pressButton` with `home` answers ok and does nothing (iPhone XR, iOS 18.7).
            case "home": _ = try await call("POST", "/wda/homescreen")
            case "lock":
                // Set before the call: `/wda/lock` can time out and the screen lock anyway, and the
                // re-read after this action must not unlock it. A phone that didn't lock is seen
                // unlocked on that re-read, which clears it.
                await runner().setLeftLocked(.byAgent)
                _ = try await call("POST", "/wda/lock")
            default: throw DeviceError.unsupported("press_button \(button)")
            }
        case .setValue, .toggle, .select:
            throw DeviceError.unsupported(action.caption)
        }
        return []
    }

    public func screenshot() async throws -> Data {
        guard let encoded = try await call("GET", "/screenshot", retries: true) as? String,
              let png = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)
        else { throw DeviceError.wda("`/screenshot` didn't return an image") }
        return png
    }

    public func startRecording(to url: URL) async throws {
        throw DeviceError.unsupported("start_recording")
    }

    public func stopRecording() async throws -> URL {
        throw RecordingError.notRecording
    }

    public func launch(bundleID: String) async throws {
        try await unlockIfLocked(force: true)
        _ = try await call("POST", "/wda/apps/launch", body: ["bundleId": bundleID], session: true)
        await runner().setLastLaunched(bundleID)
    }

    /// Fails if the app wasn't running, like the simulator's.
    public func terminate(bundleID: String) async throws {
        let terminated = try await call("POST", "/wda/apps/terminate", body: ["bundleId": bundleID], session: true)
        if (terminated as? NSNumber)?.boolValue == false {
            throw DeviceError.wda("\(bundleID) wasn't running")
        }
    }

    /// Only the WDA session goes: the server stays up for the next `connect`.
    @discardableResult
    public func disconnect() async -> URL? {
        await runner().dropSession()
        await runner().setLastLaunched(nil)
        return nil
    }

    // MARK: - Unlocking

    /// Unlocks the phone with the passcode the person saved, if it is locked and there is one;
    /// without one it stays locked and readings show the lock screen. Readings (`force` false)
    /// leave alone a phone the agent locked with `press_button lock`; `connect` and launching an
    /// app unlock it anyway. A code is typed once: see `UnlockMarker`.
    private func unlockIfLocked(force: Bool) async throws {
        let runner = await runner()
        guard try await isLocked() else {
            await runner.setLeftLocked(nil)
            return
        }
        // Readings leave alone a phone the agent locked, and one where unlocking just failed
        // (no keypad, Keychain refused): repeating it on every `wait_for` poll would swipe the
        // lock screen every few seconds or show a Keychain dialog each time.
        if !force, await runner.leftLocked != nil { return }
        // Without a passcode there is nothing to attempt, and no marker to leave behind.
        guard DevicePasscode.isSaved(udid: udid) else { return }
        let name = await runner.name
        // One attempt at a time in this process too: the marker only tells processes apart.
        guard await runner.beginUnlock() else {
            if force { throw DeviceError.unlocking(name) }
            return
        }
        do {
            try await attemptUnlock(runner: runner, name: name)
            await runner.endUnlock()
        } catch {
            await runner.endUnlock()
            guard !force else { throw error }
            // A reading goes on and shows the lock screen; `connect` and launching an app are
            // where the reason reaches the agent. Errors before the attempt (WDA unreachable)
            // propagated above, untouched.
            await runner.setLeftLocked(.unlockFailed)
            let reason = (error as? LocalizedError)?.errorDescription ?? "\(error)"
            FileHandle.standardError.write(Data("wda: reading the lock screen: \(reason)\n".utf8))
        }
    }

    /// Wakes the phone, brings up the keypad and types the saved code, under the attempt marker.
    private func attemptUnlock(runner: WDARunner, name: String) async throws {
        let marker = WDARunner.unlockAttemptFile(udid)
        // The marker first: a blocked attempt mustn't read the Keychain (another binary gets a prompt).
        if let blocked = UnlockMarker.blocked(marker) { throw blocked == .inProgress ? DeviceError.unlocking(name) : DeviceError.passcodeRejected(name) }
        // Claimed before the code is read: a passcode saved after this point deletes the marker,
        // and this attempt, holding a token that no longer matches, can't mark it rejected.
        let token: String
        switch UnlockMarker.claim(marker) {
        case .claimed(let claimed): token = claimed
        case .inProgress: throw DeviceError.unlocking(name)
        case .rejected: throw DeviceError.passcodeRejected(name)
        case .unavailable(let reason): throw DeviceError.wda("couldn't create the unlock marker \(marker.path): \(reason)")
        }
        let code: String
        do {
            guard let saved = try DevicePasscode.load(udid: udid, name: name) else {
                UnlockMarker.release(marker, token: token)
                return
            }
            code = saved
        } catch {
            UnlockMarker.release(marker, token: token)
            throw error
        }

        // Until the first digit goes in, a failure leaves nothing typed: the marker goes too.
        var keys: [Character: String] = [:]
        do {
            // `/wda/homescreen` wakes a dark screen and leaves the lock screen up; a swipe up
            // from the bottom edge then brings the keypad (or Face ID unlocks it first).
            _ = try? await call("POST", "/wda/homescreen")
            try await Task.sleep(for: .seconds(1))
            let size = try await call("GET", "/window/size") as? [String: Any]
            let width = (size?["width"] as? NSNumber)?.doubleValue ?? 375
            let height = (size?["height"] as? NSNumber)?.doubleValue ?? 812
            for _ in 1...2 {
                try await swipeUp(x: width / 2, from: height - 11, to: height / 3)
                for _ in 1...10 {
                    if !(try await isLocked()) {
                        UnlockMarker.release(marker, token: token)
                        await runner.setLeftLocked(nil)
                        return
                    }
                    if let first = code.first, let id = try await keyElement(first) {
                        keys[first] = id
                        break
                    }
                    try await Task.sleep(for: .milliseconds(300))
                }
                if !keys.isEmpty { break }
            }
            guard !keys.isEmpty else { throw DeviceError.keypadNotShown(name) }
            for digit in Set(code) where keys[digit] == nil {
                guard let id = try await keyElement(digit) else { throw DeviceError.keypadNotShown(name) }
                keys[digit] = id
            }
        } catch {
            UnlockMarker.release(marker, token: token)
            throw error
        }

        // Keys are clicked as elements: taps at their centre lost digits on the XR. From here on
        // the marker stays unless the phone is seen unlocked.
        do {
            for digit in code {
                _ = try await call("POST", "/element/\(keys[digit]!)/click", session: true)
            }
            // A failed poll (WDA restarting) proves nothing either way: keep looking until the time is up.
            for _ in 1...20 {
                try await Task.sleep(for: .milliseconds(500))
                if let locked = try? await isLocked(), !locked {
                    UnlockMarker.release(marker, token: token)
                    await runner.setLeftLocked(nil)
                    FileHandle.standardError.write(Data("wda: unlocked \(name) with the saved passcode\n".utf8))
                    return
                }
            }
        } catch {
            // Digits may have gone in: as good as a wrong code.
            UnlockMarker.markRejected(marker, token: token)
            throw error
        }
        UnlockMarker.markRejected(marker, token: token)
        throw DeviceError.passcodeRejected(name)
    }

    private func isLocked() async throws -> Bool {
        (try await call("GET", "/wda/locked", retries: true) as? NSNumber)?.boolValue ?? false
    }

    private func keyElement(_ digit: Character) async throws -> String? {
        let predicate = "type == 'XCUIElementTypeKey' AND label == '\(digit)'"
        let found = try? await call("POST", "/element", body: ["using": "predicate string", "value": predicate], session: true)
        return (found as? [String: Any])?["ELEMENT"] as? String
    }

    private func swipeUp(x: Double, from startY: Double, to endY: Double) async throws {
        let finger: [String: Any] = [
            "type": "pointer", "id": "finger", "parameters": ["pointerType": "touch"],
            "actions": [
                ["type": "pointerMove", "duration": 0, "x": x, "y": startY],
                ["type": "pointerDown", "button": 0],
                ["type": "pointerMove", "duration": 250, "x": x, "y": endY],
                ["type": "pointerUp", "button": 0],
            ],
        ]
        _ = try await call("POST", "/actions", body: ["actions": [finger]], session: true)
    }

    // MARK: - Calls

    /// One WDA call. An expired session is made again once. A server that stopped answering is
    /// started again and, for reads (`retries`), the call repeats once; an action is not
    /// repeated, since it may have landed.
    private func call(
        _ method: String, _ path: String, body: Any? = nil, session: Bool = false, retries: Bool = false
    ) async throws -> Any? {
        let runner = await runner()
        var attempts = 0
        while true {
            attempts += 1
            let base: URL
            var fullPath = path
            if session {
                let (url, id) = try await runner.session()
                base = url
                fullPath = "/session/\(id)\(path)"
            } else {
                base = try await runner.ensureRunning()
            }
            do {
                return try await WDAClient.call(base, method, fullPath, body: body)
            } catch is WDAClient.InvalidSession {
                await runner.dropSession()
                guard attempts < 2 else { throw DeviceError.wda("the session expired twice in a row") }
            } catch let error as DeviceError {
                // iOS refuses to open an app on a locked phone; say what the person must do.
                if case .wda(let message) = error, message.contains("could not be, unlocked") {
                    throw DeviceError.locked(await runner.name)
                }
                guard case .disconnected = error else { throw error }
                await runner.invalidate()
                guard retries, attempts < 2 else { throw error }
                FileHandle.standardError.write(Data("wda: no answer (\(error.errorDescription ?? "")); starting it again\n".utf8))
            }
        }
    }
}

/// `wda/devices/<UDID>/unlock-attempt`, so that a passcode is typed at most once per time the
/// person saves it, across every fingertip process. Created atomically before the first step
/// with a token (the claiming PID and a nonce); removed when the phone is seen unlocked or
/// nothing was typed; `rejected` when a typed code didn't unlock it or typing was cut short. A
/// marker whose process is gone counts as rejected: it may have died with digits typed. Only the
/// attempt that wrote the token changes the file: saving the passcode again deletes it, and a
/// late attempt must not undo that.
private nonisolated enum UnlockMarker {
    enum Claim { case claimed(String), inProgress, rejected, unavailable(String) }
    enum Blocked { case inProgress, rejected }

    /// Why an attempt can't start now, or nil when it can.
    static func blocked(_ url: URL) -> Blocked? {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // Empty for the instant between another process's `open` and its `write`.
        // Older than that, its process died before writing. Nothing was typed, but deleting it by
        // path could delete a marker another process just made: it stays, read as rejected,
        // until the person saves the passcode again.
        if content.isEmpty {
            let created = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            return (created.map { -$0.timeIntervalSinceNow < 10 } ?? false) ? .inProgress : .rejected
        }
        let pid = content.split(separator: " ").first.flatMap { Int32($0) }
        if let pid, pid != getpid(), WDARunner.isRunning(pid, named: "fingertip-mcp") { return .inProgress }
        return .rejected
    }

    static func claim(_ url: URL) -> Claim {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var descriptor: Int32 = -1
        for _ in 1...3 {
            descriptor = open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
            if descriptor >= 0 { break }
            guard errno == EEXIST else { return .unavailable(String(cString: strerror(errno))) }
            // Gone again between `open` and the read (another attempt just ended): try again.
            switch blocked(url) {
            case .inProgress: return .inProgress
            case .rejected: return .rejected
            case nil: continue
            }
        }
        guard descriptor >= 0 else { return .inProgress }
        let token = "\(getpid()) \(UUID().uuidString)"
        let bytes = Array(token.utf8)
        let written = write(descriptor, bytes, bytes.count)
        let reason = written < 0 ? String(cString: strerror(errno)) : "wrote \(written) of \(bytes.count) bytes"
        close(descriptor)
        guard written == bytes.count else {
            try? FileManager.default.removeItem(at: url)
            return .unavailable(reason)
        }
        return .claimed(token)
    }

    static func markRejected(_ url: URL, token: String) {
        guard holds(url, token) else { return }
        try? "rejected".write(to: url, atomically: true, encoding: .utf8)
    }

    static func release(_ url: URL, token: String) {
        guard holds(url, token) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func holds(_ url: URL, _ token: String) -> Bool {
        (try? String(contentsOf: url, encoding: .utf8)) == token
    }
}

private nonisolated extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
