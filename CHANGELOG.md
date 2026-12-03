# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.11.1] - 2026-12-03

### Changed
- Fingertip and `fingertip-mcp` run on macOS 26 and later, not only macOS 27: the minimum was set to the version of the Mac they were built on, and nothing in them needs 27. Built and checked on macOS 27; not yet run on a macOS 26 Mac.

## [0.11.0] - 2026-12-02

### Added
- A locked iPhone is unlocked by fingertip if the person saved its passcode (4 or 6 digits) in Settings → iPhones: before reading, before opening an app and at `connect`, while WebDriverAgent runs. The passcode stays in the Keychain, where the app's `fingertip-mcp` reads it without a prompt and any other program has to ask, and no tool takes or returns it. A code that didn't unlock the phone is not typed again (`passcode_rejected`) until it is saved again, since wrong codes disable or erase the phone, and two sessions can't both type it (`device_unlocking`). A phone the agent locked with `press_button lock` stays locked for readings. See `docs/device.md`.
- Settings → iPhones: whether iproxy and a signing team are there, each paired phone with its state, whether WebDriverAgent runs on it, and Stop. The menu bar menu says which phones WebDriverAgent runs on, with Stop. Both are read when opened, never on a timer.

## [0.10.0] - 2026-12-02

### Added
- Physical iPhones. `list_targets` lists the iPhones paired with this Mac and `connect` takes their UDID: fingertip builds WebDriverAgent from the vendored source (`Vendor/WebDriverAgent`, BSD) with the developer's own signing team, starts it on the phone and reaches it through `iproxy` (`brew install libimobiledevice`). Every reading and action tool works on the phone, in any app, and `type_text` takes accents and `ñ` (the phone's own keyboard, not the simulator's US one). The first `connect` answers `wda_building` while WDA builds; later ones reuse the running server, also after `/mcp`. With several teams in the keychain, set `developmentTeam` in `settings.json`. Recording, `set_value`, `toggle`, `select` and the `side-button`, `siri` and `apple-pay` buttons are not available on a phone yet, and there is no block list for iOS apps. See `docs/device.md`.
- A Claude Code skill, `fingertip`, on how to run a manual test with these tools: connect to the build being changed (the worktree's `app_path`), choose a window once, read little, answer `screen_changed` with the new alias, wait in the server, tap by coordinates only for a real click or a view without Accessibility, and close with `end_test` notes a reviewer can check. Settings → Claude Code → Install / Update and the onboarding install it in `~/.claude/skills/fingertip/` together with the server. It comes from 2054 fingertip calls over 48 sessions, where most avoidable errors were `ambiguous_window`, `no_window` and `app_not_running` right after launching.

### Fixed
- A Mac app that doesn't answer Accessibility (its main thread busy or hung) fails with `app_not_responding` instead of `no_window`. The timeout was read as an app without windows, so `list_windows` marked its window as on another desktop and `bring_to_front` blamed the Window menu, sending the agent after a window problem that wasn't there.

## [0.9.0] - 2026-11-09

### Changed
- MCP actions return only what changed on screen since the previous reply, the aliases that are gone, or `No changes since reading N.`, instead of the whole screen every time. Elements not listed keep their number under the new reading. The whole screen still goes out on `read_screen`, on `connect`, after a `skeleton` read, when the app changes, and when half the elements or more changed. Whole screens were 96 % of the tokens fingertip spent in an agent's context; on a Calculator run each tap went from ~1,500 characters to 300–400.
- MCP action replies leave out the frame `(x,y wxh)` of elements with an alias; `read_screen` still shows every frame, and elements without an alias keep theirs. Frames were a third of the tokens of action replies.
- MCP outline lines use one space between fields instead of two, about 14 % fewer tokens per screen.
- MCP outlines leave out empty `(0,0 0x0)` frames, which every Mac menu bar item and menu item had.

## [0.8.1] - 2026-11-09

### Fixed
- Mac test videos no longer stop a fraction of a second in. Since 0.8.0 every screenshot of a test's trace ran in its own `fingertip-mcp capture` child, and when that child exited `replayd` also interrupted the recording child's stream, so the video ended at the first traced tool while the test reported it whole. While a window is being recorded, its screenshots now come from the recorder itself; a screenshot of another window during a recording is refused instead of cutting the video.
- A Mac recording that stops on its own (the window closed, a relaunch) is now `recording_failed`, naming the file with what was recorded until then, instead of passing for a whole video. `end_test` says so in a `Video:` line, and `test.json` keeps it in `recording_error`.

## [0.8.0] - 2026-11-09

### Added
- Crash reports through Sentry, for the app and the MCP, on by default and turned off in Settings → General → Privacy. Only crashes are sent: no sessions, breadcrumbs, performance data or hangs, and `beforeSend` drops the host name, user, extra data and messages, keeps only the OS, device-model and app contexts without the locale or the per-Mac `device_app_hash`, and writes the home folder as `~` in paths. A crash is sent on the next launch of the process that hit it. The DSN in `CrashReporting.swift` is empty until a Sentry project exists; while it is, nothing starts.

### Fixed
- The app no longer uses CPU while idle. Hidden, the edge indicator kept rendering its shader every frame (about 10% CPU, more the longer the app ran), and the toast kept animating its icon when it faded out on "Thinking…". The hidden windows now drop their SwiftUI content and get it back when they show again.
- Screenshots and recordings of Mac apps no longer hang behind a stuck `replayd`. ScreenCaptureKit now runs in a short-lived child (`fingertip-mcp capture` / `record`) instead of in the MCP, which lives as long as its Claude Code session: MCPs that had used it could end up reconnecting to `replayd` in a loop for hours, pinning it at full CPU and stalling every capture on the Mac. A screenshot takes about 75 ms more.
- A Mac recording no longer outlives the MCP: the child stops and closes the `.mov` when the server dies, SIGKILL included. When `replayd` dies mid-recording, `stop_recording` answers `recording_failed` instead of saving a file that doesn't open, and the next capture doesn't hang.

## [0.7.0] - 2026-11-06

### Added
- The app is in English, with a Spanish translation that macOS picks when Spanish is the preferred language. Its strings live in `App/Fingertip/Localizable.xcstrings`, with English as the source language.

### Changed
- The MCP speaks English: server instructions, tool descriptions, error messages and the toast's status texts. Jev's prompts and the data tokens the screen readers emit are unchanged.

## [0.6.0] - 2026-11-05

### Added
- The app updates itself through Sparkle: it checks once a day, or from "Buscar actualizaciones…" in the menu bar or Settings → General → Actualizaciones, where a switch turns the automatic checks off. The update replaces the whole app, bundled `fingertip-mcp` included. The feed is the `appcast.xml` of the latest GitHub release; `scripts/release-dmg.sh` signs the DMG with the EdDSA key in the login Keychain (account `fingertip`) and writes that appcast, to be uploaded next to `Fingertip.dmg`. Installs older than this version update by hand once.

### Changed
- `CFBundleVersion` follows the marketing version instead of staying at `1`, which Sparkle compares between releases.

## [0.5.0] - 2026-11-05

### Added
- Pruebas window in the app (menu bar → "Pruebas…"): lists the saved tests newest first with name, date, target, duration and verdict (passed, failed, none, in progress); for one test, its notes, the recording in a player and each step with its arguments, error code, duration, the screen after it and the full reply, plus "Mostrar en Finder" for the test and its Jev runs. Read-only; missing or broken files show as such. ⌘R refreshes.
- Tests: `connect` with `test: "<name>"` keeps everything the test produces in `~/Library/Application Support/Fingertip/tests/<date>-<name>/` — one trace line per tool call with the screen after it, a video of the whole test and the `run_instruction` runs — and `end_test(passed, notes)` closes it with a verdict. A new `connect` or the server closing closes it without one. A plain `connect` writes nothing, as before. Typed text is redacted in the trace, as in the toast and Jev's log.
- Settings → Seguridad: the blocked apps that are installed, grouped, each with a switch to allow it, and a list of apps the user adds with "Agregar app…" to block them too. Added blocks apply from the next `connect`; allowed apps and removed blocks are read when the MCP starts, so lifting anything takes `/mcp` (an instruction injected through an unblocked text editor could otherwise edit the settings file and unblock a terminal mid-session). Fingertip itself can only be lifted by god mode.
- "Modo dios" switch in the app's Settings → Seguridad: re-registers the MCP with `FINGERTIP_UNRESTRICTED=1` so it can drive the blocked apps, after an alert that lists what that exposes. The menu-bar menu shows a warning while it is on, and "Instalar / actualizar" and the onboarding keep the chosen value.
- Docs for using `fingertip-mcp` from MCP clients other than Claude Code: the plain stdio command, a Codex `config.toml` and an `mcpServers` JSON example, and what differs outside Claude Code (manual registration, permissions on the client's process, no `Listo` in the toast without the Stop hook). Verified with Codex CLI on a Mac app.

### Changed
- Fingertip.app (`com.maxward.fingertip`) is blocked for the MCP: its Settings has the switch that lifts the block, so an injected instruction could otherwise turn it on.
- The Codex and ChatGPT desktop apps (`com.openai.codex`, `com.openai.chat`) are blocked for the MCP, like Claude's: another agent's app takes typed text as instructions with its own permissions.

### Fixed
- Registering from the app no longer drops the Jev key already in the registration when the app's Keychain has none.

## [0.4.0] - 2026-11-04

### Added
- `bring_to_front` brings a window of the connected Mac app to the front and chooses it, switching to its desktop when it is on another one (through the app's Window menu). It is off by default and runs only when Settings → General → Ventanas allows it; off, it fails with `bring_to_front_disabled`. `window_on_other_space` now points at it.
- An optional Jev step in the onboarding, before Claude Code: it explains that only `run_instruction` uses Jev and takes the API key, saved to the Keychain like Settings → Jev. The Claude Code step now flags a registration without the key when the app has one.

### Fixed
- A real click on the Mac could land in the middle of the user's drag and cut it. It now waits for every mouse button to be up, and with one still down after 2 s it sends nothing and fails with `mouse_button_held` (retry-safe).
- Key and mouse events fingertip posts on the Mac (the real click, `submit`'s Return, typing and erasing in a password field) picked up the modifiers the user was holding: with ⌘ down, a click went out as a ⌘-click and a Return as ⌘Return. They now carry no modifiers.
- `type_text` and `erase_text` on a Mac password field answered success and changed nothing, since macOS ignores AX writes there. They now post key events to the app, which reach the field with the app in the background and take any Unicode.
- `jev_missing_api_key` pointed at an Xcode scheme from the removed Jev app; it now points at Fingertip's Settings → Jev and the re-registration, and says the other tools work without the key.

## [0.3.0] - 2026-11-03

### Added
- First-launch onboarding in the Fingertip app: steps that check Xcode's iOS runtimes and sim-use (with a button that installs sim-use through Homebrew), fingertip's registration in Claude Code (flagging one that points at a server that no longer exists) and the Mac permissions. It opens by itself until finished once; the menu reopens it with **Configuración inicial…**.

## [0.2.2] - 2026-11-02

### Security
- `run_instruction`'s run log no longer stores the instruction verbatim: every text Jev could type from it (emails, quoted text, tokens with digits) is written as `[texto]`, since it may be a password.
- More Mac apps are blocked for the MCP: Hyper, Tabby, VS Code Insiders, VSCodium, Windsurf, Zed, Nova, Android Studio and every JetBrains IDE (by `com.jetbrains.` prefix), Raycast, Alfred, Keyboard Maestro, and System Settings, where privacy permissions are granted.

## [0.2.1] - 2026-11-02

### Changed
- New app icon for Fingertip: a finger pressing a button, on the standard macOS icon grid (824-point rounded square with transparent margin).

### Removed
- `scripts/generate-app-icon.swift`, which drew the old icon.

## [0.2.0] - 2026-11-02

### Removed
- The Jev app (`App/flowforge-jev`): `run_instruction` runs the same agent from Claude Code and the Fingertip app shows its steps. Run logs keep going to `~/Library/Application Support/flowforge-jev/runs/`. With it go the API only it used: `Simctl.shutdown`, `MacApp.isXcodeBuild`, `JevAgent.tap(_:)`, and `requireWindowChoice` (a Mac app with several windows now always needs a choice).

### Added
- Pop-up and menu buttons on macOS: tapping one opens its menu for real (`AXPress`, then `AXShowMenu`, then a click, each confirmed by the menu appearing as the control's child) and the next reading lists its items in `Menú` as `Flavor › Mint`; tapping it again closes it, and opening a second menu while one is open is refused (`menu_already_open`). Calculator's "Mode", which `AXPress` and `AXShowMenu` both answer without opening, now opens with a click.
- MCP `select` (`alias`, `option`): opens a pop-up or menu button, picks the item by name and reads the control back; with no such item it cancels the menu and lists the options (`option_not_found`).
- MCP `set_value` (`alias`, `value`) and `toggle` (`alias`), macOS only: write a field's text through the field editor (so a SwiftUI binding sees it), a date picker's date or a slider's number, or flip a checkbox, radio or switch, and read the result back. A read-only element is `not_settable`; a change that does not take is `no_effect`; on the simulator both are `unsupported`.
- Delivery report: each Mac action returns the strategies it tried and what each did (`not_delivered`, `no_effect`, `delivered`, `verified`), shown as the `Entrega:` line of the MCP reply (`ScreenDriver.perform` returns `[DeliveryStep]`, `ScreenInspector.lastDelivery` keeps them).
- Windows: MCP `list_windows`, and `read_screen` with `window` to choose one; the choice holds until the window closes (`window_gone`) or the app relaunches. Through the MCP, a Mac app with several windows and none chosen fails with `ambiguous_window`, listing them; `connect` still connects. Windows are identified by window number plus process start time.
- Screen recording: the MCP's `start_recording` and `stop_recording` record a `.mov` of the simulator (`simctl io recordVideo`, closed with SIGINT) or of a Mac app's window (ScreenCaptureKit `SCRecordingOutput`) and return its path. One recording per driver at a time (`already_recording`, `not_recording`), closed cleanly on `disconnect`, on SIGTERM/SIGINT/SIGHUP, or when the server's stdin ends; a `connect` that switches device names the recording it closed. The folder is a new setting in the Fingertip app (Settings → Capturas → Grabaciones).
- Destructive-step gate in `JevAgent`: a tap chosen with confidence between 0.6 and 0.9 is rated by a second Jev request (a `destructive` Noul). At 0.5 risk or more the step needs 0.9 confidence, so it stops and hands the choice to the user; a rating that fails counts as destructive. `run_instruction` says when a step was held for risk rather than for low confidence, and the run log records `risk`.
- Read dense screens by region: `read_screen` takes `skeleton: true` (each region with its element count) and `region` (only that region, kept as the focus for later actions until a whole read). On macOS each scroll area is now its own region, named from AX (Finder reads as `sidebar` and `icon view`). `JevAgent` does the same above 60 actionable elements: Jev chooses a region to look inside first, and can go back to the whole window.
- Virtual pointer: while the Fingertip menu-bar app is running, every tap or scroll on a Mac app shows a ghost pointer that glides to the element, outlines it and labels it, then fades out. The real cursor never moves, and the pointer follows a window moved since the last reading. Events travel as JSON lines over the existing `ActivityBeacon` socket (`OverlayEvent`); writes are non-blocking and `SO_NOSIGPIPE`, so a missing or dead app never affects a tool call, a partial write never splits a line, and the next event reconnects to a restarted app. The app handles events from all connections in the order they arrive, keeps accepting after transient `accept` failures, and closes a connection that sends a line over 64 KB.
- Status toast: the Fingertip app shows what the agent is doing — the tool running, each Jev step with its confidence, an error with its code, a run held for the user — and `Pensando…` between calls. Typed text and `run_instruction`'s instruction are never shown, only their length or a generic label, since they may hold a password; a run that runs out of steps says it stopped short. An optional Claude Code `Stop` hook (see `docs/mcp.md`) makes it say `Listo` when the turn ends; it sends its `$PPID`, matched against the Claude Code process that spawned the MCP, so with two sessions open one ending doesn't cut off the other. A connection now counts as a session only after it sends `OverlayEvent.session`, so the hook doesn't light the edge indicator.
- Coded errors: every failure carries a stable `code` and `retry_safe`, through the new `FingertipError` protocol. The MCP prints both on the first line of an error and returns them in `structuredContent`; a retry-safe action failure comes with the current screen. `ScreenInspector.failure` and `JevAgent.failure` hold the error; `errorMessage` is now derived from it.

### Changed
- `tap` on macOS reads back what it can and moves on when nothing happened: a press inside a row counts when the row got selected or the window changed, otherwise the row is selected instead; an element's or ancestor's `AXOpen` is tried, which makes Finder's sidebar navigate instead of only highlighting the row; a child that is the same control (same name) is activated. An "unsupported" answer to an action the element advertises is checked against the window, since Finder answers `-25205` to an `AXOpen` that navigates.
- The real-click fallback on macOS waits until the app's window is the one under the point (it may be on another Space, behind a full-screen terminal) and AX lists it, instead of a fixed 300 ms; if it never is, it sends no click and fails with `not_clickable`, where it used to click whatever covered the app.
- `retry_safe` of a failed AX action now depends on its AX error: safe when it says the call never ran (unsupported, invalid element), not for a timeout or a generic failure.
- Screenshots of a Mac app pick the window by its number instead of its frame, so two windows with the same frame no longer get mixed up.
- The Fingertip settings window has a sidebar with three sections: General (Claude Code registration), Capturas (folders, with Show in Finder and Use default) and Jev (API key). Registering runs off the main thread, and a settings file that fails to save is reported instead of ignored.
- Aliases carry the reading they came from: the outline shows `@L:N` and `tap` takes `alias: "L:N"`; a bare `N` is rejected. `tap` re-reads first and refuses with `screen_changed` if the element or anything before it changed since reading L, instead of tapping whatever now sits at that position. `JevAgent` taps through the same check; a change while Jev was deciding ends the step as `screenChanged` and the run continues.

### Fixed
- A Mac app with windows on another desktop (Space) read as having only its focused window: `list_windows` said it had none, `read_screen` read the focused one with no `ambiguous_window`, and choosing another gave `unknown_window`. Those windows are now found through the window server, count towards `ambiguous_window`, are listed as `[en otro escritorio]`, and choosing one AX cannot reach gives `window_on_other_space`; an inactive tab does not count. A chosen window that moves to another desktop gives that error instead of `window_gone`, and the choice holds. It needs Screen Recording, as screenshots do.
- The Fingertip edge indicator stayed on for the whole Claude Code session: the MCP opened its session at the first `connect` and never closed it. It now opens the session for each tool call and closes it 30 s after the last one, and the app hides the edge as soon as the Stop hook reports the end of that session's turn. The status toast keeps telling a Jev run's outcome apart (`goal_reached`, `needs_user`, `stopped`) now that `run_instruction` no longer returns `structuredContent` on success.
- A password field's value is never shown in a reading, whatever the app exposes.
- macOS actions no longer report success they did not have. `select` on a toolbar button with no menu ran it through the click fallback and answered `menu_did_not_open` with `retry_safe: true`; the click is now reported as having run the button and the error is not retry-safe, and a menu that opens late is cancelled. A press in a row that was already selected, or `AXSelected` on one, no longer verifies itself. `select` treats an item press that leaves the menu open as `no_effect`, and does not take text the control showed before the press as proof. `toggle` waits for a late press before clicking, so it no longer flips a control twice. `set_value` reads back over 600 ms and accepts a slider's rounding.
- Mac windows: the click fallback raises the chosen window and refuses to click into another window of the same app; coordinate taps and the effect checks no longer swallow `window_gone` / `ambiguous_window` or drop the chosen window silently. A control that keeps a closed `AXMenu` child no longer reads as an open menu.
- A `sim-use` or `simctl` call that never returned hung the MCP: it serves one message at a time, so every tool after it waited forever. Both now run with a deadline (30 s for `sim-use`, 60 s for `simctl`, 180 s for `simctl boot`) and fail with `process_timed_out`, retry-safe for reads (`ui`, listing devices, screenshots) and not for actions. The command and everything it spawned are killed, and their pipes are drained off the cooperative thread pool.
- A cancelled `sim-use` or `simctl` call returned at once and left the command running; the command now gets SIGTERM (and the deadline's SIGKILL if it ignores it) and the call throws `CancellationError`.
- macOS actions judged "the window changed" against two baselines: a press inside a row and an action answered "unsupported" compared with the last reading, other checks with the window just before acting. All of them now take the window just before acting.
- Two `start_recording` calls on a Mac app racing each other could open two streams and leave one running; the first claims the recording before it suspends.
- The Fingertip edge indicator's fade-out could take the window off screen after it had been shown again; it is now hidden from the main actor, and only if it is still meant to be hidden. The build has no compiler warnings.
- A Jev run's JSONL log stored the text typed into a field, which may be a password taken from the instruction. It now stores only `text_length`.
- `run_instruction` returned `structuredContent` (`{"result": …}`) on success too, and Claude Code shows that instead of the text, so the steps, the log path and the screen never reached the caller. Successful replies are text only; structured content stays on errors.
- The MCP `screenshot` tool ignored the folder chosen in the Fingertip app and always wrote to `$TMPDIR/fingertip-mcp/`; the app only changed where Jev runs go. `screenshot` now has its own setting (`screenshotsDirectory`), read on every call, keeps the temporary folder as default, uses a timestamped file name that never overwrites an earlier capture, and says so when it can't write the PNG.

## [0.1.0] - 2026-10-30

First release. fingertip lets an agent see and drive an iOS simulator or a macOS app; it grew out of the `flowforge-jev` proof of concept, whose history it keeps.

### Added
- `fingertip-mcp`, an MCP server that lets Claude Code drive a simulator or a Mac app: `list_targets`, `connect`, `read_screen`, `wait_for`, `tap`, `type_text`, `erase_text`, `submit` (Return), `scroll`, `swipe`, `press_button`, `screenshot`, `relaunch_app`, `terminate_app` and `run_instruction`. Every action returns the new screen. `wait_for` polls inside the server and can tap the moment an element appears, so short-lived UI (an approval card) is not missed between Claude turns. Long texts are cut in the outline; `full: true` returns them whole.
- Sensitive Mac apps (terminals, editors with integrated terminals, Claude, automation tools, password managers) are blocked for the MCP unless the user registers it with `FINGERTIP_UNRESTRICTED=1`.
- `MacDriver`: macOS apps as a second kind of target, read and driven through the Accessibility API with the app in the background and the cursor untouched, and captured with ScreenCaptureKit. It taps, types any Unicode, submits with a Return posted to the pid, scrolls through the scroll bar, lists menu-bar items without opening menus, and reads SwiftUI `Form` controls named by their label. It refuses to signal an app under the debugger and tells apart two running copies with the same bundle id.
- `SimulatorDriver` over [`sim-use`](https://github.com/lycorp-jp/sim-use) (Apache-2.0) and `xcrun simctl`: list, boot and shut down simulators, read the screen as a flat list grouped by region, tap by `@N` alias with the element centre as fallback, type, erase, swipe, press hardware buttons, launch and terminate the app under test. No XCTest runner, so nothing competes for the device. Text the US keyboard cannot type is rejected up front, naming the characters.
- The Jev agent (`JevAgent`): each step asks TypeSafe's System One one request with `next_element` (a Choice over the visible actionable elements plus `ninguno`, `scroll_abajo` and `scroll_arriba`), `goal_reached` (a Noul) and, when the instruction contains literal text, `text_to_type` (a Choice over strings extracted from it). It acts above 0.6 confidence, stops when the goal passes 0.5, hands the decision to the user otherwise and stops at 10 steps. Jev sees the history of steps already taken.
- Every run can start from the app's initial screen: with a bundle id set, the agent kills and relaunches the app and waits for its accessibility tree to settle before the first step.
- A run stops when the app under test dies instead of deciding on the home screen; the step is logged as `app_crashed`.
- Run log: one JSONL line per step (candidates, choice, confidence, `goal_reached`, typed text, latency, tokens), plus a screenshot after each action and whenever the screen changes on its own, deduplicated by hash across the run.
- The Jev app (SwiftUI): simulator and Mac app list, live mirror, screen inspector with manual actions, and an instruction bar that shows each step as it happens. The TypeSafe key is read from `TYPESAFE_API_KEY`, set in a user scheme that git ignores.
- MIT license.

### Changed
- The project is called fingertip and lives in `deadcode-labs/fingertip`. The package is at the repo root — `FingertipCore` (formerly `FlowforgeCore`) and `fingertip-mcp` (formerly `flowforge-mcp`) — and the Jev app is in `App/`. The app's target, scheme and bundle id stay `flowforge-jev` so it keeps its Accessibility and Screen Recording grants.
- Simulator automation moved from `maestro-ios-driver` to `sim-use` during the proof of concept: no `.xctestrun` to unpack, no port to wait on, no stale runners to kill.

### Removed
- `MaestroDriver`, the XCUITest hierarchy parsing and Maestro as a dependency.

[Unreleased]: https://github.com/deadcode-labs/fingertip/compare/v0.11.1...HEAD
[0.11.1]: https://github.com/deadcode-labs/fingertip/compare/v0.11.0...v0.11.1
[0.11.0]: https://github.com/deadcode-labs/fingertip/compare/v0.10.0...v0.11.0
[0.10.0]: https://github.com/deadcode-labs/fingertip/compare/v0.9.0...v0.10.0
[0.9.0]: https://github.com/deadcode-labs/fingertip/compare/v0.8.1...v0.9.0
[0.8.1]: https://github.com/deadcode-labs/fingertip/compare/v0.8.0...v0.8.1
[0.8.0]: https://github.com/deadcode-labs/fingertip/compare/v0.7.0...v0.8.0
[0.7.0]: https://github.com/deadcode-labs/fingertip/compare/v0.6.0...v0.7.0
[0.6.0]: https://github.com/deadcode-labs/fingertip/compare/v0.5.0...v0.6.0
[0.5.0]: https://github.com/deadcode-labs/fingertip/compare/v0.4.0...v0.5.0
[0.4.0]: https://github.com/deadcode-labs/fingertip/compare/v0.3.0...v0.4.0
[0.3.0]: https://github.com/deadcode-labs/fingertip/compare/v0.2.2...v0.3.0
[0.2.2]: https://github.com/deadcode-labs/fingertip/compare/v0.2.1...v0.2.2
[0.2.1]: https://github.com/deadcode-labs/fingertip/releases/tag/v0.2.1
