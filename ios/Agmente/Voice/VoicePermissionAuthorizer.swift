import Foundation
import AVFoundation
import Speech

public enum VoicePermissionStatus: String, Equatable, Sendable {
    case undetermined
    case granted
    case denied
    case restricted
}

public protocol VoicePermissionAuthorizing: Sendable {
    func microphoneStatus() -> VoicePermissionStatus
    func requestMicrophonePermission() async -> Bool
    func speechRecognitionStatus() -> VoicePermissionStatus
    func requestSpeechRecognitionPermission() async -> Bool
}

public final class SystemVoicePermissionAuthorizer: VoicePermissionAuthorizing, @unchecked Sendable {
    public init() {}

    public func microphoneStatus() -> VoicePermissionStatus {
        switch AVAudioApplication.shared.recordPermission {
        case .undetermined:
            return .undetermined
        case .granted:
            return .granted
        case .denied:
            return .denied
        @unknown default:
            return .denied
        }
    }

    public func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    public func speechRecognitionStatus() -> VoicePermissionStatus {
        switch SFSpeechRecognizer.authorizationStatus() {
        case .notDetermined:
            return .undetermined
        case .authorized:
            return .granted
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        @unknown default:
            return .denied
        }
    }

    public func requestSpeechRecognitionPermission() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }
}
