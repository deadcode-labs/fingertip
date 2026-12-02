# Driving a physical iPhone

`DeviceDriver` drives an iPhone connected to this Mac through [WebDriverAgent](https://github.com/appium/appium-ios/tree/main/packages/webdriveragent) (WDA), the XCTest server Appium's XCUITest driver uses. It reads the real accessibility tree and acts with XCTest touches and keyboard, in any app on the phone.

## Prerequisites

The audience is developers, so this is acceptable:

- Xcode, signed in to an Apple Developer account (Xcode → Settings → Accounts) with an Apple Development certificate in the keychain.
- The phone paired with this Mac (plugged in, Trust), Developer Mode on (Settings → Privacy & Security → Developer Mode), and on iOS 17+ Settings → Developer → Enable UI Automation.
- `iproxy`, from `brew install libimobiledevice`, to forward the port over USB.
- The phone unlocked when WDA starts. fingertip never types a passcode.
- With several teams in the keychain, `"developmentTeam": "<Team ID>"` in `~/Library/Application Support/fingertip/settings.json`. With one, it is used as is.

Each developer signs WDA with their own team; fingertip ships no signed binary. A free team's profile lasts 7 days, a paid one's about a year; when it expires the phone refuses to run WDA and `connect` fails with `wda_launch_failed` (rebuild by deleting the phone's folder below).

## Lifecycle

`WDARunner` (one actor per phone, process-wide) owns the server, not the driver: `connect` makes a new driver every time, and WDA must survive that.

1. **Discover.** `xcrun devicectl list devices --json-output` → name, model, iOS version, paired, Developer Mode, connected. `xcrun devicectl device info lockState` → `passcodeRequired` says whether the phone is locked.
2. **Build.** `xcodebuild build-for-testing` of the vendored source (`Vendor/WebDriverAgent`, copied first to `~/Library/Application Support/fingertip/wda/source/<commit>/`: the app bundle must not be written into) with `DEVELOPMENT_TEAM`, `CODE_SIGN_STYLE=Automatic`, `-allowProvisioningUpdates` and bundle id `<team id lowercased>.fingertip.WebDriverAgentRunner` (`com.facebook.*` belongs to another team). Derived data per phone in `wda/devices/<UDID>/`, with a stamp of the Xcode version, the WDA commit and the team: the build only runs again when one of them changes. It runs in the background: `connect` answers `wda_building` (`retry_safe`) until it ends, so no tool call blocks for minutes.
3. **Launch.** `xcodebuild test-without-building -xctestrun <glob WebDriverAgentRunner_*.xctestrun> -destination id=<UDID>`, its output to `wda/devices/<UDID>/runner.log` (WDA logs every request; a pipe nobody drains would block it). `iproxy <free local port> 8100 -u <UDID>`. Then `/status` is polled for up to 90 s; the log is read for the cases the person fixes on the phone (locked, untrusted developer, UI Automation off).
4. **Reuse.** The port and both PIDs go to `wda/devices/<UDID>/state.json`. The runner outlives the MCP: the next process (a `/mcp` reconnect, another session) adopts a server that still answers, and kills what is left of one that doesn't (checking the PID still belongs to `xcodebuild` / `iproxy`).
5. **Restart.** A connection error on a read stops what is left, starts WDA again and repeats the read once. An action is not repeated (it may have landed): it fails with `device_disconnected` and the next call starts WDA again.
6. **Disconnect** drops the WDA session only; the server stays up for the next `connect`.

## Mapping

| fingertip | WDA |
| --- | --- |
| `describeUI` | `GET /source?format=json&excluded_attributes=visible,accessible,focused,…` (the nested tree, flattened depth first) + `GET /wda/activeAppInfo` + `POST /session/:id/wda/apps/state` for the last launched app (1 = not running → `vanishedApps`) |
| element | `type` (already short: `Button`), `label`, `rawIdentifier` (not `name`, which falls back to the label), `value`, `rect` (points), `isEnabled` (`"0"`/`"1"`) |
| region | `Top` inside a `NavigationBar`/`StatusBar`, `Bottom` inside a `TabBar`/`Toolbar`/`Keyboard`, else `Content` |
| `tap` | `POST /session/:id/wda/tap {x, y}` at the element's centre; the inspector re-read just before, so no element cache |
| `type_text` | `POST /session/:id/wda/keys {value: [chars]}` |
| `erase_text` | `wda/keys` with n × `\u{8}` |
| `submit` | `wda/keys` with `\n` |
| `swipe`, `scroll` | `POST /session/:id/actions`, a W3C touch: move, down, move over 400 ms, up |
| `press_button home` | `POST /wda/homescreen` |
| `press_button lock` | `POST /wda/lock` |
| `screenshot` | `GET /screenshot` (base64 PNG, in pixels) |
| `relaunch_app`, `terminate_app` | `POST /session/:id/wda/apps/launch`, `…/terminate` |

Dropped from the reading: elements with nothing to tell them apart, a bare `Other` with only an identifier (`label-view`), scroll bars, and anything outside the screen rect. Visibility is not asked for: it is WDA's most expensive attribute.

## Measured

iPhone XR, iOS 18.7.12, USB, Xcode 27.0, WDA `c096314`, 2026-12-02:

| What | Time |
| --- | --- |
| First build (`build-for-testing`, module cache warm) | 17.5 s |
| Launch until `/status` answers | 11.2 s |
| `connect` adopting a running server | 0.5–1.0 s |
| `read_screen` (Settings, home screen) | 0.4–0.9 s |
| An action with its settle and re-read (`tap`, `type_text`, `erase_text`, `submit`) | 1.6–2.2 s; `swipe`/`scroll` 2.6–3.3 s |
| `relaunch_app` (Settings) | 4.3–4.9 s |
| `screenshot` (828×1792) | 0.2–0.3 s |
| Restart after the runner was killed, inside the next read | 6.3 s |

## What doesn't work

- `POST /session/:id/wda/pressButton {"name":"home"}` answers ok and does nothing on the XR; `/wda/homescreen` does.
- `press_button lock` (`/wda/lock`) is unreliable: it locked the XR once, and later answered "Timed out while waiting until the screen gets locked" with the phone still unlocked.
- The back gesture from the left edge isn't recognised through `/actions` (from x = 0 or 5); tap the Back button. A horizontal swipe elsewhere works (home screen pages).
- `press_button` `side-button`, `siri` and `apple-pay`, `set_value`, `toggle`, `select` and recording are `unsupported` on a phone.
- On a locked phone, reads show the lock screen and opening an app fails with `device_locked`.
- Apps with poor accessibility (games, canvas) expose little: use `screenshot`.

## Privacy

A personal phone holds messages, mail and bank apps, and there is no block list for iOS apps yet: an agent connected to the phone can read and drive any of them. Screenshots and readings stay where test sessions already go and are sent nowhere. Third-party apps may forbid automation in their terms; it is the developer's call.

## Licence

WDA is BSD-licensed (`Vendor/WebDriverAgent/LICENSE`, also in the app's `Resources/WebDriverAgent/`). To bump the pinned commit, see `Vendor/README.md`.
