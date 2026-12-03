//
//  Device.swift
//  FingertipCore
//
//  Physical iPhones connected to this Mac: finding them through `devicectl`, the
//  signing team WebDriverAgent is built with, and the errors a phone can give.
//  The driver itself is in DeviceDriver.swift, WDA's lifecycle in WDARunner.swift.
//

import Foundation
import Security

/// An iPhone CoreDevice knows about (paired at some point), connected or not.
public nonisolated struct PhysicalDevice: Hashable, Sendable {
    public let udid: String
    public let name: String
    public let model: String
    public let osVersion: String
    /// Reachable now, over the cable or the network.
    public let isConnected: Bool
    public let isPaired: Bool
    public let isDeveloperModeOn: Bool

    /// A physical device's UDID: 8-16 hex (A12 and later) or 40 hex (older). A simulator's
    /// is 8-4-4-4-12, so the shape alone tells them apart. Validated before it reaches argv.
    public static func isDeviceUDID(_ udid: String) -> Bool {
        let groups = udid.split(separator: "-", omittingEmptySubsequences: false)
        let lengths = groups.map(\.count)
        guard lengths == [8, 16] || lengths == [40] else { return false }
        return groups.allSatisfy { $0.allSatisfy(\.isHexDigit) }
    }

    /// The iPhones CoreDevice knows, connected first.
    public static func all() async throws -> [PhysicalDevice] {
        try await Devicectl.list()
    }
}

nonisolated enum Devicectl {
    /// The iPhones CoreDevice knows, connected first.
    static func list() async throws -> [PhysicalDevice] {
        let json = try await run(["list", "devices"])
        let devices = ((json["result"] as? [String: Any])?["devices"] as? [[String: Any]]) ?? []
        return devices.compactMap { device -> PhysicalDevice? in
            let hardware = device["hardwareProperties"] as? [String: Any] ?? [:]
            let properties = device["deviceProperties"] as? [String: Any] ?? [:]
            let connection = device["connectionProperties"] as? [String: Any] ?? [:]
            guard hardware["reality"] as? String == "physical", hardware["platform"] as? String == "iOS",
                  let udid = hardware["udid"] as? String
            else { return nil }
            return PhysicalDevice(
                udid: udid,
                name: properties["name"] as? String ?? udid,
                model: hardware["marketingName"] as? String ?? hardware["productType"] as? String ?? "iPhone",
                osVersion: properties["osVersionNumber"] as? String ?? "?",
                isConnected: connection["tunnelState"] as? String == "connected" || connection["transportType"] != nil,
                isPaired: connection["pairingState"] as? String == "paired",
                isDeveloperModeOn: properties["developerModeStatus"] as? String == "enabled"
            )
        }
        .sorted { $0.isConnected && !$1.isConnected }
    }

    /// Whether the phone asks for its passcode now. XCTest can't start on a locked phone:
    /// `xcodebuild` waits for it forever.
    static func isLocked(udid: String) async throws -> Bool {
        let json = try await run(["device", "info", "lockState", "--device", udid])
        return ((json["result"] as? [String: Any])?["passcodeRequired"] as? Bool) ?? false
    }

    /// devicectl writes its JSON to a file, not to stdout.
    private static func run(_ arguments: [String]) async throws -> [String: Any] {
        let output = URL.temporaryDirectory.appending(path: "fingertip-devicectl-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: output) }
        let result = try await Subprocess.run(
            URL(filePath: "/usr/bin/xcrun"), ["devicectl"] + arguments + ["--json-output", output.path, "-q"],
            label: "devicectl \(arguments.prefix(2).joined(separator: " "))", timeout: .seconds(30), isRead: true
        )
        guard let data = try? Data(contentsOf: output),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            let stderr = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw DeviceError.devicectlFailed(stderr.isEmpty ? "exit \(result.status)" : stderr)
        }
        return json
    }
}

// MARK: - Signing

/// A development team with a valid Apple Development certificate in the keychain.
nonisolated struct SigningTeam: Hashable, Sendable {
    let id: String
    let name: String

    /// The team in `developmentTeam` in the settings; else the only team in the keychain.
    static func chosen() throws -> SigningTeam {
        let teams = available()
        if let configured = FingertipSettings.load().developmentTeam?.trimmingCharacters(in: .whitespaces), !configured.isEmpty {
            return teams.first { $0.id == configured } ?? SigningTeam(id: configured, name: configured)
        }
        switch teams.count {
        case 0: throw DeviceError.noSigningTeam
        case 1: return teams[0]
        default: throw DeviceError.severalSigningTeams(teams)
        }
    }

    /// The certificate's organizational unit is the Team ID; the value in parentheses of its
    /// common name is the person's own id, not the team.
    static func available() -> [SigningTeam] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
        ]
        var items: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &items) == errSecSuccess,
              let certificates = items as? [SecCertificate]
        else { return [] }

        var teams: [SigningTeam] = []
        for certificate in certificates {
            guard let summary = SecCertificateCopySubjectSummary(certificate) as String?,
                  summary.hasPrefix("Apple Development:"),
                  isValidNow(certificate),
                  let subject = subjectFields(of: certificate),
                  let id = subject[kSecOIDOrganizationalUnitName as String]
            else { continue }
            let team = SigningTeam(id: id, name: subject[kSecOIDOrganizationName as String] ?? id)
            if !teams.contains(team) { teams.append(team) }
        }
        return teams.sorted { $0.id < $1.id }
    }

    private static func subjectFields(of certificate: SecCertificate) -> [String: String]? {
        let keys = [kSecOIDX509V1SubjectName] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let subject = values[kSecOIDX509V1SubjectName as String] as? [String: Any],
              let entries = subject[kSecPropertyKeyValue as String] as? [[String: Any]]
        else { return nil }
        var fields: [String: String] = [:]
        for entry in entries {
            if let label = entry[kSecPropertyKeyLabel as String] as? String, let value = entry[kSecPropertyKeyValue as String] as? String {
                fields[label] = value
            }
        }
        return fields
    }

    private static func isValidNow(_ certificate: SecCertificate) -> Bool {
        let keys = [kSecOIDX509V1ValidityNotAfter] as CFArray
        guard let values = SecCertificateCopyValues(certificate, keys, nil) as? [String: Any],
              let entry = values[kSecOIDX509V1ValidityNotAfter as String] as? [String: Any],
              let seconds = entry[kSecPropertyKeyValue as String] as? NSNumber
        else { return true }
        return Date(timeIntervalSinceReferenceDate: seconds.doubleValue) > .now
    }
}

// MARK: - Passcode

/// A phone's passcode, saved only by the person (Fingertip → Settings → iPhones) and only for
/// fingertip to unlock that phone. The Keychain item is written by the MCP binary itself
/// (`fingertip-mcp passcode`), so it is the binary the item trusts and reads it without a
/// prompt; no tool takes it or returns it.
public nonisolated enum DevicePasscode {
    private static let service = "com.maxward.fingertip.device-passcode"

    /// 4 or 6 digits, the passcodes iOS submits as soon as the last digit is in.
    public static func isValid(_ code: String) -> Bool {
        (code.count == 4 || code.count == 6) && code.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// The saved passcode, or nil when there is none. A `fingertip-mcp` other than the one that
    /// saved it gets a Keychain prompt here; denied, it fails instead of acting as if none was saved.
    static func load(udid: String, name: String) throws -> String? {
        var query = baseQuery(udid)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw DeviceError.passcodeUnreadable(name, status)
        }
        // Something else wrote it: unusable, which is not the same as none.
        guard let code = String(data: data, encoding: .utf8), isValid(code) else {
            throw DeviceError.passcodeUnreadable(name, errSecDecode)
        }
        return code
    }

    /// Whether one is saved, without reading it: asking for attributes only prompts no one.
    /// A Keychain that can't be asked (locked, no UI) counts as none, and says so on stderr.
    public static func isSaved(udid: String) -> Bool {
        var query = baseQuery(udid)
        query[kSecReturnAttributes as String] = true
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status != errSecSuccess, status != errSecItemNotFound {
            FileHandle.standardError.write(Data("passcode: the Keychain didn't say whether one is saved (\(status))\n".utf8))
        }
        return status == errSecSuccess
    }

    /// Saves `code`, or removes the saved one when it is nil. Either way the phone gets a new
    /// attempt: saving again is how the person says the code is right now.
    static func save(_ code: String?, udid: String) throws {
        // Deleted and added again, not updated: the item trusts the binary that created it, and
        // that has to be the one saving now. If the add fails the old code is gone too.
        let deleted = SecItemDelete(baseQuery(udid) as CFDictionary)
        guard deleted == errSecSuccess || deleted == errSecItemNotFound else {
            throw DeviceError.keychain("the Keychain didn't let the saved passcode be replaced (\(deleted))")
        }
        try? FileManager.default.removeItem(at: WDARunner.unlockAttemptFile(udid))
        guard let code else { return }
        var attributes = baseQuery(udid)
        attributes[kSecValueData as String] = Data(code.utf8)
        attributes[kSecAttrLabel as String] = "fingertip: passcode of iPhone \(udid)"
        let added = SecItemAdd(attributes as CFDictionary, nil)
        guard added == errSecSuccess else {
            throw DeviceError.keychain("the Keychain refused the passcode (\(added)); none is saved now")
        }
    }

    /// `fingertip-mcp passcode set <UDID>` (the code on stdin) and `fingertip-mcp passcode
    /// remove <UDID>`, which the app runs. Returns the exit status, or nil for other arguments.
    public static func runCommand(_ arguments: [String]) -> Int32? {
        guard arguments.first == "passcode" else { return nil }
        guard arguments.count == 3, PhysicalDevice.isDeviceUDID(arguments[2]) else {
            FileHandle.standardError.write(Data("usage: fingertip-mcp passcode set|remove <UDID> (the code on stdin for set)\n".utf8))
            return 64
        }
        let udid = arguments[2]
        do {
            switch arguments[1] {
            case "set":
                let input = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
                let code = input.trimmingCharacters(in: .whitespacesAndNewlines)
                guard isValid(code) else {
                    FileHandle.standardError.write(Data("the passcode must be 4 or 6 digits\n".utf8))
                    return 65
                }
                try save(code, udid: udid)
            case "remove":
                try save(nil, udid: udid)
            default:
                return 64
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
            return 1
        }
    }

    private static func baseQuery(_ udid: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: udid,
        ]
    }
}

// MARK: - Errors

nonisolated enum DeviceError: FingertipError {
    case notFound(String)
    case notConnected(String)
    case notPaired(String)
    case developerModeOff(String)
    case locked(String)
    /// Locked before WDA started: XCTest can't start there, passcode or not.
    case lockedBeforeStart(String)
    /// Locked, a passcode saved, and the keypad didn't come up. Nothing was typed.
    case keypadNotShown(String)
    /// Another fingertip process is unlocking the phone now.
    case unlocking(String)
    /// The saved passcode was typed and the phone stayed locked: it isn't typed again.
    case passcodeRejected(String)
    /// The Keychain refused the passcode to this binary (a prompt denied, or no way to show one).
    case passcodeUnreadable(String, OSStatus)
    case devicectlFailed(String)
    case noSigningTeam
    case severalSigningTeams([SigningTeam])
    case iproxyNotInstalled
    case sourceNotFound
    /// The first build runs in the background; `connect` again in a minute.
    case building(String)
    case buildFailed(detail: String, log: URL)
    case launchFailed(detail: String, log: URL)
    case untrustedDeveloper(String)
    case uiAutomationDisabled(String)
    /// WDA stopped answering (cable, reboot, the runner died).
    case disconnected(String)
    case wda(String)
    case keychain(String)
    case unsupported(String)

    var code: String {
        switch self {
        case .notFound: "device_not_found"
        case .notConnected: "device_not_connected"
        case .notPaired: "device_not_paired"
        case .developerModeOff: "developer_mode_off"
        case .locked, .lockedBeforeStart, .keypadNotShown: "device_locked"
        case .unlocking: "device_unlocking"
        case .passcodeRejected: "passcode_rejected"
        case .passcodeUnreadable: "passcode_unreadable"
        case .devicectlFailed: "devicectl_failed"
        case .noSigningTeam: "no_signing_team"
        case .severalSigningTeams: "several_signing_teams"
        case .iproxyNotInstalled: "iproxy_not_installed"
        case .sourceNotFound: "wda_source_not_found"
        case .building: "wda_building"
        case .buildFailed: "wda_build_failed"
        case .launchFailed: "wda_launch_failed"
        case .untrustedDeveloper: "untrusted_developer"
        case .uiAutomationDisabled: "ui_automation_disabled"
        case .disconnected: "device_disconnected"
        case .wda: "wda_error"
        case .keychain: "keychain_error"
        case .unsupported: "unsupported"
        }
    }

    /// Everything here failed before an action reached the phone, except a WDA error,
    /// which can come after a gesture started.
    var retrySafe: Bool {
        if case .wda = self { return false }
        return true
    }

    var errorDescription: String? {
        switch self {
        case .notFound(let udid):
            "No iPhone with UDID \(udid) is known to this Mac. Plug it in and trust this Mac on the phone; `list_targets` lists the ones that are."
        case .notConnected(let name):
            "\(name) isn't connected: plug it in (or put it on the same network) and unlock it."
        case .notPaired(let name):
            "\(name) isn't paired with this Mac: plug it in, unlock it and tap Trust on the phone."
        case .developerModeOff(let name):
            "Developer Mode is off on \(name): turn it on in Settings → Privacy & Security → Developer Mode (the phone restarts), then connect again."
        case .locked(let name):
            "\(name) is locked. The person unlocks it, or saves its passcode in Fingertip → Settings → iPhones so fingertip unlocks it while WebDriverAgent runs."
        case .lockedBeforeStart(let name):
            """
            \(name) is locked, and WebDriverAgent can't start on a locked phone. The person unlocks it once; while \
            WebDriverAgent runs, fingertip unlocks it with the passcode saved in Fingertip → Settings → iPhones.
            """
        case .keypadNotShown(let name):
            "\(name) is locked and fingertip couldn't bring up its keypad; nothing was typed. Try again, or the person unlocks it."
        case .unlocking(let name):
            "Another fingertip session is unlocking \(name) right now. Try again in a few seconds."
        case .passcodeRejected(let name):
            """
            The passcode saved for \(name) didn't unlock it (or the attempt was cut short), so fingertip won't type it \
            again: too many wrong codes disable or erase the phone. The person unlocks it and saves the passcode again \
            in Fingertip → Settings → iPhones.
            """
        case .passcodeUnreadable(let name, let status):
            """
            fingertip couldn't read the passcode saved for \(name) from the Keychain (\(status)). A fingertip-mcp other \
            than the app's asks for it with a dialog: the person allows it, or registers the app's server \
            (Settings → General → Install / Update).
            """
        case .devicectlFailed(let detail):
            "`xcrun devicectl` failed: \(detail)"
        case .noSigningTeam:
            "No Apple Development certificate in the keychain. Sign in to Xcode with your Apple Developer account (Xcode → Settings → Accounts) and create one."
        case .severalSigningTeams(let teams):
            """
            Several teams can sign WebDriverAgent: \(teams.map { "\($0.id) (\($0.name))" }.joined(separator: ", ")). \
            The person chooses one: set "developmentTeam" to its id in ~/Library/Application Support/fingertip/settings.json.
            """
        case .iproxyNotInstalled:
            "iproxy not found. Install it with `brew install libimobiledevice`."
        case .sourceNotFound:
            "WebDriverAgent's source isn't next to fingertip-mcp (Vendor/WebDriverAgent in the repo, WebDriverAgent in the app's Resources)."
        case .building(let name):
            "Building WebDriverAgent for \(name) — the first time takes a few minutes. Call `connect` again in a minute."
        case .buildFailed(let detail, let log):
            "Building WebDriverAgent failed: \(detail)\nFull log: \(log.path)"
        case .launchFailed(let detail, let log):
            "WebDriverAgent didn't start on the phone: \(detail)\nFull log: \(log.path)"
        case .untrustedDeveloper(let name):
            "\(name) doesn't trust the developer that signed WebDriverAgent yet. On the phone: Settings → General → VPN & Device Management → your developer certificate → Trust. Then connect again."
        case .uiAutomationDisabled(let name):
            "UI Automation is off on \(name). On the phone: Settings → Developer → Enable UI Automation. Then connect again."
        case .disconnected(let detail):
            "WebDriverAgent stopped answering (\(detail)). Check the cable and that the phone is unlocked, then `connect` again."
        case .wda(let message):
            "WebDriverAgent: \(message)"
        case .keychain(let message):
            "Keychain: \(message)"
        case .unsupported(let action):
            "«\(action)» isn't available on a physical iPhone."
        }
    }
}
