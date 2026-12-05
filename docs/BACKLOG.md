# ScannerDeck Feature Backlog

Priorities: **A** = next up · **B** = important · **C** = nice to have

| # | Feature | Priority | Status |
|---|---------|----------|--------|
| 4 | [Import the scanner's own Discovery logs from the SD card](#4-import-the-scanners-own-discovery-logs-from-the-sd-card) | A | Done (needs check in the app) |
| 3 | [Bug: RR talkgroup picker — encryption filter and sort order (MPSCS)](#3-bug-rr-talkgroup-picker--encryption-filter-and-sort-order-mpscs) | A | Done (`enc` confirmed live; UI check left) |
| 2 | [Site-first trunked programming](#2-site-first-trunked-programming) | A | Done (needs live check) |
| 1 | [Site activity discovery (ID Search logging)](#1-site-activity-discovery-id-search-logging) | B | Done, except auto ID Search |

---

## 1. Site activity discovery (ID Search logging)

**Priority:** B · **Status:** Done, except switching ID Search on automatically

**Resolution (2026-12-03):** New sidebar screen **Scanner → Site Activity** (`ActivityView`, `ActivityStore`). The analysis is in `ScannerKit/Activity/Activity.swift` and is unit-tested (`ActivityTests`).
- **Recording:** every finished trunked call (TGID, system, site, start/end, unit ID, name, frequency) is appended to `~/Library/Application Support/ScannerDeck/activity.jsonl`. History survives relaunches and switching between serial and SD-card mode. A toolbar toggle turns recording on or off (on by default). *Clear History* clears one site or a whole system.
- **ID Search fixes:** the hit logger used to ignore calls without a channel name, which is exactly what ID Search produces for talkgroups not in favorites. These are now logged as `TGID nnnn`. Fixed at the same time: disconnecting dropped the call in progress, because the hit key was cleared before the hit was closed.
- **Per-site summary per talkgroup:** calls, airtime, first and last heard, distinct days, unit IDs, and a 24-hour time-of-day sparkline with the busiest window. Sorted busiest first; every column is sortable.
- **Patterns:** *Regular* = heard on two or more days. *Visiting* = all calls within 3 hours while the site's log covers at least 48 hours. *Learning* = not enough history. *Hide visiting* filter.
- **RadioReference:** match the scanner system to an RR system (from the systems already looked up, or by typing the RR system id). This fills in names, categories and encryption locks. Encrypted talkgroups still show as activity and are labelled. Fully encrypted ones are added as Avoid.
- **Favorites:** a column shows *in favorites* / *New* when the SD card is loaded, plus a *Not in favorites only* filter. **Add to Favorites** puts the selected talkgroups into an existing department, a new *Discovered* department, or departments named after their RR categories, using the normal import/merge path (no duplicates).
- **Start Discovery:** a sheet checks that recording is on and the scanner is connected (it can connect for you) and explains how to turn on ID Search on the SDS100.
- **Not done:** ScannerDeck doesn't switch the system into ID Search itself. The `Trunk` column that holds ID Search / ID Scan is still unconfirmed, so the app doesn't write it. Next step: compare a favorites file from Sentinel with ID Search on and off. The menu path given in the Start sheet is from memory and should be checked on the scanner.

**Problem:** MPSCS has thousands of talkgroups, but a site only carries the talkgroups its affiliated radios are using. RadioReference lists talkgroups per system, not per site, so there's no way to tell from it which talkgroups are actually active on a given site (e.g. Grand Rapids Simulcast). Today the user has to browse categories and guess.

**Idea:** Use the scanner itself as the source of truth. With the system in ID Search mode, every call the scanner reports includes the TGID and site. Log that over hours or days to build a map of what's really active on the user's site.

**What it should do:**
- Record each call heard: TGID, system, site, time, duration, unit ID (when reported).
- Keep a per-site summary for each talkgroup: first and last heard, number of calls, total airtime, and typical times of day.
- Fill in names, categories and encryption status from RadioReference by matching TGIDs to the system's talkgroup list.
- Show which talkgroups heard aren't in the user's favorites yet, and let them add them with one click (to an existing department or a new one). This reuses the current import and merge path.
- Rank talkgroups by activity so the busiest ones are easy to pick for quick keys.
- Flag visiting traffic: talkgroups that are normally not on this site but show up for a short time (e.g. an out-of-area unit roaming in). Tell these apart from regular local traffic.
- Make it easy to start: one action that makes sure the system is in ID Search mode and logging is running, without the user needing to know what ID Search is.

**Notes / open questions:**
- Data source: `GSI`/`PSI` status already gives system, site, TGID and unit ID (today's Hit Log). Logging only works while the scanner is connected over serial.
- History needs to persist across app launches (the Hit Log is currently in memory only).
- Confirm which `Trunk` record column holds the ID Search / ID Scan setting before writing it from the app.
- Encrypted talkgroups still show up as activity even though the audio can't be heard. Show them, and label them as encrypted.

---

## 2. Site-first trunked programming

**Priority:** A · **Status:** Done (needs a live check)

**Resolution (2026-12-03):** New sidebar screen **Programming → Program My Area** (`AreaSetupView`, `AreaSetupStore`). The logic lives in `ScannerKit/RadioReference/AreaPlanner.swift` and is unit-tested (`AreaPlannerTests`).
- **ZIP:** `getZipcodeInfo` then `getCountyInfo`. The last ZIP is remembered. If the county has one trunked system it's chosen automatically; otherwise a picker lists all of them, statewide ones included.
- **Site:** sites are listed nearest first with distances and *Covers you* / *This county* badges. The nearest site whose RR coverage radius includes the ZIP is preselected, else the nearest in the county, else the nearest overall. More than one site can be ticked.
- **Control channels only:** taken from `TrsSiteFreq.use` (`c` primary, `a` alternate; confirmed in the WSDL). If a site has none marked, all its frequencies are kept and the row says so.
- **Suggestions:** categories are suggested when (a) the name contains the county or city, (b) the name looks statewide or interop (`statewide`, `interop`, `mutual aid`), or (c) the category's RR coverage circle (`TalkgroupCat` `lat`/`lon`/`range`, found in the WSDL) includes the ZIP. Each suggested category shows its reason. Suggested categories are listed first, with a *Suggested categories only* filter.
- **Encryption:** fully encrypted talkgroups are never listed or written, and the screen shows how many were left out. *Include partly encrypted talkgroups* is off by default and adds or removes them when toggled. Partly encrypted rows are marked.
- **Service types:** chips (e.g. *Law Dispatch 3/5*) select or deselect every eligible talkgroup of that type. Individual checkboxes and per-category checkboxes also work.
- **Program:** builds one system and goes through the existing `importSystems` merge, so re-running adds to what's there without duplicating (covered by a test).
- **Still to do:** confirm against live MPSCS data that `use` is really populated with `c`/`a` and that category coverage circles give sensible suggestions around Grand Rapids. Also check that a control-channel-only site record works on the SDS100.

**Problem:** Most users keep the scanner in one area and want to hear what's normally active there. Today's import starts from the whole system (e.g. all of MPSCS), so the user has to know which sites matter, which frequencies to program, and which talkgroups are worth having.

**Idea:** A guided flow that starts from where the user listens: **enter a ZIP code → pick a site → pick talkgroups → program.**

**What it should do:**
- **Start with a ZIP code.** Look it up with RadioReference's `getZipcodeInfo`, which returns the location and county. Remember the last ZIP used.
- **Pick a site.** Use the ZIP's location and county to preselect the nearest site that covers it (e.g. Grand Rapids Simulcast). Still list the other sites, nearest first, with distances, so the user can change the choice.
- **Suggest talkgroups for the ZIP's area.** Use the ZIP's county or area to preselect matching RR categories (e.g. the county's agencies), plus statewide and interop groups. The user can then adjust the selection by service type or by individual talkgroup.
- **Program only control channels.** When writing the site, include only its control channel frequencies (primary and alternates), not the voice frequencies. A P25 scanner follows the control channel to the voice grants, so voice frequencies aren't needed.
- **Never program encrypted talkgroups.** Always leave out fully encrypted talkgroups. Don't make this a toggle; they can't be heard.
- **Option for partly encrypted talkgroups.** Add an "Include partly encrypted talkgroups" checkbox (sometimes in the clear; see item #3 for how RR marks this), off by default. When it's on, mark those talkgroups in the list.
- **Select by service type.** Offer service types (Law Dispatch, Fire Dispatch, EMS, Interop, Public Works, etc.) as one-click groups that select every matching talkgroup.
- **Select individual talkgroups.** Allow ticking individual talkgroups, on top of or instead of a service type.
- Write the result into favorites as one system with the selected site and talkgroups, using the existing import and merge path. Re-running the flow should add to what's already there, not duplicate it.

**Notes / open questions:**
- RadioReference has no per-site talkgroup list. Talkgroup suggestions come from the whole system, narrowed by the RR categories that match the ZIP's county or area and by service type. Category names don't follow a standard pattern, so the matching will be a best guess (e.g. category name contains the county or city name). Item #1 can later narrow it further using what was actually heard on the site.
- ZIP to system: work out which trunked systems cover the ZIP's county (`getCountyInfo` lists them). If more than one system covers it, ask the user to pick one, with MPSCS-type statewide systems listed alongside local ones.
- Control channels: confirm the RR site frequency fields that mark control channels (`use` = `c` / `a`) and handle sites where no frequency is marked.
- Service types: use RR's per-talkgroup service tag. Check how it's returned by `getTrsTalkgroups`.

---

## 3. Bug: RR talkgroup picker — encryption filter and sort order (MPSCS)

**Priority:** A · **Status:** Done (needs a live check against MPSCS)

**Resolution (2026-12-03):** Checked against RadioReference's published WSDL (`https://api.radioreference.com/soap2/?wsdl&v=latest`), because no live capture was possible (no RR credentials on the dev machine).
- Confirmed: the `Talkgroup` type has an **`enc`** field (int: 0 none, 1 partial, 2 full; it is not called `tgEnc`) plus `tgSort` and `tgId`. `TalkgroupCat` has `tgSort` and `tgSortBy`. The app read none of these, so nothing was ever flagged as encrypted and nothing was sorted.
- Encryption is now read from `enc`, falling back to `tgMode` (`DE`/`TE` = full, `De`/`Te` = partial) only when `enc` is missing. The picker filter is now *Hide fully encrypted* (default), *Hide all encrypted* or *Show encrypted*. It shows a red lock for full and an open orange lock for partial. Fully encrypted talkgroups are imported as Avoid.
- Categories are sorted by `tgSort`, then name. Talkgroups are sorted by category order, then `tgSort`, then TGID. Picker item ids are now RR's `tgId`, so picks stay attached to the right talkgroup after sorting.
- Also fixed while there: `getMode` takes a `mode` parameter, not `id`. Every mode lookup was failing, so all conventional channels were silently imported as AUTO. `getTrsType` now reads `sTypeDescr`.
- Tests use a WSDL-shaped sample (synthetic). `tgSortBy` (the per-category sort method) isn't used yet. Its values aren't documented in the WSDL.
- **Live check (2026-12-04):** a real `getTrsTalkgroups` response for MPSCS (sid 100, 7,801 talkgroups, 501 categories) confirms `enc` is present with values 0/1/2. Matched against the overnight Discovery run, every talkgroup the scanner logged as ENCRYPTED is `enc=2` in RR, and the one heard both clear and encrypted (1397, I-EVENT33) is `enc=1`.
- **Still to do:** open MPSCS in the app and confirm the locks and order match the RR web page.

**Reported:** In the RadioReference import on MPSCS, the "Hide encrypted" checkbox has no visible effect, and the talkgroup sort order looks wrong.

**Where:** `RRClient.talkgroups` (`Sources/ScannerKit/RadioReference/RRModels.swift`), `RRImporter.trunkCatalog` and `RRMapping.isEncrypted` (`RRMapping.swift`), `TrunkPicker` (`Sources/ScannerDeck/Views/RadioReferenceView.swift`).

**Suspected causes (not yet verified against a live response):**
- Encryption is detected only by looking for an `E` in `tgMode`. RR's SOAP talkgroup record probably has a separate `tgEnc` field (none / partial / full) that should be used instead. If `tgMode` doesn't carry the encryption flag, nothing gets marked as encrypted, so the filter has nothing to hide. That would also explain the lock icons not showing.
- Talkgroups and categories are shown in whatever order the API returns them. Nothing sorts them, and the RR sort fields (`tgSort` and the category sort) aren't used.

**Fix plan:**
1. Capture a raw `getTrsTalkgroups` and `getTrsTalkgroupCats` response for MPSCS and confirm the field names and values.
2. Read the encryption level from the right field, as none, partial or full. This also feeds item #2 (always exclude full; partial is optional).
3. Sort categories and talkgroups the way RadioReference's web page does (its sort fields), falling back to TGID.
4. Add tests with a captured MPSCS sample.

---

## 4. Import the scanner's own Discovery logs from the SD card

**Priority:** A · **Status:** Done (needs a check in the app)

**Resolution (2026-12-04):**
- **Parser:** `ScannerKit/Activity/DiscoveryLog.swift` (`DiscoveryLog`, `DiscoveryRun`). Tested with lines from the real run (`DiscoveryLogTests`). `DISCOVERY_RUN=<run folder> swift test --filter DiscoveryLogTests` also checks a real card: it read 2,201 calls, 110 talkgroups, 25 encrypted, 1 partly encrypted and 494 clips.
- **History:** each Discovery call becomes a `CallRecord` with `source = discovery:<run key>` and `encrypted` set. Both are new optional fields, so old history files still load. A run already in the history isn't offered again; clearing a site's history makes its runs importable again.
- **Airtime:** estimated, because Discovery doesn't log call length. It uses the counted seconds when present, otherwise the talkgroup's median in that run, otherwise 3 s.
- **App:** the card is checked at launch, when it mounts, and when Site Activity opens.
  - New runs show a badge on Site Activity and a banner. Mounting a card with new runs opens Site Activity instead of Favorites.
  - **Import from SD Card** shows each run with its site, time span, calls, clear/encrypted counts, clip count and calls per hour, with Import / Import All. After an import it switches to that system and site.
  - Clips are copied to `~/Library/Application Support/ScannerDeck/clips/<system>/<site>/<tgid>/`. A **Clips** column plays them in order.
- **Encryption:** Site Activity now uses the scanner's own encrypted flag when there's no RadioReference match. **Add to Favorites never adds fully encrypted talkgroups**, and adds partly encrypted ones only when *Include partly encrypted* is ticked (shared with Program My Area). The action bar says how many were skipped.
- **Start Discovery sheet:** rewritten to recommend the scanner's Discovery mode, with buttons to reboot into SD Card mode and to import. Live ID Search logging is kept as the second option.
- **Automatic RadioReference match (fix, 2026-12-04):** Site Activity used to need the RR system picked or its id typed by hand, so imported runs showed no names. It now matches the system by name (`RRSystemMatcher`: exact name, then a shared "(ABBREV)", then a unique containing name). It looks in systems already known, then in the systems for the ZIP saved by Program My Area. The id field only appears when that fails. Verified live: MPSCS (sid 100) resolves 41SPHLSEC1 and the full/partial encryption flags (`RRLiveTests`, runs only with `RR_CREDENTIALS` set).
- **Fixed:** the sidebar's Scanner rows couldn't be selected because `.badge` was applied after `.tag`.
- **Still to check:** the menu path given in the sheet (Menu → Discovery → Trunk Discovery) is from memory. Run numbering and overwriting across several runs, and Conventional runs, are still unknown. Conventional runs are only counted.

**Problem:** Most people won't leave a scanner tethered to a computer for days. Site Activity (#1) only records while the scanner is connected over USB in Serial Port mode.

**Idea:** The SDS100's built-in **Discovery** mode already does the overnight logging on its own, on battery, and writes everything to the SD card. ScannerDeck should read those logs when the card is mounted and turn them into a ranked, named, one-click-importable list. This is the primary way to learn what a site actually carries; live serial logging (#1) becomes the secondary path.

**What it should do:**
- When the card is mounted, find Discovery runs under `BCDx36HP/discovery/` and offer to import any new ones. Remember which runs were already imported so nothing is counted twice.
- Convert each `Detail_T_Log` line to a `CallRecord` (system and site from the run header, TGID, time, unit ID) and add it to the activity history, so everything in #1 works unchanged: Regular/Visiting patterns, RadioReference names and categories, *New* vs *in favorites*, and Add to Favorites.
- Show a run summary straight away: talkgroups heard, clear vs encrypted, calls per hour, busiest first.
- **Never offer fully encrypted talkgroups for import** (consistent with #2). Partly encrypted ones (heard both ways) follow the same *Include partly encrypted* option as #2.
- Play the recorded `.wav` clips for a talkgroup from the list, so the user can hear what it is before adding it.
- Never modify or delete the scanner's files.
- Also offer a button to set up and start a Discovery run? Not possible from the app as far as we know: Discovery is started from the scanner's menu. The app should explain the steps instead.

**Confirmed file format (SDS100 firmware 1.27.00, run `A_RUN0001`, 2026-12-04 01:19–09:07, MPSCS / Kent County Simulcast):**
- Tab-separated, one record per line.
- `BCDx36HP/discvery.cfg` (sic): `TrunkDiscovery`, blank, run letter `A`, `2`, `All`, `On`, record limit `30` (s), favorites/location name `Kent County`, system name, blank, `P25Standard`, blank, site name, `0`, `On`.
- Run folder: `BCDx36HP/discovery/Trunk/A_RUN0001/` (also `discovery/Conventional/` and `discovery/temp/`).
- `summary.log`:
  - First line `RunInfo_T`: latitude, longitude (the scanner's location setting), format `1.0`, then the same fields as `discvery.cfg`, ending with the run letter.
  - `Summary_T_Log` per talkgroup: TGID, mode (`DIGITAL` / `ENCRYPTED`), seconds of audio recorded (capped at the record limit), call count, name (filled in only if the TGID is already in favorites), a flag (meaning unclear: 1 for most busy talkgroups), `0`. **The same TGID can appear twice**, once as DIGITAL and once as ENCRYPTED (partly encrypted talkgroups, e.g. 1397).
- `detail.log`: `Detail_T_Log` per call: `MM/DD/YYYY HH:MM:SS` (local time, no timezone), TGID, mode, seconds recorded for this call (0 once the talkgroup's record limit is used up, so **not** the call length), unit ID (`0` = unknown), blank, blank, `None`, `None`. No site per line; it comes from the run header.
- Audio: `<TGID>_D/SS-MM-HH_DD-MM-YYYY.wav`, clear calls only, until the per-talkgroup record limit is reached.
- This run: 2,200 calls, 110 talkgroups (84 clear, 26 encrypted), 107 of which match MPSCS talkgroups in RadioReference.

**Notes / open questions:**
- Call length isn't logged. Airtime for imported calls can only be estimated (gap to the next call on the same TGID, capped), or shown as unknown.
- Check what a Conventional Discovery run looks like before supporting it.
- Check how multiple runs are numbered (`A_RUN0002`? `B_RUN0001`?) and whether starting a new run overwrites the old one.
- Add trimmed copies of this run's `summary.log` and `detail.log` as test fixtures.
- The run header's location was Midtown Manhattan (the scanner's location setting, not GPS). Don't use it for site matching; use the system and site names.
