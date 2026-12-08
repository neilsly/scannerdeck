# ScannerDeck

A native macOS (SwiftUI) manager for the **Uniden SDS100**, covering the core of what
ProScan and BCDx36HP Sentinel do.

## Features

| Area | What it does |
| --- | --- |
| **Live Control** | Connects over USB serial and shows live status: list, system, department, channel, frequency, TGID, unit ID, site, signal, RSSI and HOLD/ATT/REC/P25 flags. It also has a virtual front panel (System/Dept/Channel, Menu, Func, Avoid, Replay, knob, keypad; ⌥-click for a long press) and volume/squelch sliders. |
| **Hit Log** | Records each transmission (start time, duration, system, department, channel, frequency/TGID, unit ID, site). Searchable, exports to CSV. |
| **Site Activity** | Records every trunked call while connected (saved across launches) and summarises each talkgroup heard on a site: calls, airtime, time of day, and Regular / Visiting. It matches talkgroups to RadioReference for names and encryption, and adds new ones to favorites in one click. Run the scanner in ID Search for the best results. |
| **Program My Area** | ZIP code → trunked system → nearest site → suggested talkgroups (by county, coverage area, statewide/interop and service type) → program. Writes control channels only and never adds fully encrypted talkgroups. |
| **Console** | Sends any remote command (`MDL`, `VER`, `GSI`, `KEY,M,P`, …) and shows the responses. |
| **Favorites (SD Card)** | Opens `BCDx36HP/favorites_lists` on the card (scanner in Mass Storage mode or a card reader). Browse and edit lists → systems → sites/departments → channels/talkgroups: name, avoid, frequency, modulation, tone/NAC, TGID, audio type, service type. Add and delete lists, systems, departments, sites and channels. An "Advanced" editor exposes every raw column. |
| **Web Access** | Optional built-in web server: use Live Control (status, keypad, volume/squelch), the Hit Log, Site Activity with clip playback, Discovery import, the Console and a read-only Favorites view from a browser on this Mac or a phone on your network. Off by default. |
| **RadioReference** | Browse by state/county or ZIP code, tick conventional subcategories and trunked systems, and import them into a new or existing favorites list. Sites, frequencies, talkgroup categories and talkgroups come across, and encrypted talkgroups can be skipped. |

Every save first copies the whole `favorites_lists` folder to
`~/Library/Application Support/ScannerDeck/Backups/<timestamp>/` (toolbar → Backups).

## Build & run

Requires macOS 14+ and Xcode / Swift 5.10+.

```sh
swift run ScannerDeck            # run from source
swift test                       # unit tests
./scripts/build-app.sh           # produces build/ScannerDeck.app
swift build -c release --product scannerdeck-mcp   # MCP server for AI tools (docs/MCP.md)
```

Or download the signed, notarized app (Apple Silicon and Intel) from
[Releases](https://github.com/neilsly/scannerdeck/releases).

### Releasing (maintainers)

`scripts/release.sh` builds a universal app, signs it with Developer ID and the hardened
runtime, notarizes and staples it, and attaches the zip to the GitHub release `v<version>`.
One-time setup:

1. In Xcode → Settings → Accounts → Manage Certificates, add a **Developer ID Application**
   certificate. Or create one at developer.apple.com → Certificates.
2. Create an app-specific password at account.apple.com, then save notary credentials:
   `xcrun notarytool store-credentials scannerdeck --apple-id <apple-id> --team-id <team-id>`

Bump `CFBundleShortVersionString` in `scripts/build-app.sh`, tag `v<version>`, push the
tag, and run `./scripts/release.sh`.

## Using it with the SDS100

When you plug in USB, the scanner asks which mode to use:

* **Serial Port**: for Live Control, Hit Log and Console. The port appears as `/dev/cu.usbmodem…`. No driver is needed.
* **Mass Storage**: for Favorites. The card mounts and ScannerDeck finds it automatically.

The scanner can only be in one mode at a time, so program the card first and then switch to serial.

### RadioReference

The RadioReference screens, Program My Area and the talkgroup names in Site Activity all
use the RadioReference Web Service (SOAP API). ScannerDeck does **not** ship with an API
key, so you need your own credentials:

1. **A RadioReference account** with a **Premium Subscription**. The Web Service only
   answers for premium accounts. Subscribe at <https://www.radioreference.com/premium/>.
2. **A Web Service application key (app key).** It's free. Sign in, then request one at
   <https://www.radioreference.com/account/api> (My Account → Web Service API). Describe it
   as a personal, non-commercial app for programming your own scanner. The key is usually
   issued within a day or two.
3. In ScannerDeck, open **ScannerDeck → Settings** (⌘,) and enter your RadioReference
   **username**, **password** and **app key**, then click Save.

The credentials are saved only in your macOS Keychain (service `ScannerDeck.RadioReference`).
They are never written to the project, to the SD card or to any file. The app key is
personal: RadioReference's terms don't let you share it or build it into an app you give to
others, so don't commit it.

The live API tests are skipped unless you provide credentials yourself:

```sh
RR_CREDENTIALS='{"username":"…","password":"…","appKey":"…"}' swift test --filter RRLive
```

### Web Access

Open **ScannerDeck → Settings → Web Access** and turn on **Enable Web Access**.

* **This Mac only** (default) listens on `http://127.0.0.1:8642/` and needs no code.
* **Devices on my network** listens on every interface and requires an access code. Settings
  shows a link with the code built in (`http://<your-mac>.local:8642/?code=…`), a QR code for
  phones, and the same link by IP address for devices that don't resolve `.local` names
  (some Android phones). Opening the link signs the browser in with a cookie and removes the
  code from the address bar. **New Code** signs every browser out. From scripts, send
  `Authorization: Bearer <code>`.
* The first time it listens on the network, macOS may ask whether ScannerDeck may accept
  incoming connections: choose **Allow**. "Block all incoming connections" in the firewall
  settings stops it from working.
* It is plain **HTTP**: the code and everything else travel unencrypted, and anyone with the
  code can control the scanner (including the Console). Only use network mode on a network you trust.
* While Web Access is on, closing the main window keeps ScannerDeck running (click the Dock
  icon to bring the window back). The Mac must stay awake; idle sleep stops the server.
* Clips play in the browser once a Discovery run has been imported (they're copied off the card).

The web UI lives in `WebUI/`. After editing it, run `scripts/embed-web.sh` to regenerate
`Sources/ScannerDeck/Web/WebAssets+Generated.swift` (`build-app.sh` does this for you), or run
`SCANNERDECK_WEB_DIR=$PWD/WebUI swift run ScannerDeck` to serve the files straight from disk.
The JSON API is described in `docs/WEB_PLAN.md`.

## Format notes / caveats

* Favorites files are parsed column-preserving: anything ScannerDeck doesn't model is written back unchanged, and loading then saving an untouched file is byte-identical.
* **New records** (added by hand or imported) copy the settings columns from an existing record of the same type on your card. A card already programmed by Sentinel therefore gives the best results. With no example to copy, built-in defaults are used. Check new systems on the scanner the first time, and restore from Backups if something looks wrong.
* The app doesn't update the HomePatrol master database (`HPDB`) or firmware. Use Sentinel for those, or the scanner's own update process.
* The SDS100 does not stream audio over USB, so there is no audio recording, unlike ProScan with an SDS200.

## Layout

```
Sources/ScannerKit/      Protocol, favorites format and RadioReference (no UI; unit-tested)
  Serial/                POSIX serial port
  Scanner/               Remote command framing, GSI/PSI status parsing, key commands
  Favorites/             .hpe / f_list.cfg parsing, tree model, record builder, backups
  RadioReference/        SOAP client, API calls, RR → SDS100 value mapping
  Web/                   HTTP server (Network.framework), parser, router, SSE, access rules, WAV headers
Sources/ScannerDeck/     SwiftUI app (stores + views)
  Web/                   Web Access: server controller, JSON API handlers, DTOs, SSE event hub, embedded assets
Sources/ScannerDeckMCP/  MCP server logic (JSON-RPC, tools) over the web API (docs/MCP.md)
Sources/scannerdeck-mcp/ The stdio MCP server executable
WebUI/                   Browser UI (HTML/CSS/JS), embedded by scripts/embed-web.sh
Tests/ScannerKitTests/
Tests/ScannerDeckMCPTests/
```
