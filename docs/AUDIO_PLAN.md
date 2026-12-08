# Live audio: listen in the app, listen on the web, record every call

The SDS100's headphone output feeds a USB audio interface ("CUBILUX HLMS-C4 Line IN",
2 ch, 48 kHz, 16-bit). Measured on the real hardware: noise floor about −60 dBFS RMS
between calls, speech about −13 dBFS RMS with peaks near 0 dBFS at scanner volume 13
(now set to 11). Both channels carry the same mono signal.

## Pieces and owners

### 1. ScannerKit/Audio (pure Swift, no device access, fully unit-tested)

- `AudioLevel`: RMS and peak in dBFS for a `[Float]` block; `AudioLevelMeter` that
  smooths it (fast attack, ~300 ms release) and holds the peak for about 1 s.
- `AudioDownmix` / `AudioResampler`: interleaved or planar Float32 at any rate →
  mono Float32; mono → 16 kHz (`liveRate`) with a simple low-pass and linear or
  windowed-sinc interpolation; Float → Int16 with clamping.
- `WAVWriter`: streaming PCM16 mono WAV writer (header patched on `finish()`), works
  on a `FileHandle` or in memory for tests; output must parse with the existing `WAVInfo`.
- `CallClipRecorder`: state machine fed with
  `append(samples: [Float], at time: Date)` (mono, at `sampleRate`) and
  `callStarted(CallInfo, at:)` / `callEnded(at:)`, where
  `CallInfo { system, site, tgid (digits only), channel, department, unitID, frequency }`.
  - Keeps a pre-roll ring buffer (default 0.5 s) so the first syllable isn't lost
    (scanner status lags the audio a little).
  - After `callEnded` keeps writing for a post-roll (default 0.7 s); if a new call with
    the **same** tgid starts during post-roll it continues the same clip; a different
    tgid closes the clip and starts a new one.
  - Max clip length (default 5 min) then rolls over to a new file; clips shorter than
    `minDuration` (default 0.8 s of call time) are discarded.
  - Writes 16 kHz mono PCM16 (`recordRate`, default 16000) via `WAVWriter`.
  - File path: `<clipsRoot>/<safe system>/<safe site>/<tgid>/LIVE_SS-MM-HH_DD-MM-YYYY.wav`
    (same tree and name shape as Discovery clips so `ActivityStore.rebuildClipIndex` and
    `DiscoveryLog.clipTime` already understand it; local time; add `_2`, `_3` if the file
    exists). `safeName` must match `ActivityStore.safeName` (move it to ScannerKit as a
    public helper and use it from both).
  - Reports finished clips through a callback `(FinishedClip { url, info, start, duration })`.
  - Thread-safe: `append` is called from the audio thread; call events from the main actor.
    Do file I/O off the real-time audio thread (a serial DispatchQueue).
- `LiveAudioHub`: thread-safe fan-out of live audio for listeners (web streams).
  `subscribe() -> LiveAudioSubscription` with an `AsyncStream<Data>` (or callback) of
  PCM16LE mono 16 kHz chunks (~100 ms each); bounded per-subscriber buffer (drop oldest,
  never block the audio thread); `listenerCount`; `publish(_ samples: [Float])`.

### 2. ScannerDeck app (AVFoundation / CoreAudio)

- `AudioStore` (@MainActor ObservableObject), created in the app like the other stores:
  - Lists input devices (CoreAudio), remembers the chosen one by UID in UserDefaults
    (`audio.inputUID`); default: first device whose name contains "Line" (case-insens.),
    else the system default input. Reacts to devices appearing/disappearing.
  - `AVAudioEngine` capture on the chosen device (set `kAudioOutputUnitProperty_CurrentDevice`
    on the input node's audio unit), tap → downmix to mono → feeds the meter, the
    recorder, the `LiveAudioHub` (resampled to 16 kHz), and monitor playback.
  - Monitor ("Listen"): plays the input through the Mac's output with its own volume and
    mute (`audio.listen`, `audio.volume`), independent of the scanner's volume knob.
    Must not create feedback when output and input are the same device; latency low.
  - Recording toggle `audio.record` (default on once audio is set up), uses
    `CallClipRecorder` with `clipsRoot` = ActivityStore's clips folder; after each finished
    clip ActivityStore re-indexes (add a cheap `addClip(url:system:site:tgid:)`).
  - Microphone permission: `AVCaptureDevice.requestAccess(for: .audio)`; clear UI state for
    denied ("Allow ScannerDeck in System Settings → Privacy & Security → Microphone").
    `scripts/build-app.sh` must add `NSMicrophoneUsageDescription` to the Info.plist.
  - Published: `isRunning`, `level` (rms/peak dB), `permission`, `devices`, `inputUID`,
    `listen`, `volume`, `record`, `isRecordingCall`, `lastError`.
- ScannerController hit flow → recorder: when a hit with a real talkgroup starts,
  `callStarted`; when it finishes, `callEnded`. `HitRecord` gains `clip: URL?` filled when
  the clip for that hit is finished (match by start time / tgid).
- UI: Live Control gets an Audio strip (input name, live level meter, Listen toggle +
  volume, Record toggle with a red dot while a call is being recorded). Settings gets an
  "Audio" tab (input device picker, listen, volume, record, pre/post-roll). Hit Log rows
  with a clip get a play button (reuse the existing clip player used by ClipsWindow).

### 3. Web

- `GET /api/audio/live`: authenticated, long-lived streaming response of raw PCM16LE mono
  16 kHz (`Content-Type: audio/L16;rate=16000;channels=1`, `Cache-Control: no-store`),
  fed by `LiveAudioHub`; ends when the client disconnects. Needs a new
  `HTTPResponse.Body.stream(...)` case in the HTTP server (chunked or close-delimited).
  Cap concurrent listeners (e.g. 8) → 503.
- `GET /api/audio`: `{ available, running, device, level: {rms, peak}, listeners,
  recording, recordingCall, permission }`; also pushed in SSE status (throttled, ~5/s
  for the level is fine, or a separate `audio` event).
- `POST /api/audio/record` `{ "enabled": bool }`.
- Hits DTO gains `clipURL` (existing `/clips/:file` scheme) when a hit has a clip.
- WebUI: Live page "Listen" button (requires a user gesture; iOS Safari) → fetch stream,
  read `ReadableStream`, convert Int16 → Float, schedule `AudioBufferSourceNode`s with a
  ~300–500 ms jitter buffer, resync if it drifts or underruns; volume slider; level meter;
  "recording" indicator. Hit log rows with `clipURL` get a play button.
- `WebUI/dev/mock-server.js` gets the new endpoints (synthetic tone/noise bursts) so the
  UI can be tested headless; regenerate `WebAssets+Generated.swift` with
  `scripts/embed-web.sh`.

## Retention

Live clips take about 115 MB per hour of call audio, so old ones are deleted automatically.

- `ScannerKit/Audio/ClipRetention` (pure, unit-tested against temp folders): finds live
  clips (only regular files named `LIVE_SS-MM-HH_DD-MM-YYYY[_n].wav`), deletes those older
  than the age limit, then the oldest until the total is at or under the size limit, and
  removes folders that this emptied (`rmdir`, never the clips root). Discovery clips in
  the same tree are never counted or deleted. Age is the file's modification date (when
  the call ended; the name's time is local with no zone, ambiguous around DST). The walk
  uses `lstat` and never follows or deletes symlinks. Clips modified in the last 10
  minutes are never deleted (one may still be being written).
- Settings ▸ Audio: "Keep recordings" (`audio.clipMaxAgeDays`, default 30, 0 = forever)
  and "Maximum space" (`audio.clipMaxGB`, default 5 GB = 5×10⁹ bytes, 0 = no limit),
  current usage, and Clean Up Now.
- `AudioStore` runs it off the main thread 3 s after launch, hourly, after a limit
  changes, and after finished clips (at most every 5 min). Deleted files are dropped
  from `ActivityStore.clipIndex` (`removeClips`), which rebuilds the web's clip catalog
  (`/clips/<id>.wav` then 404s), and from `HitRecord.clip` (`detachClips`);
  `WebEventHub` sends a hit `update` without `clipURL` when a hit's clip goes away.

## Testing

- Unit tests for every ScannerKit/Audio type (levels, resampling accuracy on a sine,
  WAV round trip via `WAVInfo`, recorder pre/post-roll, same-tgid continuation,
  different-tgid split, max length roll-over, min-length discard, file naming/collision,
  hub fan-out and slow-subscriber dropping).
- HTTP integration test for the streaming body (client receives bytes; disconnect
  cleans up; listener cap).
- Headless Chrome test of the web player against the mock server.
- Real hardware: after the user builds, verify via `/api/audio` (level rises during
  calls), `/api/audio/live` (non-silent PCM), and new LIVE_ clips appearing for hits.
  Builds must be done by the user in Terminal (codesigning), never from Claude's shell.

## Channel polarity (found on the real hardware)

The CUBILUX Line IN delivers the scanner's voice with opposite polarity on L and R
(correlation −0.96 during calls) and the hum identically on both (+1.00 between calls).
Averaging the channels cancelled the voice by ~17 dB and kept the hum. `ChannelMixer`
(automatic by default) decides from loud audio only and mixes L−R for such inputs: voice
back to full level (−13 dBFS RMS at scanner volume 13) and hum −60 → −97 dBFS. The decision
is remembered per device (`audio.detectedMix.<uid>`); Settings ▸ Audio ▸ Channels overrides it.
