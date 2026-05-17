import AVFoundation
import Foundation
import Observation

/// Records the microphone to a single .m4a file (AAC, 16 kHz mono).
///
/// We keep things simple in Phase 1:
///   * one continuous file per meeting (no chunking),
///   * a published level meter (0…1) and elapsed time for the UI,
///   * background-audio entitlement so a phone-screen lock during a long
///     meeting doesn't kill the recording.
@Observable
final class AudioRecorder: NSObject {
    enum State { case idle, recording, stopped, denied, failed(String) }

    private(set) var state: State = .idle
    private(set) var elapsed: TimeInterval = 0
    private(set) var level: Float = 0           // 0…1, smoothed peak

    private var recorder: AVAudioRecorder?
    private var levelTimer: Timer?
    private var startedAt: Date?

    /// Returns the URL the recording was written to, or nil on failure.
    func start(writingTo url: URL) async -> URL? {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }

        // Permission
        let granted = await requestMicrophonePermission()
        guard granted else { state = .denied; return nil }

        // Audio session: allow the mic to be shared with other apps that
        // are also using audio (e.g. a phone call you're transcribing
        // alongside), and keep recording when the screen locks.
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord,
                                    mode: .spokenAudio,
                                    options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker, .mixWithOthers])
            try session.setActive(true, options: [])
        } catch {
            state = .failed("Audio session: \(error.localizedDescription)")
            return nil
        }

        // 16 kHz mono AAC: a great fit for Whisper and small on disk
        // (~7 MB per hour).
        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.medium.rawValue,
            AVEncoderBitRateKey: 32_000,
        ]
        do {
            let r = try AVAudioRecorder(url: url, settings: settings)
            r.isMeteringEnabled = true
            r.delegate = self
            guard r.prepareToRecord(), r.record() else {
                state = .failed("Could not start recording")
                return nil
            }
            recorder = r
            startedAt = Date()
            state = .recording
            startLevelTimer()
            return url
        } catch {
            state = .failed(error.localizedDescription)
            return nil
        }
    }

    func stop() {
        recorder?.stop()
        levelTimer?.invalidate()
        levelTimer = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        if let s = startedAt { elapsed = Date().timeIntervalSince(s) }
        state = .stopped
    }

    // MARK: - Private

    private func requestMicrophonePermission() async -> Bool {
        let session = AVAudioApplication.shared
        switch session.recordPermission {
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
            // Convert dBFS (-160…0) to a soft 0…1 curve.
            let db = r.averagePower(forChannel: 0)
            let normalized = max(0, min(1, (db + 50) / 50))
            self.level = self.level * 0.6 + normalized * 0.4
            if let s = self.startedAt { self.elapsed = Date().timeIntervalSince(s) }
        }
    }
}

extension AudioRecorder: AVAudioRecorderDelegate {
    func audioRecorderDidFinishRecording(_ recorder: AVAudioRecorder, successfully flag: Bool) {
        if !flag { state = .failed("Recording ended unexpectedly") }
    }
}
