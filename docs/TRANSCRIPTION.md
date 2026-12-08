# Transcription

ScannerDeck transcribes each recorded call on this Mac. The transcript is stored next to the clip, shown in the Hit Log (app and web), and searchable. A later, optional step could send the transcript text to the Claude API for cleanup and summaries. That step is designed below but not built.

## Engine choice

The test machine was an Apple M4 running macOS 27.2. The test set was 11 hand-picked plus 60 random real `LIVE_*.wav` clips: 16 kHz mono, Kent County / MPSCS P25 traffic. Each engine ran from a throwaway CLI outside the app.

| Engine | Works from a background shell / app? | Speed (M4) | Quality on these clips | Cost to ship |
|---|---|---|---|---|
| **SpeechAnalyzer + SpeechTranscriber** (macOS 26+) | Yes. No TCC prompt, no authorization, works without an Info.plist usage string | ~100× real time (60 clips, 690 s of audio, in 6.8 s; ~0.1 s per clip) | Rough but useful: gets the gist, keeps unit numbers ("1353", "10 4") | None: system framework; the en-US model is system-managed (already installed here) |
| SpeechAnalyzer + DictationTranscriber | Yes | ~30× | Better punctuation, sometimes better words ("sepsis"), but **drops unit numbers** and returns nothing on more clips | None |
| SFSpeechRecognizer, `requiresOnDeviceRecognition` | **No.** Needs Speech Recognition authorization (TCC). A background shell can't get it (status stayed `notDetermined`), and it also fails with "Siri and Dictation are disabled" (kLSRErrorDomain 201) | (not measurable) | (not measurable) | Permission prompt; depends on the Siri/Dictation setting |
| whisper.cpp `small.en` (comparison only) | Yes | ~20× (0.5 s per clip on Metal) | Similar to slightly better on words ("I assume you're clear from the last call", "Copy"), but **makes up text on silence** ("you", "[BLANK_AUDIO]") and garbles numbers ("Town 4" for "10 4") | C++ dependency plus a 488 MB model download, bundled and kept up to date by us |

**Chosen engine: SpeechTranscriber.** It needs no dependency, no download, and no permission prompt. It is fast enough to keep up many times over (about 21 h of clips a day takes about 12 min of engine time), keeps the numbers that matter on radio, and returns empty text for tones and data bursts rather than inventing words. Whisper's quality advantage was small on these clips and is not worth a 0.5 GB model plus a native build. The `engine` field in each sidecar leaves room to add Whisper later as an option.

**Contextual hints:** `AnalysisContext.contextualStrings` was given talkgroup, agency, street and 10-code vocabulary. It made no difference to SpeechTranscriber or DictationTranscriber output, so the app doesn't pass any. DictationTranscriber can take a custom language model (`SFCustomLanguageModelData`). That could teach it local street names and 10-codes, but it drops numbers, so it isn't used. This is the most promising quality lever if one is wanted later.

### Example transcripts (SpeechTranscriber, real clips)

| Talkgroup | Transcript |
|---|---|
| Kent Fire (dispatch) | "Engine 3 med 0 district 7 at 237 Jefferson Avenue southeast, unit grand rapid, silver line. Respond on channel one." |
| Ottawa Fire South | "Federal Holland Township Party 2 medical at 327-812th Avenue, 43 year old female lift only will be in the front yard upgrading due to weather central square 1444." |
| Montcalm EMS | "It was just released from the hospital for steps, other issues. Talk to him today, he's extremely confused. I'll be very shaky. Nobody's there with them now central square temporary." ("steps" was "sepsis") |
| Ionia PD | "Your door to file a police report on an accident. 1350" |
| Kent Fire East | "Dispatch little and you want unseen. 10 4." (largely wrong) |
| Rockford Ambulance | "Cavi." (was "Copy") |

About a third of clips come back empty: tones, encrypted or data traffic, or hang time with no voice. About a third are good, and the rest are partly garbled. Use transcripts to search and skim, not as a record.

## Permissions

* **SpeechTranscriber needed nothing.** It ran from an unbundled CLI with no Info.plist and Speech Recognition authorization `notDetermined`, with no prompt.
* `scripts/build-app.sh` still adds `NSSpeechRecognitionUsageDescription`, in case a future macOS starts asking. A missing key makes TCC kill the app on access. The app never calls `SFSpeechRecognizer.requestAuthorization`.
* **After rebuilding:** nothing to allow. If the en-US model is missing (e.g. on another Mac), Settings ▸ Transcription shows "Downloading the speech model… n%". The download is system-managed through `AssetInventory`.

## How it works in the app

* `ScannerKit/Transcription/ClipTranscript.swift`: the sidecar format. `LIVE_….wav` gets `LIVE_….json` with `text`, `segments[{start,end,text,confidence}]`, `confidence`, `engine`, `locale`, `createdAt`, `audioDuration`, `processingSeconds`, and optional `error`. An empty `text` means "no speech", so the clip is never retried. `TranscriptScan` finds clips without sidecars, newest first, and skips files modified in the last minute.
* `ScannerKit/Transcription/TranscriptionQueue.swift`: live clips run before backfill, newest first in each, and each clip is queued once.
* `ScannerKit/Transcription/TextSearch.swift`: the Hit Log filter matches transcript text and ignores case and punctuation ("10-4" finds "10 4"). `hitMatches` in `WebUI/app.js` uses the same rules.
* `ScannerDeck/Stores/SpeechEngine.swift`: `AppleSpeechEngine`, an actor around SpeechAnalyzer at `.utility` priority with `modelRetention: .lingering`.
* `ScannerDeck/Stores/TranscriptionStore.swift`: one worker task, one clip at a time, never on the audio thread. Each finished clip comes in through `AudioStore.onClipFinished`. Backfill runs over the clip folder, newest first, with a 300 ms pause per clip (about 6,500 clips in under an hour). Each transcript is written to its sidecar, then `ScannerController.attachTranscript` sets `HitRecord.transcript`.
* Results show up in the following places:
  * The Hit Log has a Transcript column, and its filter searches transcripts.
  * The Clips window has a Transcript column.
  * Web: `HitDTO.transcript`, shown under the channel name, searched by `/api/hits?q=` and by live updates.
  * The hits CSV has a `transcript` column.
  * Settings ▸ Transcription has the on/off and backfill toggles, plus status such as "412 transcribed (130 with no speech), 3 queued".
* **Clip retention** must delete `<clip>.json` along with `<clip>.wav` (use `ClipTranscript.sidecarURL(for:)`). The worker skips queued clips that have disappeared.

## Optional Claude step (design only, not built)

The Claude API takes text, not audio. So the on-device transcript is the input, and Claude can only clean it up, summarize it, or pull out structure.

### What it would do

1. **Cleanup (per call):** fix obvious mishearings using the talkgroup name, agency and a local vocabulary, e.g. "steps" → "sepsis", "Cavi" → "Copy". It also expands 10-codes and splits speakers (dispatch vs unit). The result is stored as `cleaned` in the same sidecar; the raw `text` stays.
2. **Digest (per window, e.g. hourly):** all transcripts in the window, one line each (`time | talkgroup | unit | text`), with output "what happened this hour", grouped by agency.
3. **Incident extraction:** returns `{type, address, units[], priority, firstHeard, lastHeard, clips[]}` with structured outputs (`output_config.format` with a JSON schema). It links related calls across talkgroups, e.g. a dispatch on Fire East and the ambulance on AMR.

### Request shape (raw HTTPS; Swift has no official SDK)

```
POST https://api.anthropic.com/v1/messages
x-api-key: <key from Keychain>
anthropic-version: 2026-10-21
content-type: application/json

{
  "model": "claude-opus-5-5",                // user setting
  "max_tokens": 4000,
  "output_config": { "effort": "low",          // Opus 5.5 can't disable thinking; low keeps it cheap
                     "format": { "type": "json_schema", "schema": { ... } } },
  "system": [{ "type": "text", "text": "<role, 10-code table, Kent County streets/agencies, talkgroup names>",
               "cache_control": { "type": "ephemeral" } }],
  "messages": [{ "role": "user", "content": "<transcript lines>" }]
}
```

* `URLSession` plus `Codable` DTOs live in ScannerKit as pure request builders and response parsers, with unit tests. The key goes in the Keychain, like the RadioReference login.
* **Prompt caching:** the system prompt (vocabulary and code tables, ~2,000 tokens) stays the same across calls. Keep it first and byte-identical (no timestamps in it), so each call pays the cache-read rate for it.
* Before reading content, check `stop_reason`: `refusal` means skip and log; `max_tokens` means retry once with more.
* For `claude-opus-5-5`, send the server-side fallback beta (`anthropic-beta: server-side-fallback-2026-07-01`, `"fallbacks": "default"`), so a refused request falls back rather than failing.
* Retry 429 and 5xx with backoff. Never retry 400.
* Digests aren't urgent, so they can use the **Message Batches API** (`/v1/messages/batches`) at 50% of the price.
* **Settings** (all off by default):
  * Enable, API key, and model (`claude-opus-5-5` default; `claude-sonnet-5-5`, `claude-haiku-5-5`).
  * Which features: cleanup, digests, incidents.
  * Which talkgroups (default: none; pick from the hit list).
  * **Monthly spend cap.**
* **Spend cap:** after every response, cost = `usage.input_tokens × in + usage.cache_read_input_tokens × cache-read + usage.cache_creation_input_tokens × 1.25 × in + usage.output_tokens × out` (per-model table). Add it to a month-to-date total kept in UserDefaults and keyed by `yyyy-MM`. Before each request, estimate its worst case (input tokens + `max_tokens` × out). If that would pass the cap, skip and show "Paused: monthly cap reached ($X of $Y)". Show month-to-date spend in Settings.
* **Privacy:** only transcript text and talkgroup names are sent; audio never leaves the Mac. Say so next to the toggle.

### Call volume (measured from the clips folder)

* Dec 7, 2026, a full day: **5,858 clips** (~245/hour, 170–310 depending on the hour). The clips folder holds 6,455 clips (2.7 GB) recorded since Dec 6 18:00.
* About 65% of clips contain speech, so about **3,800 transcripts a day** (~160 an hour).
* Transcripts average 12 words (~61 characters, ~15 tokens). One line with time, talkgroup and unit is ~40 tokens.

### Cost estimate

Prices are per 1M tokens: `claude-opus-5-5` $4 in / $20 out (cache read $0.20), `claude-sonnet-5-5` $2 / $10 (cache read $0.10), `claude-haiku-5-5` $0.10 / $0.50. The output figures include some thinking tokens at effort `low`.

**Per-call cleanup** of every transcript: ~2,000 cached system tokens + ~100 new input tokens + ~150 output tokens per call, 3,800 calls a day.

| Model | Per call | Per day | Per month |
|---|---|---|---|
| claude-opus-5-5 | ~$0.0038 | ~$14 | **~$430** |
| claude-sonnet-5-5 | ~$0.0019 | ~$7 | ~$215 |
| claude-haiku-5-5 | ~$0.0003 | ~$1.10 | ~$33 |

**Hourly digest plus incidents** of all traffic: ~8,500 input tokens (2,000 system + 160 lines × 40) + ~3,000 output tokens per hour, 24 calls a day.

| Model | Per call | Per day | Per month | With Batch API (−50%) |
|---|---|---|---|---|
| claude-opus-5-5 | ~$0.094 | ~$2.30 | **~$68** | ~$34 |
| claude-sonnet-5-5 | ~$0.047 | ~$1.15 | ~$34 | ~$17 |
| claude-haiku-5-5 | ~$0.0024 | ~$0.06 | ~$2 | ~$1 |

**Recommendation for the ~$80/month of credits:**

* Start with Opus 5.5 hourly digests plus incident extraction, through the Batch API: ~$34/month at today's volume.
* Leave per-call cleanup off, or limit it to a few talkgroups the user picks. With Opus, cleanup of every call would cost about 5× the budget.
* Make the default cap **$60/month**, which leaves room for volume spikes and on-demand "summarize this hour" requests (~$0.10 each).
* Lowering effort or switching the model setting to Sonnet 5.5 roughly halves these costs. Check the real cost against `usage` for the first few days before raising the cap.
