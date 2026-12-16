# Jumpmaster for macOS

Jumpmaster is an unofficial native connector for the Skydive text composer. It runs locally on an Apple silicon Mac with macOS 26 or later. It uses the signed-in Skydive session. Keep the Mac unlocked and finish Skydive setup in ChatGPT, including one typed request.

## Set up the app

Start with the [source build instructions](README.md#native-mac-app). The installer creates the app and extension on your Mac.

1. Open **Jumpmaster** in your home folder’s **Applications** folder. To reinstall the local build, extract `dist/native/Jumpmaster-Mac.zip` there. Keep the name **Jumpmaster.app**.
2. Click **Allow…** beside **Accessibility** and enable **Jumpmaster** in System Settings. This lets the app write to the Skydive text composer, submit a request and press Stop.
3. Repeat for **Screen Recording** to let the app read Skydive replies. You can send instructions without this permission, but automatic reply comparison and image reads will be unavailable.
4. Reopen the app if macOS requests it. Use Refresh to check access. Reconnect your MCP client after changing permissions.
5. Leave **Track task completion** off for the ordinary UI path. Turn it on for the optional [read-only task monitor](PREVIEW.md). Reconnect after making a change. The monitor is experimental and falls back to the UI when it cannot identify a matching record.

Only connect software you trust with control of the signed-in desktop. Keep the client’s tool approvals enabled. The MCP connection has real access to other applications through Skydive. macOS grants access to the app as a whole. Any local client able to run this connector can use its tools. The connector does not authenticate each client separately.

## Explore the tools

Select **View MCP Tools** at the top of the setup window or press **⇧⌘T**. Choose a tool under Tasks, Replies or Session. Search by tool name, description or parameter. Each entry explains what the tool does, which parameters are required, whether Jumpmaster asks for approval, and how to ask an assistant to use it. **Copy** copies the example without running anything.

## Connect Claude Desktop

Disable the previous **Skydive MCP (Unofficial)** extension in Claude if installed. Click **Install in Claude Desktop…** in the setup window, or open `dist/native/Jumpmaster-MCP.mcpb` in Claude. Review and accept **Jumpmaster MCP** if you trust it. The extension has its own identifier and contains a launcher plus a manifest. Keep the native app installed in `~/Applications` or `/Applications`. The extension checks the user location first.

The native connector requires no Node runtime or separate jumpmaster-bridge helper. Leave their macOS permission settings unchanged. If Claude shows two sets of Skydive tools, disable the older installation before testing.

## Connect another local client

In Jumpmaster 1.7, select the client’s logo and name under **Connect a client**. On 1.6, use the **Add to…** menu. Review the program and the absolute path before continuing. The command-line options register a user-level stdio server using the selected client’s installed CLI. For the editors, Jumpmaster opens an installation link in the matching app. Accept any install prompt yourself. Keep tool approvals on.

| Client and setup reference | After installation | Disconnect |
| --- | --- | --- |
| [Codex](https://developers.openai.com/codex/mcp/) | Reopen the local session and check `codex mcp get jumpmaster` | `codex mcp remove jumpmaster` |
| [Claude Code](https://code.claude.com/docs/en/mcp) | Open a fresh session and check `/mcp` | `claude mcp remove --scope user jumpmaster` |
| [Grok Build CLI](https://docs.grok.com/build/features/mcp-servers) | Run `grok mcp list`. Check inherited Claude or Cursor settings before adding another entry. | `grok mcp remove jumpmaster` for a direct entry, or remove it at the source if inherited |
| [Cursor](https://cursor.com/docs/context/mcp/install-links) | Check the MCP tools in Cursor Settings | Remove only the jumpmaster entry in the relevant MCP settings |
| [VS Code](https://code.visualstudio.com/api/extension-guides/ai/mcp) | Run **MCP: List Servers** and check jumpmaster | Remove jumpmaster from the relevant mcp.json servers object |
| [Gemini CLI](https://geminicli.com/docs/tools/mcp-server/) | Run `gemini mcp list` | `gemini mcp remove --scope user jumpmaster` |

If the app cannot find the command-line program, use **Copy Command** and run it in a terminal with the intended client profile. **Copy Config** in the editor sheet provides the appropriate JSON shape. A possible duplicate in a known settings file blocks automatic registration. Review alternate profiles, project overrides and inherited entries manually. Client settings remain local. A hosted assistant with only HTTPS integrations cannot launch this app. Avoid pasting the local path or configuration into a public chat.

An accepted command or an opened installer is only the first step. Reconnect the client and confirm that its tool list contains all ten tools. In a new chat, try “Use Skydive to display READY 742 as a text reply and do nothing else. Read back what you saw.” Verify the actual tool call and text. The operation uses the signed-in Skydive account.

### Manual configuration

The native installer also adds `~/.local/bin/jumpmaster-mcp`. Run it without arguments for stdio, or use `jumpmaster-mcp --doctor` to check access. The app uses the identifier `local.jumpmaster.mcp`. On macOS 27.2, look in **Device Control and Data Access** and **Screen & System Audio Recording** for **Jumpmaster.app**. Permissions previously granted to other apps do not carry over.

Use **Copy Config** or the generated `dist/native/mcp.json`. Merge the `jumpmaster` entry with your existing servers. Choose stdio when prompted. The configuration uses the absolute path to the installed app and passes one argument, `--connect`. For clients with separate fields, put the unquoted path in the command field and the argument in the arguments list. To print the configuration again, run the following.

```sh
"$HOME/Applications/Jumpmaster.app/Contents/MacOS/Jumpmaster" --config
```

Replace `--config` with `--doctor` for a fresh permission report from an app instance launched in the same way as the MCP connection.

Ask the AI to run this first check.

> Call jumpmaster_status. Confirm that installed, accessibility and screenRecording are true and locked is false. If they are, use jumpmaster_run to display READY 742 in Skydive without taking any other action. Report exactly which new text you observed.

A visible answer can be missed or misread. Use `jumpmaster_read` to inspect the current overlay, or request `include_images` to see a cropped image. Do not repeat an unconfirmed command blindly. See [the ten tools](README.md#tools) for steering, waiting and stopping. See [cleaning up the screen](README.md#cleaning-up-the-screen) to hide the panel temporarily or close a single reply. Press Escape twice to stop Skydive manually.

Version 1.5 adds [shared status and human-approved recovery](README.md#shared-status-and-recovery) while preserving [exclusive control](README.md#one-caller-at-a-time). After updating Jumpmaster.app, reconnect any existing clients so they discover the new tools. Claude Desktop’s existing native extension loads the app on each connection. If necessary, switch that extension off and back on.

## What runs on your Mac

- The signed app contains the SwiftUI setup window, the MCP server and the Accessibility and OCR code. The setup window may be closed while using the server. Use the configured `--connect` launch path so macOS attributes control and capture to the app across clients.
- Each connection opens a background instance through Launch Services. The front process connects stdin and stdout with two local pipes in a temporary, user-only directory. It unlinks both names once connected. The app has no listening network port or persistent login service. Disconnecting stops the connection, and a task already submitted to Skydive can continue.
- Only Skydive annotation windows are selected for OCR. The app uses local Apple Vision text recognition and returns images only when explicitly requested. Neither prompts nor screenshots are recorded by the connector. Skydive and the calling AI have their own data retention and account usage.
- Skydive’s text panel, activity controls and annotation windows are shared with other clients and manual use. All updated Jumpmaster clients on the same user account share one reservation. This implementation depends on the English UI tested with Skydive 26.1213.1002518. It can break when that UI changes. No official delegation API is implied.

## Local development

Install Xcode command-line tools and Node with npm for building and running the test client. The build exports the ten MCP schemas from the existing SDK implementation and SQL from the preview. The compiled Mac application runs using system frameworks.

```sh
npm ci --ignore-scripts
npm test
npm run build:native
```

The default build is ad hoc signed. To install a development build, quit the setup window, disconnect any active clients, and set `SIGN_IDENTITY` to a valid local code signing identity if available. Use the same identity on updates to help retain macOS permission grants. The installer replaces a previous copy with the same name and bundle identifier in your user Applications folder.

```sh
npm run install:native
npm run test:native
```

The local build script does not notarize the app. The Claude extension is a separate unsigned local bundle. The verification script checks signatures, tests the generated client config and extracted extension, uses the Claude launcher when present, and checks argument validation without issuing a desktop instruction.

After building both Node variants with `npm run build` and `npm run build:preview`, use `npm run session-test` to verify lock contention across four connections without submitting a task. Add `-- --live` to send a text-only request, verify exclusion after timeout, and remove only the test reply. Add `--disconnect` to that live test to verify that a disconnected client leaves its running task protected. The Mac needs an idle, visible text composer.

With the idle composer visible, `npm run reset-test` checks the refusal of a nonexistent orphan and invalid approval parameters. Add `-- --restart` only if you want the real Mac confirmation. The test checks for an empty panel with no visible overlays and never presses an approval button. Choose **Restart Skydive** to confirm. Jumpmaster does not ask for a password or Touch ID.

For a live test using the installed app’s own permissions, use the following commands. These submit real Skydive requests. The stop test requires the optional monitor to be enabled and should run only on an idle Mac.

```sh
export JUMPMASTER_TEST_COMMAND="$PWD/native/jumpmaster-mcp"
npm run smoke -- --live
npm run click-test
npm run stop-test
```

With the text composer visible and idle, `npm run cleanup-test` asks for a separate random test reply. It closes only that reply, checks that its old ID is rejected, then hides and reopens the panel to check that other replies remain. Leave the pointer still during the test.

To remove the integration, disconnect the server, remove the native extension from Claude, revoke the app’s permissions in System Settings and move Jumpmaster.app to the Trash. The original Node installation is separate.
