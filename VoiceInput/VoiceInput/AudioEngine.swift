import AVFoundation
import CoreAudio
import os.log

private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.voiceinput.app", category: "AudioEngine")

final class AudioEngine {
    struct RecordingMetrics: Equatable {
        let duration: TimeInterval
        let peakLevel: Float
        let voicedDuration: TimeInterval

        var isTooShort: Bool { duration < 0.2 }
        var containsVoice: Bool { voicedDuration >= 0.15 }
    }

    struct VoiceSpectrum: Equatable {
        let level: Float
        let low: Float
        let mid: Float
        let high: Float

        static let silent = VoiceSpectrum(level: 0, low: 0, mid: 0, high: 0)
    }

    var onBuffer: ((AVAudioPCMBuffer, AVAudioTime) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onSpectrum: ((VoiceSpectrum) -> Void)?
    var onInputInterrupted: (() -> Void)?

    private var engine = AVAudioEngine()
    private var configurationObserver: NSObjectProtocol?
    private var isRunning = false
    private var tapInstalled = false

    deinit {
        teardownEngine()
    }
    private var audioFile: AVAudioFile?
    private(set) var recordedFileURL: URL?
    private let metricsLock = NSLock()
    private var recordingDuration: TimeInterval = 0
    private var peakLevel: Float = 0
    private var voicedDuration: TimeInterval = 0
    private(set) var lastRecordingMetrics: RecordingMetrics?
    private static let voiceThreshold: Float = 0.015

    var hasDetectedVoice: Bool {
        metricsLock.lock()
        defer { metricsLock.unlock() }
        return voicedDuration >= 0.10
    }

    /// Pre-heat the audio engine so the first real recording starts with minimal latency.
    /// Best-effort: fails silently if microphone permission is not yet granted.
    func warmup() {
        guard !isRunning else { return }
        do {
            let format = try prepareCurrentInput()
            engine.inputNode.installTap(onBus: 0, bufferSize: 512, format: format) { _, _ in }
            tapInstalled = true
            try engine.start()
            logger.info("AudioEngine warmup complete.")
        } catch {
            logger.info("AudioEngine warmup skipped: \(error.localizedDescription)")
        }
        teardownEngine()
    }

    /// A long-lived I/O unit can retain a disconnected Bluetooth device and its
    /// format. Recreate it before installing a tap so CoreAudio rebuilds the
    /// aggregate from the current default input and output devices.
    private func prepareCurrentInput() throws -> AVAudioFormat {
        teardownEngine()
        engine = AVAudioEngine()
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr, device != kAudioObjectUnknown else {
            throw InputError.unavailable
        }
        // Use the aggregate's hardware format. Do not override CurrentDevice on
        // the engine's I/O unit: macOS rebuilds its aggregate asynchronously and
        // can stop capture immediately or invalidate the tap's sample rate.
        let format = engine.inputNode.inputFormat(forBus: 0)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw InputError.unavailable
        }
        logger.info("[AUDIO_INPUT_SELECTED] defaultInputDeviceID=\(device, privacy: .public) engineSampleRate=\(format.sampleRate, privacy: .public) channels=\(format.channelCount, privacy: .public)")
        return format
    }

    func start() throws {
        guard !isRunning else { return }

        cleanupRecordedFile()

        let format = try prepareCurrentInput()
        let inputNode = engine.inputNode

        // Create temp file for recording
        let tempDir = FileManager.default.temporaryDirectory
        let fileURL = tempDir.appendingPathComponent("voiceinput_\(UUID().uuidString).wav")
        recordedFileURL = fileURL

        do {
            // Preserve the input format while recording. This avoids write failures with
            // multi-channel external microphones; compression produces a compact m4a later.
            audioFile = try AVAudioFile(forWriting: fileURL, settings: format.settings)
            resetMetrics()

            logger.info("Recording started, format: \(format.sampleRate)Hz \(format.channelCount)ch")

            inputNode.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, time in
                guard let self = self else { return }

                // Compute RMS level and 3-band vocal spectrum
                let spectrum = Self.computeSpectrum(buffer: buffer)
                self.record(level: spectrum.level, buffer: buffer)
                self.onLevel?(spectrum.level)
                self.onSpectrum?(spectrum)
                self.onBuffer?(buffer, time)

                // Write to file
                do {
                    try self.audioFile?.write(from: buffer)
                } catch {
                    logger.error("Error writing audio buffer: \(error.localizedDescription)")
                }
            }
            tapInstalled = true

            engine.prepare()
            try engine.start()
            isRunning = true
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
            ) { [weak self] notification in
                guard let changedEngine = notification.object as? AVAudioEngine else { return }
                // Return from the internal audio queue before tearing down its I/O.
                DispatchQueue.main.async { [weak self, weak changedEngine] in
                    guard let self, changedEngine === self.engine, self.isRunning,
                          !self.engine.isRunning else { return }
                    logger.warning("[AUDIO_INPUT_INTERRUPTED] Audio device configuration changed during recording.")
                    self.stop()
                    self.onInputInterrupted?()
                }
            }
        } catch {
            teardownEngine()
            cleanupRecordedFile()
            throw error
        }
    }

    func stop() {
        guard isRunning || tapInstalled || audioFile != nil else { return }
        teardownEngine()
        captureLastMetrics()

        if let url = recordedFileURL {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
            logger.info("Recording stopped. File size: \(size) bytes")
        }
        if let metrics = lastRecordingMetrics {
            logger.info("[AUDIO_CAPTURE_METRICS] duration=\(metrics.duration, privacy: .public) peak=\(metrics.peakLevel, privacy: .public) voicedDuration=\(metrics.voicedDuration, privacy: .public)")
        }
    }

    private func teardownEngine() {
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
            self.configurationObserver = nil
        }
        if engine.isRunning {
            engine.stop()
        }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        audioFile = nil
        isRunning = false
    }

    private func resetMetrics() {
        metricsLock.lock()
        recordingDuration = 0
        peakLevel = 0
        voicedDuration = 0
        lastRecordingMetrics = nil
        metricsLock.unlock()
    }

    private func record(level: Float, buffer: AVAudioPCMBuffer) {
        guard buffer.format.sampleRate > 0 else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        metricsLock.lock()
        recordingDuration += duration
        peakLevel = max(peakLevel, level)
        if level >= Self.voiceThreshold {
            voicedDuration += duration
        }
        metricsLock.unlock()
    }

    private func captureLastMetrics() {
        metricsLock.lock()
        lastRecordingMetrics = RecordingMetrics(
            duration: recordingDuration,
            peakLevel: peakLevel,
            voicedDuration: voicedDuration
        )
        metricsLock.unlock()
    }

    func cleanupRecordedFile() {
        if let url = recordedFileURL {
            try? FileManager.default.removeItem(at: url)
            recordedFileURL = nil
        }
    }

    static func computeSpectrum(buffer: AVAudioPCMBuffer) -> VoiceSpectrum {
        let sampleRate = Float(buffer.format.sampleRate)
        guard sampleRate.isFinite, sampleRate > 0,
              let channelData = buffer.floatChannelData else {
            return .silent
        }
        let channelCount = Int(buffer.format.channelCount)
        let frameLength = Int(buffer.frameLength)
        guard channelCount > 0, frameLength > 0 else {
            return .silent
        }

        // Single-pass cascaded 1-pole IIR crossover on channel 0 for zero-allocation
        // low (<350Hz), mid (350-2200Hz), and high (>2200Hz) speech energy estimation.
        let alphaLow = 1.0 - expf(-2.0 * .pi * 350.0 / sampleRate)
        let alphaMid = 1.0 - expf(-2.0 * .pi * 2200.0 / sampleRate)
        var lpLow: Float = 0
        var lpMid: Float = 0
        var lowSum: Float = 0
        var midSum: Float = 0
        var highSum: Float = 0

        let ch0 = channelData[0]
        for frame in 0..<frameLength {
            let s = ch0[frame]
            lpLow += alphaLow * (s - lpLow)
            lpMid += alphaMid * (s - lpMid)
            let midS = lpMid - lpLow
            let highS = s - lpMid
            lowSum += lpLow * lpLow
            midSum += midS * midS
            highSum += highS * highS
        }

        var sum: Float = 0
        for channel in 0..<channelCount {
            let data = channelData[channel]
            for frame in 0..<frameLength {
                let sample = data[frame]
                sum += sample * sample
            }
        }

        let totalRms = sqrtf(sum / Float(frameLength * channelCount))
        let n = Float(frameLength)
        let level = min(1.0, totalRms * 5.0)
        let low = min(1.0, sqrtf(lowSum / n) * 5.5)
        let mid = min(1.0, sqrtf(midSum / n) * 6.5)
        let high = min(1.0, sqrtf(highSum / n) * 11.0)
        return VoiceSpectrum(level: level, low: low, mid: mid, high: high)
    }

    private static func computeRMS(buffer: AVAudioPCMBuffer) -> Float {
        computeSpectrum(buffer: buffer).level
    }

    enum InputError: LocalizedError {
        case unavailable

        var errorDescription: String? {
            L10n.tr("audio.error.microphone_unavailable")
        }
    }
}
