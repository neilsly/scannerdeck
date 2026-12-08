# ScannerDeck MCP server

`scannerdeck-mcp` is a small [Model Context Protocol](https://modelcontextprotocol.io) server that
lets AI tools (Claude Code, Claude Desktop and other MCP clients) use the SDS100 through the
running ScannerDeck app: what's on the scanner now, recent hits, Site Activity statistics,
favorites, audio status, recorded clips and the serial console.

```
AI client ──stdio (JSON-RPC 2.0, one message per line)──▶ scannerdeck-mcp ──HTTP──▶ ScannerDeck (Web Access API, 127.0.0.1)
```

* It's a separate command-line program in this package (`Sources/scannerdeck-mcp`, logic in
  `Sources/ScannerDeckMCP`). The client starts it; it lives as long as the client session.
* It never talks to the scanner itself. Everything goes through the app's authenticated web API
  (see `Sources/ScannerDeck/Web/WebAPI*.swift`), so the app must be running with **Web Access on**
  (ScannerDeck ▸ Settings ▸ Web Access). If it isn't, every tool returns a clear error saying so.
* **Read-only by default.** Tools that change the scanner are only offered when the server is
  started with `SCANNERDECK_MCP_ALLOW_CONTROL=1`.
* No dependencies beyond this package; the MCP protocol is implemented by hand
  (`initialize`, `ping`, `tools/list`, `tools/call`; protocol versions 2025-11-25 back to 2024-11-05).

## Build

```sh
cd ~/code/scanner
swift build -c release --product scannerdeck-mcp
# → .build/release/scannerdeck-mcp
```

Rebuild after pulling changes; clients pick up the new binary the next time they start it.

## Register it

### Claude Code

Available in every project (user scope):

```sh
claude mcp add --scope user scannerdeck -- ~/code/scanner/.build/release/scannerdeck-mcp
```

With the control tools enabled (keys, volume, squelch, ID Search):

```sh
claude mcp add --scope user scannerdeck -e SCANNERDECK_MCP_ALLOW_CONTROL=1 -- ~/code/scanner/.build/release/scannerdeck-mcp
```

Check it with `claude mcp list` (or `/mcp` inside Claude Code). Remove it with
`claude mcp remove --scope user scannerdeck`.

### Claude Desktop

Edit `~/Library/Application Support/Claude/claude_desktop_config.json` (Claude ▸ Settings ▸
Developer ▸ Edit Config) and add the server under `mcpServers`. Claude Desktop needs an absolute
path; `echo ~/code/scanner/.build/release/scannerdeck-mcp` prints yours.

```json
{
  "mcpServers": {
    "scannerdeck": {
      "command": "/Users/<you>/code/scanner/.build/release/scannerdeck-mcp",
      "args": [],
      "env": {}
    }
  }
}
```

Add `"SCANNERDECK_MCP_ALLOW_CONTROL": "1"` to `env` to enable the control tools. Restart Claude
Desktop afterwards.

### Other clients

Any MCP client that can launch a stdio server works: the command is the binary, with no
arguments. `scannerdeck-mcp --help` lists the environment variables.

## Configuration

Nothing is needed when the app runs on the same Mac: the server reads the app's own settings
(`defaults read local.scannerdeck` keys `web.port` and `web.accessCode`) on every request, so a new
access code or port takes effect without restarting anything.

| Variable | Default | Meaning |
|---|---|---|
| `SCANNERDECK_URL` | `http://127.0.0.1:<web.port>` (8888) | Where the app's web API is. |
| `SCANNERDECK_TOKEN` | the app's `web.accessCode` | Access code, sent as `Authorization: Bearer …`. Not needed in "This Mac only" scope. |
| `SCANNERDECK_CLIPS_DIR` | `~/Library/Application Support/ScannerDeck/clips` | Where recorded clips are, for local file paths. |
| `SCANNERDECK_MCP_ALLOW_CONTROL` | off | `1` offers the control tools. |

The access code is never included in tool output. Diagnostics go to stderr; stdout carries only
protocol messages.

## Tools

All outputs are compact JSON (empty fields left out, lists limited with a `matched`/`returned`
count and a note when there's more). Times are local with a UTC offset, e.g.
`2026-12-07T23:51:30-05:00`. Time filters accept ISO 8601, a date, or a duration back from now
(`15m`, `2h`, `3d`, `1w`).

| Tool | What it returns |
|---|---|
| `get_scanner_status` | Connection, mode, favorites list, system, site, department, channel (with `nameFromRR`), TGID, unit, frequency, signal/RSSI, volume, squelch, hold, on-call, ID Search when the display shows it, menu, app error. Optional raw display text. |
| `search_hits` | Recent hits from the app's in-memory hit log (up to 5000), newest first. Filters: text, system, site, talkgroup, unit, since/until, minimum duration, only with clip. Includes `nameFromRR`, `clipId`, `clipURL`, optionally the clip's local path. Default 20, max 200. |
| `get_activity_overview` | Site Activity: systems (with RadioReference id), sites, call counts, logging start. |
| `get_talkgroup_activity` | Per-talkgroup stats for a system/site: name, category, calls, airtime, first/last heard, days, units, busiest hours, pattern, encryption, clip count, in favorites. Sort, filter, optional hour-of-day counts. Partial system/site names work. |
| `list_clips` | Recorded WAV clips for a talkgroup, newest first, with local file paths. |
| `get_clip` | One clip by id: local path, size, duration, audio format, folder. |
| `list_favorites` | Favorites lists and their systems (ids and counts). |
| `get_favorites_system` | A favorites system's departments and channels/talkgroups (filterable), optionally its sites. |
| `get_audio_status` | Audio input: device, capturing, level, call recording, listeners, permission, error. |
| `tail_console` | Last serial console lines (`seq HH:mm:ss [direction] text`), with `after_seq` for incremental reads. |

Control tools (only with `SCANNERDECK_MCP_ALLOW_CONTROL=1`; their descriptions start with
"CONTROL TOOL" and tell the model to act only on the user's request):

| Tool | What it does |
|---|---|
| `press_key` | Presses a keypad key or turns/pushes the knob (`long` for a long press). |
| `set_volume` / `set_squelch` | Sets the level (clamped to the scanner's range, usually 0-15). |
| `set_id_search` | Turns ID Search on or off for the trunked system being scanned. |

The app's other write actions (connect/disconnect, USB mode switch, Discovery import, clearing
the hit log, raw console commands) are deliberately not exposed.

## Trying it by hand

```sh
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"test","version":"0"}}}' \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"get_scanner_status","arguments":{}}}' \
  | .build/release/scannerdeck-mcp
```

Replies can arrive out of order (requests are handled concurrently); match them by `id`.

Without the real app, use the development mock (it accepts `Authorization: Bearer testcode`):

```sh
MOCK_LAN=1 PORT=8651 node WebUI/dev/mock-server.js &
SCANNERDECK_URL=http://127.0.0.1:8651 SCANNERDECK_TOKEN=testcode .build/release/scannerdeck-mcp
```

Unit tests: `swift test --filter ScannerDeckMCPTests` (JSON-RPC handling and every tool against a
mocked HTTP layer).
