import Foundation
import AVFoundation

public enum VoiceTempFileCleaner {
    public static let recordingsDirectoryName = "nonlocal-voice-recordings"

    public static func recordingsDirectoryURL(
        baseTempURL: URL = FileManager.default.temporaryDirectory
    ) -> URL {
        baseTempURL.appendingPathComponent(recordingsDirectoryName, isDirectory: true)
    }

    public static func makeNewRecordingURL(
        baseTempURL: URL = FileManager.default.temporaryDirectory,
        fileManager: FileManager = .default
    ) throws -> URL {
        let dir = recordingsDirectoryURL(baseTempURL: baseTempURL)
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir.appendingPathComponent("\(UUID().uuidString).m4a")
    }

    public static func deleteFileIfExists(_ url: URL, fileManager: FileManager = .default) {
        guard fileManager.fileExists(atPath: url.path) else { return }
        try? fileManager.removeItem(at: url)
    }

    public static func sweepOrphans(
        baseTempURL: URL = FileManager.default.temporaryDirectory,
        fileManager: FileManager = .default
    ) {
        let dir = recordingsDirectoryURL(baseTempURL: baseTempURL)
        guard fileManager.fileExists(atPath: dir.path),
              let items = try? fileManager.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: []
              ) else {
            return
        }
        for item in items {
            try? fileManager.removeItem(at: item)
        }
    }
}

public enum VoiceSilentAudioFixture {
    /// Valid ~0.2s 16kHz mono AAC M4A silent audio clip containing an ISO BMFF `ftyp` header.
    private static let base64Payload = "AAAAHGZ0eXBNNEEgAAAAAE00QSBtcDQyaXNvbQAAA0ptb292AAAAbG12aGQAAAAA5zcovuc3KL4AAD6AAAAYAAABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAAB3HRyYWsAAABcdGtoZAAAAAfnNyi+5zcovgAAAAEAAAAAAAAYAAAAAAAAAAAAAAAAAAEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAXhtZGlhAAAAIG1kaGQAAAAA5zcovuc3KL4AAD6AAAAYAAAAAAAAAAAiaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAAAAAAABLm1pbmYAAAAQc21oZAAAAAAAAAAAAAAAJGRpbmYAAAAcZHJlZgAAAAAAAAABAAAADHVybCAAAAABAAAA8nN0YmwAAAB2c3RzZAAAAAAAAAABAAAAZm1wNGEAAAAAAAAAAQAAAAAAAAAAAAIAEAAAAAA+gAAAAAAAM2VzZHMAAAAAA4CAgCIAAAAEgICAFEAUABgAAAAAoAAAfQAFgICAAhQIBoCAgAECAAAAD3NidGQAAAAASTE2AAAAGHN0dHMAAAAAAAAAAQAAAAYAAAQAAAAAHHN0c2MAAAAAAAAAAQAAAAEAAAAGAAAAAQAAACxzdHN6AAAAAAAAAAAAAAAGAAAABAAAAAQAAAAEAAAABAAAAAQAAAAEAAAAFHN0Y28AAAAAAAAAAQAAEAAAAAD6dWR0YQAAAPJtZXRhAAAAAAAAACJoZGxyAAAAAAAAAABtZGlyYXBwbAAAAAAAAAAAAAAAAADEaWxzdAAAALwtLS0tAAAAHG1lYW4AAAAAY29tLmFwcGxlLmlUdW5lcwAAABRuYW1lAAAAAGlUdW5TTVBCAAAAhGRhdGEAAAABAAAAACAwMDAwMDAwMCAwMDAwMDg0MCAwMDAwMDM0MCAwMDAwMDAwMDAwMDAwQzgwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwIDAwMDAwMDAwAAAMkmZyZWUAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAgbWRhdADQAAcA0AAHANAABwDQAAcA0AAHANAABw=="

    public static let m4aData: Data = Data(base64Encoded: base64Payload) ?? Data()
}

public protocol VoiceAudioSessionControlling: AnyObject {
    func activateForRecording() throws
    func deactivateAfterRecording()
}

public struct VoiceAVAudioSessionOperations: Sendable {
    public let setCategory: @Sendable (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions) throws -> Void
    public let setActive: @Sendable (Bool, AVAudioSession.SetActiveOptions) throws -> Void

    public init(
        setCategory: @escaping @Sendable (AVAudioSession.Category, AVAudioSession.Mode, AVAudioSession.CategoryOptions) throws -> Void,
        setActive: @escaping @Sendable (Bool, AVAudioSession.SetActiveOptions) throws -> Void
    ) {
        self.setCategory = setCategory
        self.setActive = setActive
    }

    public static let live = VoiceAVAudioSessionOperations(
        setCategory: { category, mode, options in
            try AVAudioSession.sharedInstance().setCategory(category, mode: mode, options: options)
        },
        setActive: { active, options in
            try AVAudioSession.sharedInstance().setActive(active, options: options)
        }
    )
}

public final class SystemVoiceAudioSessionController: VoiceAudioSessionControlling {
    private let operations: VoiceAVAudioSessionOperations

    public init(operations: VoiceAVAudioSessionOperations = .live) {
        self.operations = operations
    }

    public func activateForRecording() throws {
        try operations.setCategory(
            .playAndRecord,
            .default,
            [.defaultToSpeaker, .allowBluetooth]
        )
        try operations.setActive(true, [])
    }

    public func deactivateAfterRecording() {
        try? operations.setActive(false, .notifyOthersOnDeactivation)
    }
}

public protocol VoiceAudioRecording: AnyObject {
    var isRecording: Bool { get }
    var currentAudioURL: URL? { get }
    var currentMeterLevel: Float { get }
    var onUnexpectedStop: (() -> Void)? { get set }
    func startRecording() throws -> URL
    func stopRecordingSynchronously() -> URL?
    func cancelRecording()
}

public protocol VoiceLowLevelAudioRecorder: AnyObject {
    var isRecording: Bool { get }
    var isMeteringEnabled: Bool { get set }
    func prepareToRecord() -> Bool
    func record() -> Bool
    func stop()
    func updateMeters()
    func averagePower(forChannel channelNumber: Int) -> Float
}

private final class SystemAVAudioRecorderAdapter: VoiceLowLevelAudioRecorder {
    private let recorder: AVAudioRecorder

    init(url: URL, settings: [String: Any]) throws {
        self.recorder = try AVAudioRecorder(url: url, settings: settings)
    }

    var isRecording: Bool { recorder.isRecording }
    var isMeteringEnabled: Bool {
        get { recorder.isMeteringEnabled }
        set { recorder.isMeteringEnabled = newValue }
    }

    func prepareToRecord() -> Bool { recorder.prepareToRecord() }
    func record() -> Bool { recorder.record() }
    func stop() { recorder.stop() }
    func updateMeters() { recorder.updateMeters() }
    func averagePower(forChannel channelNumber: Int) -> Float {
        recorder.averagePower(forChannel: channelNumber)
    }
}

public final class VoiceAudioRecorder: VoiceAudioRecording {
    public static let recordingSettings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 16_000.0,
        AVNumberOfChannelsKey: 1,
        AVEncoderBitRateKey: 32_000,
    ]

    public static let requiredFileProtection: FileProtectionType = .completeUntilFirstUserAuthentication

    public typealias LowLevelRecorderFactory = (URL, [String: Any]) throws -> VoiceLowLevelAudioRecorder
    public typealias FileProtectionWriter = (URL, FileProtectionType) throws -> Void

    private let baseTempURL: URL
    private let audioSession: VoiceAudioSessionControlling
    private let fileManager: FileManager
    private let lowLevelFactory: LowLevelRecorderFactory
    private let fileProtectionWriter: FileProtectionWriter

    private var activeRecorder: VoiceLowLevelAudioRecorder?
    public private(set) var currentAudioURL: URL?
    public var onUnexpectedStop: (() -> Void)?

    public init(
        baseTempURL: URL = FileManager.default.temporaryDirectory,
        audioSession: VoiceAudioSessionControlling = SystemVoiceAudioSessionController(),
        fileManager: FileManager = .default,
        lowLevelFactory: LowLevelRecorderFactory? = nil,
        fileProtectionWriter: FileProtectionWriter? = nil
    ) {
        self.baseTempURL = baseTempURL
        self.audioSession = audioSession
        self.fileManager = fileManager
        self.lowLevelFactory = lowLevelFactory ?? { url, settings in
            try SystemAVAudioRecorderAdapter(url: url, settings: settings)
        }
        self.fileProtectionWriter = fileProtectionWriter ?? { url, protection in
            if !fileManager.fileExists(atPath: url.path) {
                fileManager.createFile(
                    atPath: url.path,
                    contents: nil,
                    attributes: [.protectionKey: protection]
                )
            } else {
                try? fileManager.setAttributes([.protectionKey: protection], ofItemAtPath: url.path)
            }
        }
    }

    public var isRecording: Bool {
        activeRecorder?.isRecording ?? false
    }

    public var currentMeterLevel: Float {
        guard let recorder = activeRecorder, recorder.isRecording else { return 0 }
        recorder.updateMeters()
        let power = recorder.averagePower(forChannel: 0)
        // Map [-60 dB, 0 dB] -> [0.0, 1.0]
        let clamped = max(-60.0, min(0.0, power))
        return (clamped + 60.0) / 60.0
    }

    public func startRecording() throws -> URL {
        if activeRecorder != nil {
            cancelRecording()
        }
        let url = try VoiceTempFileCleaner.makeNewRecordingURL(
            baseTempURL: baseTempURL,
            fileManager: fileManager
        )
        try audioSession.activateForRecording()
        do {
            try fileProtectionWriter(url, Self.requiredFileProtection)
            let recorder = try lowLevelFactory(url, Self.recordingSettings)
            recorder.isMeteringEnabled = true
            _ = recorder.prepareToRecord()
            guard recorder.record() else {
                throw VoiceASRError.audioFileUnavailable
            }
            // Re-apply protection attribute after recorder creates/touches the target file
            try? fileProtectionWriter(url, Self.requiredFileProtection)
            activeRecorder = recorder
            currentAudioURL = url
            return url
        } catch {
            audioSession.deactivateAfterRecording()
            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
            activeRecorder = nil
            currentAudioURL = nil
            throw error
        }
    }

    public func stopRecordingSynchronously() -> URL? {
        let url = currentAudioURL
        if let recorder = activeRecorder {
            recorder.stop()
        }
        activeRecorder = nil
        currentAudioURL = nil
        audioSession.deactivateAfterRecording()
        return url
    }

    public func cancelRecording() {
        let url = stopRecordingSynchronously()
        if let url {
            VoiceTempFileCleaner.deleteFileIfExists(url, fileManager: fileManager)
        }
    }
}
