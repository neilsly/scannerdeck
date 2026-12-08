# Program From What I Heard

RadioReference lists talkgroups for a whole system, not for each site, so programming a
statewide system like MPSCS from RR means guessing which talkgroups show up on your site.
This flow replaces the guess with evidence: leave the scanner in **ID Search** for a few days
(it stops on every active talkgroup, not just favorites, and ScannerDeck logs each call), then
program favorites from what was actually heard.

## Using it

1. **Site Activity** → pick the system and site → **Program From What I Heard…** (toolbar or
   the button next to Clear History).
2. **Choose.** Every talkgroup heard in the window (default: last 7 days; 24 h / 3 / 14 / 30
   days / all history) is listed with its RadioReference alpha tag, description and category,
   calls, airtime, days heard, last heard, encryption and whether it's already in favorites.
   The suggested ones are ticked; the **Why** badge (hover for the reason) says why each one is
   or isn't suggested. Tick/untick, and edit any name. The rules can be changed at the top;
   changing a rule re-applies the suggestions (Use Suggestions does the same by hand).
   Departments: by RadioReference category (default), or all in one department you name.
   Into: a favorites list (the one that already has this system is pre-selected) or a new list.
3. **Preview.** Shows each department (new or existing, editable name), the talkgroups that go
   into it, their service type, which picks are skipped because the system already has them,
   and where the system's sites come from if the list doesn't have the system yet.
4. **Add to Favorites** merges into ScannerDeck's in-memory copy of the card (nothing written
   yet), then **Save to Card Now** (or Favorites ▸ Save to Card) writes it. Then turn ID Search
   off on the scanner so it scans favorites only.

Planning works without the card; programming needs the SD card loaded in Favorites (scanner in
USB Mass Storage mode, or a card reader).

## Suggestion rules (defaults)

Applied in this order; the first that matches decides:

| Verdict | Rule | Why |
|---|---|---|
| In favorites | TGID already in this system in any loaded list (TGIDs compared as numbers: `03152` = `3152`) | No duplicates. |
| Encrypted | RadioReference encryption 2 (fully encrypted) | The SDS100 can't decode it. Never addable. |
| Heard encrypted | The scanner reported every call it heard as encrypted | Same; catches talkgroups RR doesn't list or flag. Never addable. |
| Partly encrypted | RR encryption 1, only when "Partly encrypted" is off (default on) | They were heard, and some calls are in the clear. |
| Not on RR | No RadioReference entry, unless "Not on RadioReference" is on (default off) | No name, category or encryption info; tick by hand to add as `TGID n` in "Not on RadioReference". |
| **Regular** ✓ | Heard on **2+ different days** | Regular traffic on this site. |
| Quiet | Fewer than 10 calls (and fewer than 2 days) | One-offs. |
| Visiting | 10+ calls but all in one ≤3 h burst while the log covers 2+ days, unless "One-burst visitors" is on | Typically units from another area at one incident. |
| **Busy** ✓ | **10+ calls** on one day, not one burst | Active, just not seen on two days yet. |

Days are local calendar days. Names never come from the log (before RR naming was added, ID
Search hits were logged as `TGID:11801` / `Unknown`): the channel name is the RR alpha tag
(else description, else `TGID n`), the department is the RR category, and the service type
comes from RR tags when the full RR catalog is loaded (the sheet loads it if you have RR
credentials), else it's guessed from the RR words (fire/EMS/law, dispatch vs tac…, else Other).

## How it writes

* Pure planning lives in ScannerKit (`HeardPlanner`, tested in `HeardPlannerTests` with a
  trimmed, anonymised copy of a real MPSCS / Kent County Simulcast log in
  `Tests/Fixtures/heard`).
* Writing uses the existing favorites pipeline: `HeardPlanner.makeImport` → `HPEBuilder.build`
  → `FavoritesStore.importSystems` → `FavSystem.merge` (the Program My Area path). Departments
  are matched by exact name; TGIDs already in the target system are removed before the merge.
* If the target list already has the system, only departments/talkgroups are added: its sites
  and system settings are untouched. If it doesn't (e.g. a new list), the system is created
  with the trunk-record layout of your existing favorites and the heard site copied (with new
  ids) from another list that has the system; failing that, the RR site with the same name
  (control channels only). With neither, programming is blocked.
* Fully encrypted talkgroups are never written (not even as Avoid).
* Save to Card is `FavoritesStore.save()`: backs up `favorites_lists` to
  `~/Library/Application Support/ScannerDeck/Backups/<time>/` and writes atomically.

## Web

`GET /api/activity/program-plan?system=…&site=…&days=7` returns the plan read-only (every
talkgroup with verdict, explanation, counts and suggested names/departments). Optional:
`minDays`, `minCalls`, `partlyEncrypted`, `unlisted`, `visiting` (1/0); `days=0` = all
history; omit `site` for all sites.

Follow-up: a web UI page for the plan, and programming from the web (needs a safe way to edit
the card remotely while the scanner is in Mass Storage mode).
