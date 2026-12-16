# Jumpmaster task monitor preview

Version 1.6.0-preview.1 adds optional, read-only task tracking to the same ten tools. It is a local experiment on Skydive 26.1213.1002518, with no cloud endpoint or new sign-in.

## Try it in the native app

Open [Jumpmaster](NATIVE.md), turn on **Track task completion**, and reconnect your AI client. The native version uses the same SQL and matching rules. It reports `disabled` when switched off. The Node preview below remains available separately.

## Try it separately

For a regular Claude Desktop test, leave the installed extension enabled and ask Claude to call `jumpmaster_status`. To test the separate preview, run `npm ci --ignore-scripts` and `npm run build:preview` in the project directory, then choose one of these options.

- **Claude Code** — In this project directory, run `claude --strict-mcp-config --mcp-config "$PWD/dist/preview/mcp.json"`. This selects just the preview for that CLI session.
- **Claude Desktop** — Disable the stable extension before opening the unsigned bundle `dist/preview/jumpmaster-mcp-preview.mcpb`. Switch the extensions back to return to the stable version.
- **Other clients** — Use the stdio command in `dist/preview/mcp.json`. Keep this folder in place.

Call `jumpmaster_status`. An available monitor reports `task_monitor: "available"`. When the database is unavailable it reports `ui_fallback`. A readable database does not guarantee a match for every request. Ask for a short answer in Skydive's overlay. Use `jumpmaster_wait` with your latest `run_id` on the same connection if the request timed out. Shared status works without the monitor. To see the matched task, send its `run_id` to `jumpmaster_status` on the originating connection.

## How it works

The preview takes a database checkpoint immediately before sending the instruction through the existing helper. It considers only newer typed tasks in a short submission window with the exact same instruction. It matches inside SQLite, pins the row and submission ID, and rejects ambiguous matches. Each read opens the database in read-only mode with query-only enabled. It skips multiple profiles, symlinks at the profile and file level, unsupported runtimes and unusable stores. The MCP client cannot submit arbitrary SQL, look up unrelated task IDs, or request stored prompts.

While a match exists, the monitor waits on the task record and checks the composer periodically for a usage pause. A matching record can also confirm that a fast request reached Skydive if the UI acknowledgment was missed. The server never repeats the action automatically. Without a match the original UI path remains in use.

| Result | Interpretation |
| --- | --- |
| `task.state = pending` | The matched row exists and is not yet marked done. |
| `outcome = ended` | The task record is done. Check the actual result before treating this as success. |
| `outcome = usage_paused` | The current task is pending a decision in Skydive. The reservation stays active. |
| `outcome = paused` | Skydive recorded an interruption. The stopped tests had this reason even though the state was done. |
| `outcome = idle` | The server used the original UI observation. |
| `task.newer_task = true` | Another task appeared after this one. The preview withholds overlay attribution when this is detected. |

This is correlation, not an official request receipt. Concurrent identical requests could be indistinguishable. The preview shares the [same exclusive access](README.md#one-caller-at-a-time) as the native and standard builds. Text is still sent with Accessibility, cancellation still uses the Stop control, and reading Skydive's reply still requires OCR or an explicitly requested image.

## What the investigation established

- ChatGPT's installed companion integration handles launch, settings, activity and stopping. Its open action takes launcher placement information. No supported general prompt or response channel was found in the inspected code, [Skydive documentation](https://learn.chatgpt.com/docs/features/skydive), or [desktop deep links](https://learn.chatgpt.com/docs/reference/commands#deep-links). No connection credentials were collected or replayed.
- The bundled Sky client imported from an independent Node process, but a read-only app listing required the trusted Node REPL runtime. This API exposes individual desktop actions. It did not provide a Skydive delegation interface.
- In this build, task metadata contains the typed request, ID, lifecycle times, state and reason. The earlier click-test records had no answer in their title or reason. History payloads are encrypted. The preview does not query history or attempt decryption.
- OpenAI's [computer-use API](https://developers.openai.com/api/docs/guides/tools-computer-use) could support a different agent and desktop driver. It would not operate this Skydive session.

## Verification and limitations

The read-only investigation matched two earlier click tests with identical prompts to distinct IDs and recognized a paused test. Simulated records cover pending, completion, cancellation, concurrency, bad schema, ambiguous matches, fallback and a missed acknowledgment. Live verification on this Mac matched a fresh pending task through completion and recognized the random MAPLE text reply. A separate test clicked Verify connection in a temporary macOS window and matched the returned numeric code against the button handler. A one-second timeout left the test task running, then Stop returned Skydive to idle and the matching row recorded paused. An explicit success reason now allows reply comparison. The reader selects a light or dark background according to the overlay pixels, and a resting text composer can regain focus through a normal app reopen.

Rebuild with `npm ci --ignore-scripts` and `npm run build:preview`. Run `npm test` for the offline suite. The preview expects recent Node with built-in SQLite support, such as the ChatGPT-bundled Node 24 tested here. To check the handshake without sending an instruction, run `JUMPMASTER_TEST_COMMAND="$PWD/dist/preview/jumpmaster-mcp" npm run smoke`.
