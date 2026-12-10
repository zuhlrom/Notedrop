import AVFoundation
import Foundation
import Observation

/// Records the microphone to a single file per meeting (AAC, 16 kHz mono).
///
///   * Audio is written to a CAF container while recording. Unlike M4A, a
///     CAF file stays readable if the app is killed mid-meeting, so an
///     interrupted recording can be recovered. It is converted to M4A
///     (no re-encoding) when the recording stops.
///   * Phone calls, Siri etc. pause the recording; it resumes automatically.
///   * The background-audio mode keeps recording while the screen is locked.
@Observable
final class AudioRecorder: NSObject {
    enum State { case idle, recording, interrupted, stopped, denied, failed(String) }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Float = 0           // 0…1, smoothed

    private var recorder: AVAudioRecorder?
    private var levelTimer: Timer?
    private var interruptionObserver: NSObjectProtocol?

    /// Starts recording into `url` (should be a .caf path). Returns false on failure.
    func start(writingTo url: URL) async -> Bool {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        guard await requestMicrophonePermission() else {
            state = .denied
            return false
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord,
                                    mode: .spokenAudio,
                                    options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers])
            try session.setActive(true, options: [])
        } catch {
            state = .failed("Audio session: \(error.localizedDescription)")
            return false
        }

        // 16 kHz mono AAC: a great fit for speech models and ~14 MB per hour.
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            AVEncoderBitRateKey: 32_000,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            r.delegate = self
            guard r.prepareToRecord(), r.record() else {
                state = .failed("Could not start recording")
                return false
            }
            recorder = r
            elapsed = 0
            state = .recording
            startLevelTimer()
            observeInterruptions()
            return true
        } catch {
            state = .failed(error.localizedDescription)
            return false
        }
    }

    /// Stops recording and returns the recorded duration in seconds.
    @discardableResult
    func stop() -> TimeInterval {
        if let r = recorder { elapsed = max(elapsed, r.currentTime) }
        recorder?.stop()
        recorder = nil
        levelTimer?.invalidate()
        levelTimer = nil
        level = 0
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        interruptionObserver = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        state = .stopped
        return elapsed
    }

    // MARK: - Private

    private func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied:  return false
        case .undetermined:
            return await withCheckedContinuation { cont in
                AVAudioApplication.requestRecordPermission { ok in cont.resume(returning: ok) }
            }
        @unknown default: return false
        }
    }

    private func startLevelTimer() {
        levelTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let r = self.recorder else { return }
            r.updateMeters()
            // dBFS (-160…0) → soft 0…1 curve.
            let db = r.averagePower(forChannel: 0)
            let normalized = max(0, min(1, (db + 50) / 50))
            self.level = self.level * 0.6 + normalized * 0.4
            // currentTime only advances while audio is actually captured,
            // so pauses from interruptions don't inflate the duration.
            if r.isRecording { self.elapsed = r.currentTime }
        }
    }

    private func observeInterruptions() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] note in
            guard let self, let recorder = self.recorder,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            switch type {
            case .began:
                self.state = .interrupted
            case .ended:
                // Resume even without `.shouldResume`: losing the rest of a
                // meeting is worse than resuming a little eagerly.
                try? AVAudioSession.sharedInstance().setActive(true, options: [])
                if recorder.record() { self.state = .recording }
            @unknown default:
                break
            }
        }
    }
}

extension AudioRecorder: AVAudioRecorderDelegate {
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag { state = .failed("Recording ended unexpectedly") }
    }

    func audioRecorderEncodeErrorDidOccur(_ recorder: AVAudioRecorder, error: Error?) {
        state = .failed(error?.localizedDescription ?? "Audio encoding failed")
    }
}

/// Converts the crash-safe CAF recording into a widely shareable M4A.
enum AudioFinalizer {
    /// Repackages `caf` as `m4a` without re-encoding. On success the CAF is
    /// deleted and the M4A URL returned; on failure the CAF is kept.
    static func convertToM4A(caf: URL, m4a: URL) async -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: caf.path) else { return m4a }
        try? fm.removeItem(at: m4a)

        let asset = AVURLAsset(url: caf)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else {
            return caf
        }
        do {
            if #available(iOS 18.0, *) {
                try await session.export(to: m4a, as: .m4a)
            } else {
                session.outputURL = m4a
                session.outputFileType = .m4a
                await session.export()
                if let error = session.error { throw error }
            }
            try? fm.removeItem(at: caf)
            return m4a
        } catch {
            try? fm.removeItem(at: m4a)
            return caf
        }
    }

    /// Duration of an audio file in seconds (0 if unreadable).
    static func duration(of url: URL) -> TimeInterval {
        guard let file = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(file.length) / file.processingFormat.sampleRate
    }
}
