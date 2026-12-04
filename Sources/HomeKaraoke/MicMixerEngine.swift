import AVFoundation
import CoreAudio
import Foundation

/// Pure mic-mix math and settings — kept free of audio hardware so the
/// gain/effect/meter behaviour is unit-testable without a microphone.

struct MicMixSettings: Equatable {
    /// Linear input gain: 0 = silent, 1 = unity, up to 2 = +6 dB boost.
    var gain: Double = 0.9
    /// Echo (delay) wet mix, 0...1 (shown to the user as 0...100%).
    var echoWet: Double = 0.18
    /// Reverb wet mix, 0...1.
    var reverbWet: Double = 0.22
    /// Echo delay time in seconds.
    var echoDelayTime: Double = 0.18
    var isMuted: Bool = false

    var clamped: MicMixSettings {
        MicMixSettings(
            gain: MicAudioMath.clampGain(gain),
            echoWet: MicAudioMath.clampUnit(echoWet),
            reverbWet: MicAudioMath.clampUnit(reverbWet),
            echoDelayTime: MicAudioMath.clampEchoDelay(echoDelayTime),
            isMuted: isMuted
        )
    }

    /// Gain actually applied to the signal (mute wins over the slider).
    var effectiveGain: Double {
        isMuted ? 0 : MicAudioMath.clampGain(gain)
    }
}

enum MicAudioMath {
    static let minGain: Double = 0
    static let maxGain: Double = 2
    static let minEchoDelay: Double = 0.05
    static let maxEchoDelay: Double = 0.6

    static func clampGain(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(max(value, minGain), maxGain)
    }

    static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(max(value, 0), 1)
    }

    static func clampEchoDelay(_ value: Double) -> Double {
        guard value.isFinite else { return 0.18 }
        return min(max(value, minEchoDelay), maxEchoDelay)
    }

    /// Linear gain → decibels, clamped to AVAudioUnitEQ's ±24 dB range.
    /// A gain of 0 maps to -24 dB (true silence is handled by the mixer volume).
    static func decibels(forGain gain: Double) -> Float {
        let g = clampGain(gain)
        guard g > 0 else { return -24 }
        return Float(min(max(20 * log10(g), -24), 24))
    }

    static func rms(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return sqrt(sum / Float(samples.count))
    }

    static func peak(of samples: [Float]) -> Float {
        samples.reduce(Float(0)) { max($0, abs($1)) }
    }

    /// Map an RMS value to a 0...1 meter reading (-50 dBFS … 0 dBFS).
    static func meterLevel(forRMS rms: Float) -> Double {
        guard rms > 0, rms.isFinite else { return 0 }
        let db = 20 * log10(Double(rms))
        return clampUnit((db + 50) / 50)
    }

    static func meterLevel(forPeak peak: Float) -> Double {
        meterLevel(forRMS: peak)
    }
}

struct MicInputDevice: Identifiable, Equatable {
    /// CoreAudio device UID — stable across relaunches, used for persistence.
    var id: String
    var name: String
    var deviceID: AudioDeviceID
    var isDefault: Bool
}

enum MicPermissionState: Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted
    case unknown

    static func from(_ status: AVAuthorizationStatus) -> MicPermissionState {
        switch status {
        case .notDetermined: return .notDetermined
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        @unknown default: return .unknown
        }
    }
}

/// Lists CoreAudio devices that have at least one input channel.
enum MicDeviceEnumerator {
    static func inputDevices() -> [MicInputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize
        ) == noErr, dataSize > 0 else { return [] }

        let count = Int(dataSize) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &dataSize, &deviceIDs
        ) == noErr else { return [] }

        let defaultID = defaultInputDeviceID()
        var result: [MicInputDevice] = []
        for deviceID in deviceIDs where inputChannelCount(deviceID) > 0 {
            guard let uid = stringProperty(deviceID, kAudioDevicePropertyDeviceUID) else { continue }
            let name = stringProperty(deviceID, kAudioObjectPropertyName) ?? "Microphone"
            result.append(MicInputDevice(
                id: uid, name: name, deviceID: deviceID, isDefault: deviceID == defaultID
            ))
        }
        return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func defaultInputDeviceID() -> AudioDeviceID {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        _ = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        return deviceID
    }

    private static func inputChannelCount(_ deviceID: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var dataSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &address, 0, nil, &dataSize) == noErr,
              dataSize >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }
        let bufferList = UnsafeMutablePointer<AudioBufferList>.allocate(
            capacity: Int(dataSize)
        )
        defer { bufferList.deallocate() }
        guard AudioObjectGetPropertyData(
            deviceID, &address, 0, nil, &dataSize, bufferList
        ) == noErr else { return 0 }
        let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
        return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(
        _ deviceID: AudioDeviceID, _ selector: AudioObjectPropertySelector
    ) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfString: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &cfString) { pointer in
            AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let cfString else { return nil }
        return cfString.takeRetainedValue() as String
    }
}

/// Live microphone monitor that runs alongside `PlayerEngine`: the backing
/// track keeps playing through AVPlayer while this engine routes
/// mic → gain → echo → reverb → speakers, so voice and music mix at the
/// output. Settings persist in UserDefaults; the engine only runs between
/// `setEnabled(true)` and `setEnabled(false)` and fails soft (error message,
/// no crash) when there is no mic or permission is denied.
@MainActor
final class MicMixerEngine: ObservableObject {
    @Published var gain: Double {
        didSet { persistSettings(); applyGain() }
    }
    @Published var echoWet: Double {
        didSet { persistSettings(); applyEffects() }
    }
    @Published var reverbWet: Double {
        didSet { persistSettings(); applyEffects() }
    }
    @Published var echoDelayTime: Double {
        didSet { persistSettings(); applyEffects() }
    }
    @Published var isMuted: Bool {
        didSet { persistSettings(); applyGain() }
    }
    /// nil means "system default input".
    @Published var selectedInputID: String? {
        didSet {
            guard oldValue != selectedInputID else { return }
            persistSettings()
            if isRunning { restartEngine() }
        }
    }

    @Published private(set) var isEnabled = false
    @Published private(set) var isRunning = false
    @Published private(set) var level: Double = 0
    @Published private(set) var peakLevel: Double = 0
    @Published private(set) var permissionState: MicPermissionState = .unknown
    @Published private(set) var availableInputs: [MicInputDevice] = []
    @Published private(set) var errorMessage: String?

    var settings: MicMixSettings {
        MicMixSettings(
            gain: gain, echoWet: echoWet, reverbWet: reverbWet,
            echoDelayTime: echoDelayTime, isMuted: isMuted
        ).clamped
    }

    private let defaults: UserDefaults
    private let engine = AVAudioEngine()
    private let gainEQ = AVAudioUnitEQ(numberOfBands: 0)
    private let micMixer = AVAudioMixerNode()
    private let delayNode = AVAudioUnitDelay()
    private let reverbNode = AVAudioUnitReverb()
    private var graphBuilt = false
    private var tapInstalled = false
    private var configObserver: NSObjectProtocol?
    private var isStarting = false

    private enum Keys {
        static let gain = "mic.gain"
        static let echoWet = "mic.echoWet"
        static let reverbWet = "mic.reverbWet"
        static let echoDelayTime = "mic.echoDelayTime"
        static let isMuted = "mic.isMuted"
        static let isEnabled = "mic.isEnabled"
        static let selectedInputID = "mic.selectedInputID"
    }

    init(defaults: UserDefaults = .standard, autoRestore: Bool = true) {
        self.defaults = defaults
        let restored = MicMixSettings(
            gain: defaults.object(forKey: Keys.gain) as? Double ?? 0.9,
            echoWet: defaults.object(forKey: Keys.echoWet) as? Double ?? 0.18,
            reverbWet: defaults.object(forKey: Keys.reverbWet) as? Double ?? 0.22,
            echoDelayTime: defaults.object(forKey: Keys.echoDelayTime) as? Double ?? 0.18,
            isMuted: defaults.bool(forKey: Keys.isMuted)
        ).clamped
        gain = restored.gain
        echoWet = restored.echoWet
        reverbWet = restored.reverbWet
        echoDelayTime = restored.echoDelayTime
        isMuted = restored.isMuted
        selectedInputID = defaults.string(forKey: Keys.selectedInputID)

        delayNode.feedback = 28
        delayNode.lowPassCutoff = 12_000
        reverbNode.loadFactoryPreset(.mediumHall)
        applyGain()
        applyEffects()
        refreshPermission()
        refreshInputs()

        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isEnabled else { return }
                self.restartEngine()
            }
        }

        if autoRestore, defaults.bool(forKey: Keys.isEnabled),
           MicPermissionState.from(AVCaptureDevice.authorizationStatus(for: .audio)) == .authorized {
            isEnabled = true
            Task { @MainActor in self.startEngineReportingErrors() }
        }
    }

    deinit {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
        }
    }

    // MARK: - Permission & devices

    func refreshPermission() {
        permissionState = MicPermissionState.from(
            AVCaptureDevice.authorizationStatus(for: .audio)
        )
    }

    func refreshInputs() {
        availableInputs = MicDeviceEnumerator.inputDevices()
        if let selectedInputID,
           !availableInputs.contains(where: { $0.id == selectedInputID }) {
            // Saved mic was unplugged — fall back to system default quietly.
            self.selectedInputID = nil
        }
    }

    func requestPermission() async -> Bool {
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        refreshPermission()
        return granted
    }

    // MARK: - Enable / disable

    func setEnabled(_ on: Bool) {
        isEnabled = on
        defaults.set(on, forKey: Keys.isEnabled)
        if on {
            Task { @MainActor in await self.enableFlow() }
        } else {
            stopEngine()
            errorMessage = nil
        }
    }

    func toggleEnabled() { setEnabled(!isEnabled) }

    func toggleMute() { isMuted.toggle() }

    private func enableFlow() async {
        refreshPermission()
        refreshInputs()
        switch permissionState {
        case .authorized:
            startEngineReportingErrors()
        case .notDetermined, .unknown:
            if await requestPermission() {
                startEngineReportingErrors()
            } else {
                errorMessage = "Microphone access was not granted. "
                    + "Allow it in System Settings → Privacy & Security → Microphone, then try again."
            }
        case .denied, .restricted:
            errorMessage = "Microphone access is off for HomeKaraoke. "
                + "Allow it in System Settings → Privacy & Security → Microphone, then try again."
        }
    }

    // MARK: - Engine graph

    private func persistSettings() {
        let s = settings
        defaults.set(s.gain, forKey: Keys.gain)
        defaults.set(s.echoWet, forKey: Keys.echoWet)
        defaults.set(s.reverbWet, forKey: Keys.reverbWet)
        defaults.set(s.echoDelayTime, forKey: Keys.echoDelayTime)
        defaults.set(s.isMuted, forKey: Keys.isMuted)
        if let selectedInputID {
            defaults.set(selectedInputID, forKey: Keys.selectedInputID)
        } else {
            defaults.removeObject(forKey: Keys.selectedInputID)
        }
    }

    private func applyGain() {
        let effective = settings.effectiveGain
        if effective <= 1 {
            micMixer.outputVolume = Float(effective)
            gainEQ.globalGain = 0
        } else {
            micMixer.outputVolume = 1
            gainEQ.globalGain = MicAudioMath.decibels(forGain: effective)
        }
    }

    private func applyEffects() {
        let s = settings
        delayNode.delayTime = s.echoDelayTime
        delayNode.wetDryMix = Float(s.echoWet * 100)
        delayNode.bypass = s.echoWet <= 0.001
        reverbNode.wetDryMix = Float(s.reverbWet * 100)
        reverbNode.bypass = s.reverbWet <= 0.001
    }

    private func applySelectedDevice() {
        guard let selectedInputID,
              let device = availableInputs.first(where: { $0.id == selectedInputID }),
              let audioUnit = engine.inputNode.audioUnit else { return }
        var deviceID = device.deviceID
        AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global, 0,
            &deviceID, UInt32(MemoryLayout<AudioDeviceID>.size)
        )
    }

    private func buildGraphIfNeeded(format: AVAudioFormat) {
        guard !graphBuilt else { return }
        engine.attach(gainEQ)
        engine.attach(micMixer)
        engine.attach(delayNode)
        engine.attach(reverbNode)
        let input = engine.inputNode
        engine.connect(input, to: micMixer, format: format)
        engine.connect(micMixer, to: gainEQ, format: format)
        engine.connect(gainEQ, to: delayNode, format: format)
        engine.connect(delayNode, to: reverbNode, format: format)
        engine.connect(reverbNode, to: engine.mainMixerNode, format: format)
        graphBuilt = true
    }

    private func installLevelTap(format: AVAudioFormat) {
        guard !tapInstalled else { return }
        engine.inputNode.installTap(
            onBus: 0, bufferSize: 2048, format: format
        ) { [weak self] buffer, _ in
            guard let channelData = buffer.floatChannelData else { return }
            let frameCount = Int(buffer.frameLength)
            guard frameCount > 0 else { return }
            let samples = Array(
                UnsafeBufferPointer(start: channelData[0], count: frameCount)
            )
            let rms = MicAudioMath.rms(of: samples)
            let peak = MicAudioMath.peak(of: samples)
            Task { @MainActor in self?.updateMeters(rms: rms, peak: peak) }
        }
        tapInstalled = true
    }

    private func updateMeters(rms: Float, peak: Float) {
        let newLevel = MicAudioMath.meterLevel(forRMS: rms)
        // Fast attack, gentle decay so the meter reads steadily.
        level = newLevel > level ? newLevel : level * 0.75 + newLevel * 0.25
        let newPeak = MicAudioMath.meterLevel(forPeak: peak)
        peakLevel = max(newPeak, peakLevel * 0.92)
    }

    private func startEngineReportingErrors() {
        do {
            try startEngine()
            errorMessage = nil
        } catch {
            isRunning = false
            level = 0
            peakLevel = 0
            errorMessage = "Could not start the microphone: \(error.localizedDescription)"
        }
    }

    private func startEngine() throws {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        applySelectedDevice()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw NSError(
                domain: "HomeKaraoke.Mic", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "No microphone input was found. Plug in a mic and try again."]
            )
        }
        buildGraphIfNeeded(format: format)
        installLevelTap(format: format)
        applyGain()
        applyEffects()
        engine.prepare()
        try engine.start()
        isRunning = true
    }

    private func stopEngine() {
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if engine.isRunning { engine.stop() }
        isRunning = false
        level = 0
        peakLevel = 0
    }

    private func restartEngine() {
        stopEngine()
        engine.reset()
        graphBuilt = false
        if isEnabled { startEngineReportingErrors() }
    }
}
