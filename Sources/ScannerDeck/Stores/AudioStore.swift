import AppKit
import AVFoundation
import CoreAudio
import ScannerKit

/// The live input level for meters, published ~15×/s. Kept apart from `AudioStore` so level
/// updates only redraw the meters, not every view observing the store.
@MainActor
final class AudioMeterModel: ObservableObject {
    @Published fileprivate(set) var level: AudioLevel = .silence
}

/// Captures the scanner's audio from a USB line input and fans it out: level meter, call
/// clip recording, live listeners (`hub`, for the web) and local monitoring ("Listen").
///
/// Web glue reads: `hub`, `level`, `isRunning`, `isAvailable`, `deviceName`, `permission`,
/// `record`, `isRecordingCall`, `listenerCount`, `lastError`, and calls `setRecord(_:)`.
@MainActor
final class AudioStore: ObservableObject {
    enum Permission: String {
        case notDetermined, authorized, denied, restricted
    }

    static let inputUIDKey = "audio.inputUID"
    static let listenKey = "audio.listen"
    static let volumeKey = "audio.volume"
    static let recordKey = "audio.record"
    static let preRollKey = "audio.preRoll"
    static let postRollKey = "audio.postRoll"
    static let channelMixKey = "audio.channelMix"
    /// Last automatic channel decision per device: `audio.detectedMix.<uid>`.
    static let detectedMixPrefix = "audio.detectedMix."
    static let clipMaxAgeDaysKey = "audio.clipMaxAgeDays"
    static let clipMaxGBKey = "audio.clipMaxGB"
    static let preRollRange: ClosedRange<Double> = 0 ... 2
    /// Retention choices offered in Settings; 0 = keep forever / no limit.
    static let clipAgeChoices = [7, 14, 30, 60, 90, 180, 365, 0]
    static let clipSizeChoices: [Double] = [1, 2, 5, 10, 20, 50, 100, 0]
    static let defaultClipMaxAgeDays = 30
    static let defaultClipMaxGB: Double = 5
    /// Retention runs at most this often after clips finish (it also runs at launch and hourly).
    static let cleanupThrottle: TimeInterval = 300
    static let postRollRange: ClosedRange<Double> = 0 ... 3

    private let defaults = UserDefaults.standard

    /// Live audio for web listeners: 16 kHz mono, PCM16LE chunks per subscriber.
    let hub = LiveAudioHub()
    /// The smoothed input level (rms/peak dBFS), for meters.
    let meter = AudioMeterModel()

    /// Every connected device with input channels.
    @Published private(set) var devices: [AudioInputDevice] = []
    /// The chosen input's UID; empty = automatic (first "Line" input, else the system default).
    @Published var inputUID: String {
        didSet {
            guard inputUID != oldValue else { return }
            defaults.set(inputUID, forKey: Self.inputUIDKey)
            scheduleRestart("input changed in settings")
        }
    }

    /// The device being captured (or about to be).
    @Published private(set) var device: AudioInputDevice?
    @Published private(set) var isRunning = false
    @Published private(set) var permission: Permission
    /// The capture format, e.g. "48000 Hz, 2 ch".
    @Published private(set) var formatDescription: String?
    /// Play the input through this Mac's sound output.
    @Published var listen: Bool {
        didSet { defaults.set(listen, forKey: Self.listenKey); updateMonitor() }
    }

    /// Listen volume, 0…1 (independent of the scanner's own volume).
    @Published var volume: Double {
        didSet { defaults.set(volume, forKey: Self.volumeKey); monitor.setVolume(Self.gain(volume)) }
    }

    /// Record a clip of every trunked call.
    @Published var record: Bool {
        didSet {
            guard record != oldValue else { return }
            defaults.set(record, forKey: Self.recordKey)
            rebuildRecorder()
            log("Call recording \(record ? "on" : "off")")
        }
    }

    /// Seconds kept before each call starts.
    @Published var preRoll: Double {
        didSet { defaults.set(preRoll, forKey: Self.preRollKey); scheduleRecorderRebuild() }
    }

    /// Seconds kept after each call ends.
    @Published var postRoll: Double {
        didSet { defaults.set(postRoll, forKey: Self.postRollKey); scheduleRecorderRebuild() }
    }

    /// How left and right become mono. Automatic detects inputs with opposite polarity.
    @Published var channelMix: ChannelMix {
        didSet {
            guard channelMix != oldValue else { return }
            defaults.set(channelMix.rawValue, forKey: Self.channelMixKey)
            scheduleRestart("channel mix changed in settings")
        }
    }

    /// What automatic mixing decided for the current device (nil before deciding).
    @Published private(set) var detectedMix: ChannelMix?

    /// Delete live recordings older than this many days; 0 keeps them forever.
    @Published var clipMaxAgeDays: Int {
        didSet {
            guard clipMaxAgeDays != oldValue else { return }
            defaults.set(clipMaxAgeDays, forKey: Self.clipMaxAgeDaysKey)
            scheduleCleanup(after: 1.5, reason: "limit changed")
        }
    }

    /// Keep live recordings under this many gigabytes (10^9 bytes); 0 = no limit.
    @Published var clipMaxGB: Double {
        didSet {
            guard clipMaxGB != oldValue else { return }
            defaults.set(clipMaxGB, forKey: Self.clipMaxGBKey)
            scheduleCleanup(after: 1.5, reason: "limit changed")
        }
    }

    /// Live recordings on disk (nil until the first scan finishes).
    @Published private(set) var clipUsage: ClipRetention.Usage?
    /// A cleanup is running.
    @Published private(set) var isCleaningClips = false
    /// What the last cleanup did, for Settings.
    @Published private(set) var lastCleanupNote: String?

    var retentionPolicy: ClipRetention.Policy {
        .init(maxAgeDays: clipMaxAgeDays > 0 ? clipMaxAgeDays : nil,
              maxBytes: clipMaxGB > 0 ? Int64(clipMaxGB * 1_000_000_000) : nil)
    }

    /// A call is being recorded right now (clip file open).
    @Published private(set) var isRecordingCall = false
    @Published private(set) var lastError: String?
    /// Why Listen isn't playing although it's on (e.g. output is the input device).
    @Published private(set) var monitorNote: String?

    var level: AudioLevel { meter.level }
    var listenerCount: Int { hub.listenerCount }
    var deviceName: String? { device?.name }
    /// Permission granted and an input device present.
    var isAvailable: Bool { permission == .authorized && device != nil }

    func setRecord(_ enabled: Bool) { record = enabled }

    private weak var scanner: ScannerController?
    private weak var activity: ActivityStore?
    /// Called with each finished clip's file, after it's indexed and attached to its hits.
    var onClipFinished: ((URL) -> Void)?
    private var attached = false

    private var engine: AVAudioEngine?
    private var pipeline: CapturePipeline?
    private var recorder: CallClipRecorder?
    private let monitor = MonitorPlayer()
    private var engineObserver: NSObjectProtocol?
    private var appObservers: [NSObjectProtocol] = []
    private var deviceListeners: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []
    private var restartTask: Task<Void, Never>?
    /// Recent automatic restarts, to stop a restart loop (see `scheduleRestart`).
    private var recentRestarts: [Date] = []
    private var restartsPaused = false
    private var recorderTask: Task<Void, Never>?
    private var monitorRestartTask: Task<Void, Never>?
    private var cleanupTask: Task<Void, Never>?
    private var hourlyCleanup: Task<Void, Never>?
    private var lastCleanupRun: Date?
    private var cleanupAgain = false

    init() {
        inputUID = defaults.string(forKey: Self.inputUIDKey) ?? ""
        listen = defaults.bool(forKey: Self.listenKey)
        volume = defaults.object(forKey: Self.volumeKey) as? Double ?? 0.8
        record = defaults.object(forKey: Self.recordKey) as? Bool ?? true
        preRoll = defaults.object(forKey: Self.preRollKey) as? Double ?? CallClipRecorder.Configuration().preRoll
        postRoll = defaults.object(forKey: Self.postRollKey) as? Double ?? CallClipRecorder.Configuration().postRoll
        channelMix = defaults.string(forKey: Self.channelMixKey).flatMap(ChannelMix.init(rawValue:)) ?? .automatic
        clipMaxAgeDays = max(0, defaults.object(forKey: Self.clipMaxAgeDaysKey) as? Int ?? Self.defaultClipMaxAgeDays)
        clipMaxGB = max(0, defaults.object(forKey: Self.clipMaxGBKey) as? Double ?? Self.defaultClipMaxGB)
        permission = Self.currentPermission()
        monitor.onConfigurationChange = { [weak self] in self?.restartMonitor() }
    }

    /// Connects the stores and starts capturing (asking for microphone access the first
    /// time). Safe to call more than once.
    func attach(scanner: ScannerController, activity: ActivityStore) {
        guard !attached else { return }
        attached = true
        self.scanner = scanner
        self.activity = activity
        devices = AudioDevices.inputDevices()
        deviceListeners = AudioDevices.addListeners { [weak self] in
            MainActor.assumeIsolated { self?.devicesChanged() }
        }
        let center = NotificationCenter.default
        appObservers = [
            center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recheckPermission() }
            },
            center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.shutdown() }
            },
        ]
        rebuildRecorder()
        start()
        startRetention()
    }

    // MARK: Start / stop

    /// Starts capture, asking for microphone access if it hasn't been decided yet.
    func start() {
        permission = Self.currentPermission()
        switch permission {
        case .authorized:
            startCapture()
        case .notDetermined:
            log("Asking for microphone access…")
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        self.permission = granted ? .authorized : Self.currentPermission()
                        if granted { self.startCapture() } else { self.reportPermission() }
                    }
                }
            }
        case .denied, .restricted:
            reportPermission()
        }
    }

    /// Stops capture (and Listen). Recording resumes on `start()`.
    func stop() {
        restartTask?.cancel()
        stopCapture()
    }

    /// Opens System Settings ▸ Privacy & Security ▸ Microphone.
    func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    private func reportPermission() {
        lastError = permission == .restricted
            ? "Microphone access is restricted on this Mac, so ScannerDeck can't hear the scanner."
            : "Allow ScannerDeck in System Settings → Privacy & Security → Microphone to hear and record the scanner."
        log("Audio unavailable: microphone access \(permission.rawValue)")
    }

    private func recheckPermission() {
        let now = Self.currentPermission()
        guard now != permission else { return }
        permission = now
        if now == .authorized, !isRunning {
            lastError = nil
            startCapture()
        } else if now != .authorized, isRunning {
            stopCapture()
            reportPermission()
        }
    }

    private static func currentPermission() -> Permission {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    /// The device to capture (see `AudioInputChoice`): the saved choice while it's connected,
    /// or automatically the first "Line" input. Never the Mac's microphone unless chosen.
    private func resolvedDevice(in list: [AudioInputDevice]) -> AudioInputDevice? {
        let defaultUID = AudioDevices.defaultInputID().flatMap(AudioDevices.uid(of:))
        let uid = AudioInputChoice.choose(list.map { .init(uid: $0.uid, name: $0.name) },
                                          savedUID: inputUID, systemDefaultUID: defaultUID)
        return list.first { $0.uid == uid }
    }

    private func startCapture() {
        stopCapture(quietly: true)
        guard permission == .authorized else { return }
        devices = AudioDevices.inputDevices()
        guard let dev = resolvedDevice(in: devices) else {
            device = nil
            fail(inputUID.isEmpty
                ? "No line input found. Connect the scanner's USB audio interface, or choose an input in Settings ▸ Audio."
                : "The chosen audio input isn't connected. Reconnect it, or choose another in Settings ▸ Audio.")
            return
        }
        device = dev
        let engine = AVAudioEngine()
        let input = engine.inputNode
        guard let unit = input.audioUnit else {
            fail("Couldn't open the audio input unit.")
            return
        }
        // Select the device on the input unit before anything reads its format or starts it.
        var deviceID = dev.id
        let status = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                          &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size))
        guard status == noErr else {
            fail("Couldn't select \(dev.name) as the audio input (error \(status)).")
            return
        }
        let hardware = input.inputFormat(forBus: 0)
        let output = input.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0, output.sampleRate > 0 else {
            fail("\(dev.name) reports no usable audio format (\(hardware)).")
            return
        }
        let meter = meter
        let mixKey = Self.detectedMixPrefix + dev.uid
        let guess = defaults.string(forKey: mixKey).flatMap(ChannelMix.init(rawValue:))
        detectedMix = guess
        let mixer = ChannelMixer(mode: channelMix, initialGuess: guess)
        mixer.onDetect = { [weak self] mix, correlation in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.detectedMix = mix
                    self.defaults.set(mix.rawValue, forKey: mixKey)
                    self.log(String(format: "Audio channels: correlation %+.2f during loud audio; mixing %@", correlation,
                                    mix == .difference ? "L−R (the input's channels have opposite polarity)" : "L+R"))
                }
            }
        }
        let pipeline = CapturePipeline(hub: hub, mixer: mixer) { level in
            DispatchQueue.main.async { MainActor.assumeIsolated { meter.level = level } }
        }
        pipeline.recorder = recorder
        // format nil: the tap gets the node's output format (the device's rate, Float32).
        input.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, when in
            pipeline.process(buffer, at: when)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            fail("Couldn't start audio input from \(dev.name): \(error.localizedDescription)")
            return
        }
        // AVAudioEngine posts one configuration change right after starting on a device other
        // than the default output (seen with the CUBILUX Line IN): it keeps running with the
        // same format and audio keeps flowing. Rebuilding on that notification restarted the
        // input twice a second forever, so only restart when the engine really stopped or the
        // device's format changed.
        engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                                queue: .main) { [weak self, weak engine] _ in
            MainActor.assumeIsolated {
                guard let self, let engine, self.engine === engine else { return }
                let now = engine.inputNode.inputFormat(forBus: 0)
                if engine.isRunning, now.sampleRate == hardware.sampleRate, now.channelCount == hardware.channelCount {
                    return
                }
                self.scheduleRestart("audio configuration changed: running \(engine.isRunning), \(Self.describe(now))")
            }
        }
        self.engine = engine
        self.pipeline = pipeline
        isRunning = true
        lastError = nil
        formatDescription = "\(Int(hardware.sampleRate)) Hz, \(hardware.channelCount) ch"
        log("Audio input started: \(dev.name) [\(dev.uid)] — device \(Self.describe(hardware)), tap \(Self.describe(output)); "
            + "channels \(channelMix == .automatic ? "automatic (\(guess?.rawValue ?? "undecided"))" : channelMix.rawValue); "
            + "recording \(record ? "on" : "off"), live 16 kHz mono")
        updateMonitor()
    }

    private func stopCapture(quietly: Bool = false) {
        if let engineObserver { NotificationCenter.default.removeObserver(engineObserver) }
        engineObserver = nil
        stopMonitor()
        let wasRunning = isRunning
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        pipeline = nil
        // Close any open clip: audio from another device (or after a gap) mustn't join it.
        recorder?.stop()
        isRunning = false
        formatDescription = nil
        meter.level = .silence
        if wasRunning, !quietly { log("Audio input stopped") }
    }

    private func shutdown() {
        cleanupTask?.cancel()
        hourlyCleanup?.cancel()
        stopCapture(quietly: true)
        recorder?.stop()
        recorder?.waitUntilIdle() // finish the WAV header of a clip in progress
        AudioDevices.removeListeners(deviceListeners)
        deviceListeners = []
    }

    private func fail(_ message: String) {
        isRunning = false
        lastError = message
        log("Audio error: \(message)")
    }

    /// Debounced restart: devices and configuration changes tend to arrive in bursts.
    private func scheduleRestart(_ reason: String) {
        guard attached else { return }
        // Safety net against a restart loop: at most 5 automatic restarts per minute, then
        // one retry a minute later.
        let now = Date()
        recentRestarts.removeAll { now.timeIntervalSince($0) > 60 }
        if recentRestarts.count >= 5 {
            guard !restartsPaused else { return }
            restartsPaused = true
            log("Audio input keeps restarting (\(reason)); pausing automatic restarts for a minute")
            restartTask?.cancel()
            restartTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                self.restartsPaused = false
                self.recentRestarts.removeAll()
                self.log("Retrying audio input")
                self.start()
            }
            return
        }
        recentRestarts.append(now)
        restartTask?.cancel()
        restartTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.log("Restarting audio input (\(reason))")
            self.start()
        }
    }

    private func devicesChanged() {
        let list = AudioDevices.inputDevices()
        if list != devices { devices = list }
        if permission == .authorized {
            let target = resolvedDevice(in: list)
            if target?.uid != device?.uid || target?.id != device?.id || (target != nil && !isRunning) {
                if target == nil, isRunning {
                    stopCapture()
                    device = nil
                    fail("The audio input was disconnected.")
                } else if target != nil {
                    scheduleRestart(target?.uid == device?.uid ? "input device reconnected" : "input devices changed")
                }
            }
        }
        // The default output may have changed: re-check the feedback guard.
        updateMonitor()
    }

    // MARK: Call recording

    func callStarted(_ hit: HitRecord) {
        guard isRunning, let recorder else { return }
        recorder.callStarted(Self.callInfo(hit), at: hit.start)
    }

    func callEnded(_ hit: HitRecord) {
        guard let recorder else { return }
        recorder.callEnded(at: hit.end)
    }

    private static func callInfo(_ hit: HitRecord) -> CallClipRecorder.CallInfo {
        .init(system: hit.system, site: hit.site, tgid: CallRecord.normalize(tgid: hit.tgid), channel: hit.channel,
              department: hit.department, unitID: hit.unitID, frequency: hit.frequency)
    }

    private func scheduleRecorderRebuild() {
        recorderTask?.cancel()
        recorderTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.rebuildRecorder()
        }
    }

    /// Replaces the recorder after a settings change (the open clip, if any, is closed).
    private func rebuildRecorder() {
        guard attached else { return }
        recorder?.stop()
        recorder = nil
        isRecordingCall = false
        if record {
            if let root = activity?.clipsRoot {
                let config = CallClipRecorder.Configuration(preRoll: Self.preRollRange.clamp(preRoll),
                                                            postRoll: Self.postRollRange.clamp(postRoll))
                let r = CallClipRecorder(clipsRoot: root, sampleRate: AudioResampler.liveRate, configuration: config)
                r.onClipFinished = { [weak self] clip in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.clipFinished(clip) } }
                }
                r.onRecordingChanged = { [weak self, weak r] on in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, let r, self.recorder === r else { return }
                            self.isRecordingCall = on
                        }
                    }
                }
                r.onError = { [weak self] error in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            self?.lastError = "Couldn't write a call recording: \(error.localizedDescription)"
                            self?.log("Clip error: \(error.localizedDescription)")
                        }
                    }
                }
                recorder = r
            } else {
                lastError = "Call recording is unavailable: no Application Support folder for clips."
            }
        }
        pipeline?.recorder = recorder
    }

    private func clipFinished(_ clip: CallClipRecorder.FinishedClip) {
        activity?.addClip(clip.url, system: clip.info.system, site: clip.info.site, tgid: clip.info.tgid)
        scanner?.attachClip(clip)
        onClipFinished?(clip.url)
        log(String(format: "Recorded %@ (%.1f s, TGID %@%@)", clip.url.lastPathComponent, clip.duration, clip.info.tgid,
                   clip.isContinuation ? ", continued" : ""))
        if var usage = clipUsage,
           let size = (try? FileManager.default.attributesOfItem(atPath: clip.url.path))?[.size] as? NSNumber {
            usage.count += 1
            usage.bytes += size.int64Value
            clipUsage = usage
        }
        // Throttled: at most one cleanup per `cleanupThrottle` from finished clips.
        let wait = lastCleanupRun.map { max(0, Self.cleanupThrottle - Date().timeIntervalSince($0)) } ?? 0
        if cleanupTask == nil { scheduleCleanup(after: max(5, wait), reason: nil) }
    }

    // MARK: Retention

    /// Prunes at launch, then hourly.
    private func startRetention() {
        scheduleCleanup(after: 3, reason: nil)
        hourlyCleanup = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3600))
                guard !Task.isCancelled else { return }
                self?.runCleanup(reason: nil)
            }
        }
    }

    /// Settings ▸ Audio ▸ Clean Up Now.
    func cleanUpClipsNow() {
        cleanupTask?.cancel()
        cleanupTask = nil
        runCleanup(reason: "Clean Up Now")
    }

    /// Runs a cleanup after `delay`, replacing one already scheduled.
    private func scheduleCleanup(after delay: TimeInterval, reason: String?) {
        guard attached else { return }
        cleanupTask?.cancel()
        cleanupTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.cleanupTask = nil
            self.runCleanup(reason: reason)
        }
    }

    /// Applies the retention limits off the main thread, then drops deleted clips from the
    /// clip index and the Hit Log (and so from the web). `reason` non-nil logs even when
    /// nothing was deleted.
    private func runCleanup(reason: String?) {
        guard let root = activity?.clipsRoot else { return }
        guard !isCleaningClips else {
            cleanupAgain = true
            return
        }
        isCleaningClips = true
        lastCleanupRun = Date()
        let policy = retentionPolicy
        Task { [weak self] in
            let result = await Task.detached(priority: .utility) {
                ClipRetention.apply(root: root, policy: policy)
            }.value
            self?.cleanupFinished(result, reason: reason)
        }
    }

    private func cleanupFinished(_ result: ClipRetention.Result, reason: String?) {
        isCleaningClips = false
        clipUsage = result.usage
        if !result.deleted.isEmpty {
            let paths = Set(result.deleted.map(\.standardizedFileURL.path))
            activity?.removeClips(paths: paths)
            scanner?.detachClips(paths: paths)
        }
        let size = ByteCountFormatter.string(fromByteCount: result.deletedBytes, countStyle: .file)
        let note = result.deleted.isEmpty
            ? "Nothing to delete"
            : "Deleted \(result.deleted.count) old recording\(result.deleted.count == 1 ? "" : "s") (\(size))"
        lastCleanupNote = note + " at " + Date().formatted(date: .omitted, time: .shortened)
        if !result.deleted.isEmpty || reason != nil {
            log("Recordings cleanup\(reason.map { " (\($0))" } ?? ""): \(note.lowercased()); "
                + "\(result.usage.count) live clips, "
                + ByteCountFormatter.string(fromByteCount: result.usage.bytes, countStyle: .file))
        }
        if !result.failed.isEmpty { log("Recordings cleanup couldn't delete \(result.failed.count) clip(s)") }
        if cleanupAgain {
            cleanupAgain = false
            runCleanup(reason: nil)
        }
    }

    // MARK: Listen (monitor)

    private func updateMonitor() {
        var play = listen && isRunning && pipeline != nil
        var note: String?
        if play, let dev = device, let out = AudioDevices.defaultOutputID(), out == dev.id {
            play = false
            note = "Listen is paused: the Mac's sound output is \(dev.name), the same device as the input, which would feed back. Choose another output in Sound settings."
        }
        if note != monitorNote { monitorNote = note }
        guard play, let pipeline, let engine else {
            stopMonitor()
            return
        }
        let rate = engine.inputNode.outputFormat(forBus: 0).sampleRate
        if monitor.isPlaying, monitor.sampleRate == rate { return }
        stopMonitor()
        do {
            pipeline.monitor = try monitor.start(sampleRate: rate, gain: Self.gain(volume))
            let output = AudioDevices.defaultOutputID().flatMap(AudioDevices.name(of:)) ?? "default output"
            log("Listen on: playing to \(output) at \(Int(rate)) Hz")
        } catch {
            monitorNote = "Couldn't play the audio: \(error.localizedDescription)"
            log("Listen error: \(error.localizedDescription)")
        }
    }

    private func stopMonitor() {
        pipeline?.monitor = nil
        if monitor.isPlaying {
            monitor.stop()
            log("Listen off")
        }
    }

    private func restartMonitor() {
        monitorRestartTask?.cancel()
        monitorRestartTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.stopMonitor()
            self.updateMonitor()
        }
    }

    /// Slider position → mixer gain (squared, so the slider feels even).
    private static func gain(_ volume: Double) -> Float { Float(min(1, max(0, volume)) * min(1, max(0, volume))) }

    // MARK: Logging

    private func log(_ text: String) {
        NSLog("[ScannerDeck] %@", text)
        scanner?.log(.info, text)
    }

    private static func describe(_ f: AVAudioFormat) -> String {
        let kind: String
        switch f.commonFormat {
        case .pcmFormatFloat32: kind = "Float32"
        case .pcmFormatFloat64: kind = "Float64"
        case .pcmFormatInt16: kind = "Int16"
        case .pcmFormatInt32: kind = "Int32"
        default: kind = "other"
        }
        return "\(Int(f.sampleRate)) Hz \(f.channelCount) ch \(kind)\(f.isInterleaved ? " interleaved" : "")"
    }
}

private extension ClosedRange where Bound == Double {
    func clamp(_ v: Double) -> Double { Swift.min(upperBound, Swift.max(lowerBound, v)) }
}

// MARK: - Capture thread

/// Runs on AVAudioEngine's tap thread: downmix → monitor, 16 kHz → recorder and live hub,
/// level meter. No main-actor work, no file I/O; the lock only guards two references.
final class CapturePipeline: @unchecked Sendable {
    private let hub: LiveAudioHub
    private let onLevel: @Sendable (AudioLevel) -> Void
    private let lock = NSLock()
    private var _recorder: CallClipRecorder?
    private var _monitor: MonitorBuffer?

    // Tap-thread state.
    private let mixer: ChannelMixer
    private var resampler: AudioResampler?
    private var meter = AudioLevelMeter()
    private var sinceLevel: TimeInterval = 0
    private static let levelInterval: TimeInterval = 1.0 / 15

    init(hub: LiveAudioHub, mixer: ChannelMixer, onLevel: @escaping @Sendable (AudioLevel) -> Void) {
        self.hub = hub
        self.mixer = mixer
        self.onLevel = onLevel
    }

    var recorder: CallClipRecorder? {
        get { lock.withLock { _recorder } }
        set { lock.withLock { _recorder = newValue } }
    }

    var monitor: MonitorBuffer? {
        get { lock.withLock { _monitor } }
        set { lock.withLock { _monitor = newValue } }
    }

    func process(_ buffer: AVAudioPCMBuffer, at when: AVAudioTime) {
        let frames = Int(buffer.frameLength)
        let format = buffer.format
        let channels = Int(format.channelCount)
        let rate = format.sampleRate
        guard frames > 0, channels > 0, rate > 0, let data = buffer.floatChannelData else { return }
        let date = Self.captureDate(when, frames: frames, rate: rate)
        let mono = format.isInterleaved
            ? mixer.mix(interleaved: UnsafeBufferPointer(start: data[0], count: frames * channels), channels: channels,
                        sampleRate: rate)
            : mixer.mix(planar: data, channels: channels, frames: frames, sampleRate: rate)
        let (recorder, monitor) = lock.withLock { (_recorder, _monitor) }

        monitor?.write(mono)

        if resampler?.inputRate != Int(rate.rounded()) { resampler = AudioResampler(inputRate: rate) }
        if let live = resampler?.process(mono), !live.isEmpty {
            recorder?.append(samples: live, at: date)
            hub.publish(live)
        }

        let level = meter.process(mono, sampleRate: rate)
        sinceLevel += Double(frames) / rate
        if sinceLevel >= Self.levelInterval {
            sinceLevel = 0
            onLevel(level)
        }
    }

    /// When the buffer's first sample was captured, from its host time.
    private static func captureDate(_ when: AVAudioTime, frames: Int, rate: Double) -> Date {
        let now = Date()
        if when.isHostTimeValid {
            let host = mach_absolute_time()
            if when.hostTime <= host {
                let age = AVAudioTime.seconds(forHostTime: host - when.hostTime)
                if age < 5 { return now.addingTimeInterval(-age) }
            }
        }
        return now.addingTimeInterval(-Double(frames) / rate)
    }
}

// MARK: - Monitor playback

/// Plays the monitor buffer through the default output on its own engine (the capture
/// engine stays input-only, so the two devices' clocks never need to agree: the
/// `MonitorBuffer` absorbs drift by dropping or re-priming).
@MainActor
final class MonitorPlayer {
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?
    private(set) var sampleRate: Double = 0
    var onConfigurationChange: (() -> Void)?

    var isPlaying: Bool { engine != nil }

    func start(sampleRate rate: Double, gain: Float) throws -> MonitorBuffer {
        stop()
        // Starts after ~30 ms are buffered (more if the tap delivers bigger blocks); never
        // lets more than ~150 ms pile up.
        let buffer = MonitorBuffer(capacity: Int(rate), startLevel: Int(rate * 0.03), maxLevel: Int(rate * 0.15))
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let source = AVAudioSourceNode(format: format) { isSilence, _, frameCount, audioBufferList in
            let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let frames = Int(frameCount)
            var real = 0
            for (i, b) in list.enumerated() {
                guard let out = b.mData?.assumingMemoryBound(to: Float.self) else { continue }
                if i == 0 {
                    real = buffer.read(into: out, frames: frames)
                } else if let first = list[0].mData?.assumingMemoryBound(to: Float.self) {
                    out.update(from: first, count: frames)
                }
            }
            if real == 0 { isSilence.pointee = true }
            return noErr
        }
        let engine = AVAudioEngine()
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = gain
        engine.prepare()
        try engine.start()
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                                          queue: .main) { [weak self, weak engine] _ in
            // Ignore the notification AVAudioEngine can post right after starting while it
            // keeps playing; rebuild only when it actually stopped (e.g. the output changed).
            MainActor.assumeIsolated {
                guard engine?.isRunning != true else { return }
                self?.onConfigurationChange?()
            }
        }
        self.engine = engine
        sampleRate = rate
        return buffer
    }

    func setVolume(_ gain: Float) {
        engine?.mainMixerNode.outputVolume = gain
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.stop()
        engine = nil
        sampleRate = 0
    }
}
