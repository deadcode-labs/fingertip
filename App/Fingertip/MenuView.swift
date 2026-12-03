//
//  MenuView.swift
//  Fingertip
//

import FingertipCore
import SwiftUI

struct MenuView: View {
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @AppStorage(ClaudeMCPInstaller.unrestrictedKey) private var unrestricted = false
    @State private var phones = WDAServer.running()

    var body: some View {
        if unrestricted {
            Text("⚠︎ God mode on: blocked apps allowed")
            Divider()
        }

        // SwiftUI builds this menu once; it is read again from WDA's state file and its PID each
        // time a menu opens: no timer, no network.
        ForEach(phones) { server in
            Text("WebDriverAgent running on \(server.name)")
            Button("Stop WebDriverAgent") {
                WDAServer.stop(udid: server.udid)
                phones = WDAServer.running()
            }
            Divider()
        }

        Button("Tests…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "tests")
        }
        // On an item that is always there: an empty ForEach would drop the modifier.
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            phones = WDAServer.running()
        }

        Button("Settings…") {
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
        .keyboardShortcut(",")

        Button("Check for Updates…") {
            AppUpdater.shared.checkForUpdates()
        }

        Button("Setup…") {
            NSApp.activate(ignoringOtherApps: true)
            openWindow(id: "onboarding")
        }

        Divider()

        Button("Quit Fingertip") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
