#if DEBUG
import Foundation
import UIKit
import ACPClient

extension AppViewModel {
    /// Debug-only UI test fixture seeder triggered exclusively by `-w2-seed-json` / `-w2-seed-b64` / `W2_SEED_B64`.
    struct Wave2DebugSeedPayload: Decodable {
        struct SeedMessage: Decodable {
            let role: String
            let content: String
            let isError: Bool?
        }
        struct SeedSession: Decodable {
            let sessionId: String
            let title: String?
            let cwd: String?
            let updatedAtOffsetSeconds: Double?
            let isUnread: Bool?
            let messages: [SeedMessage]?
            let initialPromptText: String?
            let initialAttachedImageCount: Int?
            let seededVoiceState: String?
        }
        struct SeedProject: Decodable {
            let name: String
            let directories: [String]
        }
        struct SeedServer: Decodable {
            let id: UUID?
            let name: String
            let scheme: String
            let host: String
            let token: String?
            let workingDirectory: String
            let sessions: [SeedSession]?
            let projects: [SeedProject]?
        }
        struct VoiceScriptedOutcome: Decodable {
            let text: String?
            let error: String?
            let delayMs: Int?
        }
        struct VoiceScriptedConnectionOutcome: Decodable {
            let succeeded: Bool
            let latencyMs: Int?
            let errorBody: String?
        }
        struct VoiceDebugFixture: Decodable {
            let engine: String?
            let baseURL: String?
            let apiKey: String?
            let isVoiceBarVisible: Bool?
            let microphonePermission: String?
            let speechPermission: String?
            let scriptedTranscribeOutcomes: [VoiceScriptedOutcome]?
            let scriptedConnectionOutcomes: [VoiceScriptedConnectionOutcome]?
            let connectOnStartup: Bool?
        }
        let homeDisplayMode: String?
        let selectedServerIndex: Int?
        let devModeEnabled: Bool?
        let servers: [SeedServer]
        let voiceFixture: VoiceDebugFixture?
    }

    static func hasWave2DebugSeedLaunchRequest() -> Bool {
        let env = ProcessInfo.processInfo.environment
        if let b64 = env["W2_SEED_B64"], !b64.isEmpty {
            return true
        }
        let args = ProcessInfo.processInfo.arguments
        if let idx = args.firstIndex(of: "-w2-seed-b64"), idx + 1 < args.count {
            return true
        }
        if let idx = args.firstIndex(of: "-w2-seed-json"), idx + 1 < args.count {
            return true
        }
        return false
    }

    func applyWave2DebugSeedIfRequested() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        let seedData: Data? = {
            if let b64 = env["W2_SEED_B64"], !b64.isEmpty {
                return Data(base64Encoded: b64)
            }
            if let idx = args.firstIndex(of: "-w2-seed-b64"), idx + 1 < args.count {
                return Data(base64Encoded: args[idx + 1])
            }
            if let idx = args.firstIndex(of: "-w2-seed-json"), idx + 1 < args.count {
                return try? Data(contentsOf: URL(fileURLWithPath: args[idx + 1]))
            }
            return nil
        }()
        guard let data = seedData,
              let payload = try? JSONDecoder().decode(Wave2DebugSeedPayload.self, from: data) else {
            return
        }
        for existing in servers {
            deleteServer(existing.id)
        }

        if let voiceFixture = payload.voiceFixture {
            installDebugVoiceFixture(voiceFixture)
        }

        var seededIds: [UUID] = []
        let now = Date()
        for srv in payload.servers {
            let serverId = addServer(
                id: srv.id,
                name: srv.name,
                scheme: srv.scheme,
                host: srv.host,
                token: srv.token ?? "",
                workingDirectory: srv.workingDirectory
            )
            if let sessions = srv.sessions {
                for s in sessions {
                    let dt = now.addingTimeInterval(s.updatedAtOffsetSeconds ?? -60)
                    let seen = (s.isUnread == true) ? dt.addingTimeInterval(-300) : dt
                    storage.saveSession(
                        StoredSessionInfo(
                            sessionId: s.sessionId,
                            title: s.title,
                            cwd: s.cwd ?? srv.workingDirectory,
                            updatedAt: dt,
                            lastSeenServerUpdatedAt: seen
                        ),
                        forServerId: serverId
                    )
                    if let seedMessages = s.messages, !seedMessages.isEmpty {
                        let storedMessages: [StoredMessageInfo] = seedMessages.enumerated().map { idx, msg in
                            let role = ChatMessage.Role(rawValue: msg.role) ?? .user
                            let segments: [AssistantSegment] = (role == .assistant)
                                ? [AssistantSegment(kind: .message, text: msg.content)]
                                : []
                            let chatMsg = ChatMessage(
                                role: role,
                                content: msg.content,
                                isStreaming: false,
                                segments: segments,
                                isError: msg.isError ?? false
                            )
                            return chatMsg.toStoredInfo(createdAt: dt.addingTimeInterval(Double(idx)))
                        }
                        storage.saveMessages(storedMessages, forSessionId: s.sessionId, serverId: serverId)
                    }
                }
                storage.markUnreadBaselineInitialized(forServerId: serverId)
                serverViewModels[serverId]?.loadCachedSessions()
                serverViewModels[serverId]?.hydrateUnreadStateFromStorage()

                // Apply optional debug prompt text, attachments, and seeded voice state per session
                for s in sessions {
                    guard let svm = serverViewModels[serverId] else { continue }
                    let sessionVM = svm.sessionViewModel(for: s.sessionId)
                    if let initialPrompt = s.initialPromptText {
                        sessionVM.promptText = initialPrompt
                    }
                    if let imgCount = s.initialAttachedImageCount, imgCount > 0 {
                        sessionVM.setSupportsImageAttachment(true)
                        let pngData = Self.makeDebugSeedPNGData()
                        Task { @MainActor in
                            for _ in 0..<imgCount {
                                _ = await sessionVM.addImageAttachment(from: pngData)
                            }
                        }
                    }
                    if let rawVoiceState = s.seededVoiceState {
                        let target = VoiceSessionTarget(serverId: serverId, sessionId: s.sessionId)
                        if rawVoiceState == "interrupted",
                           let url = try? VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: voiceInputCoordinator.tempDirectoryURL) {
                            try? VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
                            voiceInputCoordinator.seedSessionState(
                                .interrupted(durationSeconds: 12.0, audioURL: url),
                                for: target
                            )
                        }
                    }
                }
            }
            if let projects = srv.projects {
                for proj in projects {
                    if let created = try? projectStore.createProject(
                        name: proj.name,
                        serverId: serverId,
                        initialDirectory: proj.directories.first
                    ) {
                        for extraDir in proj.directories.dropFirst() {
                            try? projectStore.bindDirectory(extraDir, toProjectId: created.id, serverId: serverId)
                        }
                    }
                }
            }
            seededIds.append(serverId)
        }

        if let rawMode = payload.homeDisplayMode, let mode = HomeDisplayMode(rawValue: rawMode) {
            setHomeDisplayMode(mode)
        }
        if let selIdx = payload.selectedServerIndex, selIdx >= 0, selIdx < seededIds.count {
            selectServer(seededIds[selIdx])
        } else if let firstId = seededIds.first {
            selectServer(firstId)
        }
        devModeEnabled = payload.devModeEnabled ?? true
        let shouldConnect = payload.voiceFixture?.connectOnStartup ?? (payload.voiceFixture == nil)
        if shouldConnect {
            connectAllServers()
        }
        objectWillChange.send()
    }

    private func installDebugVoiceFixture(_ fixture: Wave2DebugSeedPayload.VoiceDebugFixture) {
        let engine = fixture.engine.flatMap(VoiceASREngine.init(rawValue:)) ?? .apple
        let keychain = InMemoryVoiceKeychainStore()
        if let key = fixture.apiKey, engine.isNetworkEngine {
            try? keychain.saveKey(key, for: engine)
        }

        voiceInputCoordinator.isVoiceBarVisible = fixture.isVoiceBarVisible ?? true
        voiceInputCoordinator.selectedEngine = engine
        voiceInputCoordinator.preferences.customVocabulary = ""
        voiceInputCoordinator.preferences.doubaoEnableDDC = true
        for eng in VoiceASREngine.allCases where eng.isNetworkEngine {
            voiceInputCoordinator.preferences.setBaseURL(eng.defaultBaseURL, for: eng)
            voiceInputCoordinator.preferences.setModel(eng.defaultModel, for: eng)
        }
        if let customBase = fixture.baseURL, engine.isNetworkEngine {
            voiceInputCoordinator.preferences.setBaseURL(customBase, for: engine)
        }

        let micPerm = fixture.microphonePermission.flatMap(VoicePermissionStatus.init(rawValue:)) ?? .granted
        let speechPerm = fixture.speechPermission.flatMap(VoicePermissionStatus.init(rawValue:)) ?? .granted
        let permAuthorizer = DebugMockVoicePermissionAuthorizer(micStatus: micPerm, speechStatus: speechPerm)

        let tempDir = voiceInputCoordinator.tempDirectoryURL
        let provider = DebugScriptedVoiceASRProvider(
            transcribeOutcomes: fixture.scriptedTranscribeOutcomes ?? [],
            connectionOutcomes: fixture.scriptedConnectionOutcomes ?? []
        )

        voiceInputCoordinator.installDebugHarness(
            keychainStore: keychain,
            recorderFactory: { DebugMockVoiceAudioRecorder(baseTempURL: tempDir) },
            providerFactory: { provider },
            permissionAuthorizer: permAuthorizer
        )
    }

    private static func makeDebugSeedPNGData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 40))
        let image = renderer.image { ctx in
            UIColor.systemTeal.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
        }
        return image.pngData() ?? Data()
    }
}

private final class DebugMockVoiceAudioRecorder: VoiceAudioRecording {
    let baseTempURL: URL
    var isRecording: Bool = false
    var currentAudioURL: URL?
    var currentMeterLevel: Float = 0.55
    var onUnexpectedStop: (() -> Void)?

    init(baseTempURL: URL) {
        self.baseTempURL = baseTempURL
    }

    func startRecording() throws -> URL {
        let url = try VoiceTempFileCleaner.makeNewRecordingURL(baseTempURL: baseTempURL)
        try VoiceSilentAudioFixture.m4aData.write(to: url, options: .atomic)
        isRecording = true
        currentAudioURL = url
        return url
    }

    func stopRecordingSynchronously() -> URL? {
        isRecording = false
        let url = currentAudioURL
        currentAudioURL = nil
        return url
    }

    func cancelRecording() {
        isRecording = false
        if let url = currentAudioURL {
            VoiceTempFileCleaner.deleteFileIfExists(url)
        }
        currentAudioURL = nil
    }
}

private final class DebugMockVoicePermissionAuthorizer: VoicePermissionAuthorizing, @unchecked Sendable {
    let micStatus: VoicePermissionStatus
    let speechStatus: VoicePermissionStatus

    init(micStatus: VoicePermissionStatus, speechStatus: VoicePermissionStatus) {
        self.micStatus = micStatus
        self.speechStatus = speechStatus
    }

    func microphoneStatus() -> VoicePermissionStatus { micStatus }
    func requestMicrophonePermission() async -> Bool { micStatus == .granted }
    func speechRecognitionStatus() -> VoicePermissionStatus { speechStatus }
    func requestSpeechRecognitionPermission() async -> Bool { speechStatus == .granted }
}

private final class DebugScriptedVoiceASRProvider: VoiceASRProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var transcribeQueue: [AppViewModel.Wave2DebugSeedPayload.VoiceScriptedOutcome]
    private var connectionQueue: [AppViewModel.Wave2DebugSeedPayload.VoiceScriptedConnectionOutcome]

    init(
        transcribeOutcomes: [AppViewModel.Wave2DebugSeedPayload.VoiceScriptedOutcome],
        connectionOutcomes: [AppViewModel.Wave2DebugSeedPayload.VoiceScriptedConnectionOutcome]
    ) {
        self.transcribeQueue = transcribeOutcomes
        self.connectionQueue = connectionOutcomes
    }

    func supportsOnDeviceRecognition(for languageCode: String?) -> Bool { true }

    func transcribe(audioURL: URL, config: VoiceASRRequestConfig) async throws -> String {
        let next: AppViewModel.Wave2DebugSeedPayload.VoiceScriptedOutcome? = {
            lock.lock()
            defer { lock.unlock() }
            if transcribeQueue.isEmpty { return nil }
            if transcribeQueue.count == 1 { return transcribeQueue[0] }
            return transcribeQueue.removeFirst()
        }()

        if let delayMs = next?.delayMs, delayMs > 0 {
            try await Task.sleep(nanoseconds: UInt64(delayMs) * 1_000_000)
        }
        try Task.checkCancellation()

        if let errMsg = next?.error, !errMsg.isEmpty {
            throw VoiceASRError.network(errMsg)
        }
        return next?.text ?? "SwiftUI"
    }

    func testConnection(config: VoiceASRRequestConfig, storedKeys: [String]) async -> VoiceConnectionTestResult {
        let next: AppViewModel.Wave2DebugSeedPayload.VoiceScriptedConnectionOutcome? = {
            lock.lock()
            defer { lock.unlock() }
            if connectionQueue.isEmpty { return nil }
            if connectionQueue.count == 1 { return connectionQueue[0] }
            return connectionQueue.removeFirst()
        }()

        guard let next else {
            return VoiceConnectionTestResult(
                succeeded: true,
                latencyMs: 12,
                message: String(format: AppLocalization.localized("Connected (%lld ms)"), Int64(12))
            )
        }
        if next.succeeded {
            let ms = next.latencyMs ?? 15
            return VoiceConnectionTestResult(
                succeeded: true,
                latencyMs: ms,
                message: String(format: AppLocalization.localized("Connected (%lld ms)"), Int64(ms))
            )
        } else {
            let raw = next.errorBody ?? "HTTP 401 Unauthorized"
            let redacted = VoiceErrorRedactor.redact(
                raw,
                activeKey: config.apiKey,
                storedKeys: storedKeys
            )
            return VoiceConnectionTestResult(succeeded: false, latencyMs: nil, message: redacted)
        }
    }
}
#endif
