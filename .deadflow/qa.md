Fingertip has two parts: a menu bar app with its settings, and an MCP server that reads and drives other apps. The app under test is a disposable copy with its own empty data. Another Fingertip is installed on this Mac: it belongs to the person, and it is the one behind the `fingertip` tools.

- Test the app's own windows with `fingertip`.
- Test a change in the server with the `version` tools, which are the server of the version under test. Its target is the app under test itself.
- What only shows on a simulator or an iPhone cannot be checked here: say so instead of trying.
- In Settings, do not install the MCP server in Claude Code, save API keys or phone passcodes, or lift the block of sensitive apps: those reach the person's own account and Keychain.
- Do not install updates.
