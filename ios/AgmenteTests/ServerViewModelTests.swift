import XCTest
import ImageIO
import UniformTypeIdentifiers
import ACP
import ACPClient
@testable import Agmente

@MainActor
final class ServerViewModelTests: XCTestCase {
    private final class TestCacheDelegate: ACPSessionCacheDelegate {
        var messages: [UUID: [String: [ChatMessage]]] = [:]
        var stopReasons: [UUID: [String: String]] = [:]

        func saveMessages(_ messages: [ChatMessage], for serverId: UUID, sessionId: String) {
            var serverMessages = self.messages[serverId] ?? [:]
            serverMessages[sessionId] = messages
            self.messages[serverId] = serverMessages
        }

        func loadMessages(for serverId: UUID, sessionId: String) -> [ChatMessage]? {
            messages[serverId]?[sessionId]
        }

        func saveStopReason(_ reason: String, for serverId: UUID, sessionId: String) {
            var serverReasons = stopReasons[serverId] ?? [:]
            serverReasons[sessionId] = reason
            stopReasons[serverId] = serverReasons
        }

        func loadStopReason(for serverId: UUID, sessionId: String) -> String? {
            stopReasons[serverId]?[sessionId]
        }

        func clearCache(for serverId: UUID, sessionId: String) {
            messages[serverId]?[sessionId] = nil
            stopReasons[serverId]?[sessionId] = nil
        }

        func clearCache(for serverId: UUID) {
            messages[serverId] = nil
            stopReasons[serverId] = nil
        }

        func migrateCache(serverId: UUID, from placeholderId: String, to resolvedId: String) {
            if let chat = messages[serverId]?[placeholderId], messages[serverId]?[resolvedId] == nil {
                messages[serverId, default: [:]][resolvedId] = chat
            }
            if let reason = stopReasons[serverId]?[placeholderId], stopReasons[serverId]?[resolvedId] == nil {
                stopReasons[serverId, default: [:]][resolvedId] = reason
            }
        }

        func hasCachedMessages(serverId: UUID, sessionId: String) -> Bool {
            messages[serverId]?[sessionId]?.isEmpty == false
        }

        func getLastMessagePreview(for serverId: UUID, sessionId: String) -> String? {
            messages[serverId]?[sessionId]?.last?.content
        }
    }

    private final class StorageBackedCacheDelegate: ACPSessionCacheDelegate {
        private let storage: SessionStorage
        var messages: [UUID: [String: [ChatMessage]]] = [:]
        var stopReasons: [UUID: [String: String]] = [:]

        init(storage: SessionStorage) {
            self.storage = storage
        }

        func saveMessages(_ messages: [ChatMessage], for serverId: UUID, sessionId: String) {
            var serverMessages = self.messages[serverId] ?? [:]
            serverMessages[sessionId] = messages
            self.messages[serverId] = serverMessages
        }

        func loadMessages(for serverId: UUID, sessionId: String) -> [ChatMessage]? {
            messages[serverId]?[sessionId]
        }

        func saveStopReason(_ reason: String, for serverId: UUID, sessionId: String) {
            var serverReasons = stopReasons[serverId] ?? [:]
            serverReasons[sessionId] = reason
            stopReasons[serverId] = serverReasons
        }

        func loadStopReason(for serverId: UUID, sessionId: String) -> String? {
            stopReasons[serverId]?[sessionId]
        }

        func clearCache(for serverId: UUID, sessionId: String) {
            messages[serverId]?[sessionId] = nil
            stopReasons[serverId]?[sessionId] = nil
        }

        func clearCache(for serverId: UUID) {
            messages[serverId] = nil
            stopReasons[serverId] = nil
        }

        func migrateCache(serverId: UUID, from placeholderId: String, to resolvedId: String) {
            if let chat = messages[serverId]?[placeholderId], messages[serverId]?[resolvedId] == nil {
                messages[serverId, default: [:]][resolvedId] = chat
            }
            if let reason = stopReasons[serverId]?[placeholderId], stopReasons[serverId]?[resolvedId] == nil {
                stopReasons[serverId, default: [:]][resolvedId] = reason
            }
        }

        func hasCachedMessages(serverId: UUID, sessionId: String) -> Bool {
            messages[serverId]?[sessionId]?.isEmpty == false
        }

        func getLastMessagePreview(for serverId: UUID, sessionId: String) -> String? {
            messages[serverId]?[sessionId]?.last?.content
        }
    }

    private final class RecordingWebSocketConnection: WebSocketConnection, @unchecked Sendable {
        private let lock = NSLock()
        private var events: [WebSocketEvent] = []
        private(set) var sentTexts: [String] = []

        func connect(headers: [String : String]) async throws {}

        func send(text: String) async throws {
            lock.lock()
            sentTexts.append(text)
            lock.unlock()
        }

        func receive() async throws -> WebSocketEvent {
            while true {
                lock.lock()
                if !events.isEmpty {
                    let event = events.removeFirst()
                    lock.unlock()
                    return event
                }
                lock.unlock()
                try await Task.sleep(nanoseconds: 1_000_000)
            }
        }

        func close() async {}
        func ping() async throws {}

        func enqueue(_ event: WebSocketEvent) {
            lock.lock()
            events.append(event)
            lock.unlock()
        }

        func sentTextsSnapshot() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return sentTexts
        }
    }

    private struct RecordingWebSocketProvider: WebSocketProviding, @unchecked Sendable {
        let connection: RecordingWebSocketConnection

        func makeConnection(url: URL) -> WebSocketConnection {
            connection
        }
    }

    private func extractRequest(from text: String) throws -> [String: Any] {
        let data = try XCTUnwrap(text.data(using: .utf8))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func sentRequests(connection: RecordingWebSocketConnection) -> [[String: Any]] {
        connection.sentTextsSnapshot().compactMap { text in
            try? extractRequest(from: text)
        }
    }

    private func hasSentRequest(connection: RecordingWebSocketConnection, method: String) -> Bool {
        sentRequests(connection: connection).contains { request in
            request["method"] as? String == method
        }
    }

    private func waitForSentRequest(
        connection: RecordingWebSocketConnection,
        method: String,
        attempts: Int = 200
    ) async -> [String: Any]? {
        for _ in 0..<attempts {
            if let request = sentRequests(connection: connection).first(where: { $0["method"] as? String == method }) {
                return request
            }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return nil
    }

    private func enqueueResponse(id: Int, result: ACP.Value, on connection: RecordingWebSocketConnection) throws {
        let response = ACPWireMessage.response(.init(id: .int(id), result: result))
        let data = try JSONEncoder().encode(response)
        let text = String(decoding: data, as: UTF8.self)
        connection.enqueue(.text(text))
    }

    private func enqueueError(id: Int, error: ACPError, on connection: RecordingWebSocketConnection) throws {
        let response = ACPWireMessage.response(.init(id: .int(id), error: error))
        let data = try JSONEncoder().encode(response)
        let text = String(decoding: data, as: UTF8.self)
        connection.enqueue(.text(text))
    }

    private func makeStoredServer(id: UUID, workingDirectory: String = "/tmp") -> ACPServerConfiguration {
        ACPServerConfiguration(
            id: id,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: workingDirectory
        )
    }

    func testPendingWorkingDirectoryUpdateFlowsIntoSessionCreationAndPrompt() async throws {
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(id: initId, result: .object(["status": .string("ok")]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let storage = SessionStorage.inMemory()
        let cacheDelegate = TestCacheDelegate()
        let serverId = UUID()
        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/default",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: cacheDelegate,
            storage: storage
        )

        serverViewModel.sendNewSession()
        let placeholderId = try XCTUnwrap(serverViewModel.selectedSessionId)
        XCTAssertTrue(serverViewModel.isPendingSession)

        serverViewModel.updatePendingSessionWorkingDirectory("/tmp/custom-project")

        Task {
            guard let newSessionRequest = await self.waitForSentRequest(connection: connection, method: "session/new"),
                  let newSessionId = newSessionRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(
                id: newSessionId,
                result: .object([
                    "sessionId": .string("server-session-123"),
                    "cwd": .string("/tmp/custom-project")
                ]),
                on: connection
            )

            guard let promptRequest = await self.waitForSentRequest(connection: connection, method: "session/prompt"),
                  let promptId = promptRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(
                id: promptId,
                result: .object(["stopReason": .string("end_turn")]),
                on: connection
            )
        }

        serverViewModel.sendPrompt(promptText: "hello", images: [])

        let newSessionRequestMaybe = await waitForSentRequest(connection: connection, method: "session/new")
        let newSessionRequest = try XCTUnwrap(newSessionRequestMaybe)
        let newSessionParams = try XCTUnwrap(newSessionRequest["params"] as? [String: Any])
        XCTAssertEqual(newSessionParams["cwd"] as? String, "/tmp/custom-project")

        let promptRequestMaybe = await waitForSentRequest(connection: connection, method: "session/prompt")
        let promptRequest = try XCTUnwrap(promptRequestMaybe)
        let promptParams = try XCTUnwrap(promptRequest["params"] as? [String: Any])
        XCTAssertEqual(promptParams["sessionId"] as? String, "server-session-123")
        XCTAssertNotEqual(promptParams["sessionId"] as? String, placeholderId)
        XCTAssertFalse(hasSentRequest(connection: connection, method: "session/load"))

        let currentMessages = try XCTUnwrap(serverViewModel.currentSessionViewModel?.chatMessages)
        XCTAssertEqual(currentMessages.first?.content, "hello")
        XCTAssertEqual(cacheDelegate.messages[serverId]?["server-session-123"]?.first?.content, "hello")
        XCTAssertNil(cacheDelegate.messages[serverId]?[placeholderId])
    }

    func testFreshlyCreatedEmptySessionDoesNotTriggerSessionLoad() async throws {
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(id: initId, result: .object(["status": .string("ok")]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let serverViewModel = ServerViewModel(
            id: UUID(),
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: TestCacheDelegate(),
            storage: SessionStorage.inMemory()
        )

        Task {
            guard let newSessionRequest = await self.waitForSentRequest(connection: connection, method: "session/new"),
                  let newSessionId = newSessionRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(
                id: newSessionId,
                result: .object([
                    "sessionId": .string("server-session-empty"),
                    "cwd": .string("/tmp")
                ]),
                on: connection
            )
        }

        serverViewModel.sendNewSession()

        let newSessionRequestMaybe = await waitForSentRequest(connection: connection, method: "session/new")
        _ = try XCTUnwrap(newSessionRequestMaybe)

        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(serverViewModel.sessionId, "server-session-empty")
        XCTAssertEqual(serverViewModel.lastLoadedSession, "server-session-empty")
        XCTAssertTrue(manager.isSessionMaterialized("server-session-empty"))
        XCTAssertFalse(hasSentRequest(connection: connection, method: "session/load"))

        serverViewModel.openSession("server-session-empty")

        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(hasSentRequest(connection: connection, method: "session/load"))
    }

    func testFailedSessionCreationDoesNotSendPromptForPlaceholderSession() async throws {
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(id: initId, result: .object(["status": .string("ok")]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let serverViewModel = ServerViewModel(
            id: UUID(),
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/Users/penlv/Code/Agmente-oss",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: TestCacheDelegate(),
            storage: SessionStorage.inMemory()
        )

        serverViewModel.sendNewSession()

        Task {
            guard let newSessionRequest = await self.waitForSentRequest(connection: connection, method: "session/new"),
                  let newSessionId = newSessionRequest["id"] as? Int else {
                return
            }
            try? self.enqueueError(
                id: newSessionId,
                error: .serverError(code: -32603, message: "Directory does not exist or cannot be accessed"),
                on: connection
            )
        }

        serverViewModel.sendPrompt(promptText: "hello", images: [])

        let newSessionRequestMaybe = await waitForSentRequest(connection: connection, method: "session/new")
        _ = try XCTUnwrap(newSessionRequestMaybe)

        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertEqual(serverViewModel.sessionId, "")
        XCTAssertNil(serverViewModel.selectedSessionId)
        XCTAssertFalse(hasSentRequest(connection: connection, method: "session/prompt"))
    }

    func testResolvedSessionReplacesPlaceholderInStorageAndPersistsTranscript() async throws {
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(id: initId, result: .object(["status": .string("ok")]), on: connection)
        }

        let didInitialize = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(didInitialize)

        let serverId = UUID()
        let storage = SessionStorage.inMemory()
        storage.saveServer(makeStoredServer(id: serverId))
        let cacheDelegate = StorageBackedCacheDelegate(storage: storage)
        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: cacheDelegate,
            storage: storage
        )

        Task {
            guard let newSessionRequest = await self.waitForSentRequest(connection: connection, method: "session/new"),
                  let newSessionId = newSessionRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(
                id: newSessionId,
                result: .object([
                    "sessionId": .string("copilot-session-1"),
                    "cwd": .string("/tmp")
                ]),
                on: connection
            )

            guard let promptRequest = await self.waitForSentRequest(connection: connection, method: "session/prompt"),
                  let promptId = promptRequest["id"] as? Int else {
                return
            }
            try? self.enqueueResponse(
                id: promptId,
                result: .object(["stopReason": .string("end_turn")]),
                on: connection
            )
        }

        serverViewModel.sendNewSession()
        let placeholderId = try XCTUnwrap(serverViewModel.selectedSessionId)

        serverViewModel.sendPrompt(promptText: "hello from copilot", images: [])
        try await Task.sleep(nanoseconds: 200_000_000)

        let storedSessions = storage.fetchSessions(forServerId: serverId)
        XCTAssertEqual(storedSessions.map(\.sessionId), ["copilot-session-1"])
        XCTAssertFalse(storedSessions.contains(where: { $0.sessionId == placeholderId }))

        let storedMessages = storage.fetchMessages(forSessionId: "copilot-session-1", serverId: serverId)
        XCTAssertEqual(storedMessages.first?.content, "hello from copilot")
        XCTAssertTrue(storage.fetchMessages(forSessionId: placeholderId, serverId: serverId).isEmpty)
    }

    func testCachedSessionsReopenFromStorageForLoadCapableAgents() async throws {
        let serverId = UUID()
        let storage = SessionStorage.inMemory()
        storage.saveServer(makeStoredServer(id: serverId))
        storage.saveSession(
            StoredSessionInfo(
                sessionId: "copilot-session-1",
                title: "hello from copilot",
                cwd: "/tmp",
                updatedAt: Date()
            ),
            forServerId: serverId
        )
        let restoredSnapshot = [ChatMessage(role: .user, content: "hello from copilot", isStreaming: false)]
        storage.saveMessages(
            restoredSnapshot.map { $0.toStoredInfo() },
            forSessionId: "copilot-session-1",
            serverId: serverId
        )

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        let cacheDelegate = StorageBackedCacheDelegate(storage: storage)

        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { nil },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: cacheDelegate,
            storage: storage
        )

        serverViewModel.fetchSessionList()

        XCTAssertEqual(serverViewModel.sessionSummaries.map(\.id), ["copilot-session-1"])

        serverViewModel.openSession("copilot-session-1")

        let restoredMessages = try XCTUnwrap(serverViewModel.currentSessionViewModel?.chatMessages)
        XCTAssertEqual(restoredMessages.first?.content, "hello from copilot")
    }

    // MARK: - Session Re-materialization Tests

    func testOpenStoredSessionSendsSessionLoadWhenAgentSupportsIt() async throws {
        // Simulates: app restart with a persisted session, agent supports session/load.
        // The session is in Core Data but NOT materialized on the server.
        // openSession should call session/load to re-materialize.
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        // Initialize with loadSession: true
        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else { return }
            try? self.enqueueResponse(id: initId, result: .object([
                "protocolVersion": .number(1),
                "agentCapabilities": .object([
                    "loadSession": .bool(true)
                ])
            ]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let serverId = UUID()
        let storage = SessionStorage.inMemory()
        storage.saveServer(makeStoredServer(id: serverId))
        storage.saveSession(
            StoredSessionInfo(sessionId: "stale-session-1", title: "old chat", cwd: "/tmp", updatedAt: Date()),
            forServerId: serverId
        )
        storage.saveMessages(
            [ChatMessage(role: .user, content: "old message", isStreaming: false).toStoredInfo()],
            forSessionId: "stale-session-1",
            serverId: serverId
        )

        let cacheDelegate = StorageBackedCacheDelegate(storage: storage)
        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: cacheDelegate,
            storage: storage
        )

        // Set agentInfo so canLoadSession() reads the real capability
        serverViewModel.updateAgentInfo(AgentProfile(
            id: nil, name: "test-agent", title: "Test", version: "1.0",
            description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: true)
        ))

        serverViewModel.fetchSessionList()
        XCTAssertFalse(manager.isSessionMaterialized("stale-session-1"))

        // Enqueue response for session/load
        Task {
            guard let loadRequest = await self.waitForSentRequest(connection: connection, method: "session/load"),
                  let loadId = loadRequest["id"] as? Int else { return }
            try? self.enqueueResponse(id: loadId, result: .object([:]), on: connection)
        }

        serverViewModel.openSession("stale-session-1")

        // Verify session/load was sent with the correct session ID
        let loadRequest = await waitForSentRequest(connection: connection, method: "session/load")
        XCTAssertNotNil(loadRequest, "session/load should be sent for a stored but non-materialized session")
        if let params = loadRequest?["params"] as? [String: Any] {
            XCTAssertEqual(params["sessionId"] as? String, "stale-session-1")
        }
    }

    func testOpenStoredSessionSkipsLoadWhenAgentDoesNotSupportIt() async throws {
        // Agent without session/load capability — should NOT call session/load,
        // just show cached messages.
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else { return }
            try? self.enqueueResponse(id: initId, result: .object([
                "protocolVersion": .number(1),
                "agentCapabilities": .object([
                    "loadSession": .bool(false)
                ])
            ]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let serverId = UUID()
        let storage = SessionStorage.inMemory()
        storage.saveServer(makeStoredServer(id: serverId))
        storage.saveSession(
            StoredSessionInfo(sessionId: "stale-session-2", title: "old chat", cwd: "/tmp", updatedAt: Date()),
            forServerId: serverId
        )
        storage.saveMessages(
            [ChatMessage(role: .user, content: "cached msg", isStreaming: false).toStoredInfo()],
            forSessionId: "stale-session-2",
            serverId: serverId
        )

        let cacheDelegate = StorageBackedCacheDelegate(storage: storage)
        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: cacheDelegate,
            storage: storage
        )

        serverViewModel.updateAgentInfo(AgentProfile(
            id: nil, name: "test-agent", title: "Test", version: "1.0",
            description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: false)
        ))

        serverViewModel.fetchSessionList()
        serverViewModel.openSession("stale-session-2")

        try await Task.sleep(nanoseconds: 100_000_000)

        XCTAssertFalse(hasSentRequest(connection: connection, method: "session/load"),
                       "session/load must NOT be sent when agent doesn't support it")

        let messages = try XCTUnwrap(serverViewModel.currentSessionViewModel?.chatMessages)
        XCTAssertFalse(messages.isEmpty, "Cached messages should still be shown")
    }

    func testSendPromptPreflightCallsSessionLoadForNonMaterializedSession() async throws {
        // Simulates: session is active but not materialized (e.g., openSession
        // didn't fire load, or connection was lost and restored). sendPrompt
        // should call session/load before session/prompt.
        let connection = RecordingWebSocketConnection()
        let provider = RecordingWebSocketProvider(connection: connection)
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: provider
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suiteName = "ServerViewModelTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)

        Task {
            guard let initRequest = await self.waitForSentRequest(connection: connection, method: "initialize"),
                  let initId = initRequest["id"] as? Int else { return }
            try? self.enqueueResponse(id: initId, result: .object([
                "protocolVersion": .number(1),
                "agentCapabilities": .object([
                    "loadSession": .bool(true)
                ])
            ]), on: connection)
        }

        let initialized = await manager.initializeAndWait(
            payload: ACPInitializationPayload(clientName: "Agmente iOS", clientVersion: "0.1.0")
        )
        XCTAssertTrue(initialized)

        let serverId = UUID()
        let storage = SessionStorage.inMemory()
        storage.saveServer(makeStoredServer(id: serverId))

        let serverViewModel = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: TestCacheDelegate(),
            storage: storage
        )

        serverViewModel.updateAgentInfo(AgentProfile(
            id: nil, name: "test-agent", title: "Test", version: "1.0",
            description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: true)
        ))

        // Manually set active session without materializing it — simulates
        // a session that was set up without going through the normal create flow.
        serverViewModel.setActiveSession("orphaned-session-1")
        XCTAssertFalse(manager.isSessionMaterialized("orphaned-session-1"))

        // Enqueue responses for session/load then session/prompt
        Task {
            guard let loadRequest = await self.waitForSentRequest(connection: connection, method: "session/load"),
                  let loadId = loadRequest["id"] as? Int else { return }
            try? self.enqueueResponse(id: loadId, result: .object([:]), on: connection)

            guard let promptRequest = await self.waitForSentRequest(connection: connection, method: "session/prompt"),
                  let promptId = promptRequest["id"] as? Int else { return }
            try? self.enqueueResponse(
                id: promptId,
                result: .object(["stopReason": .string("end_turn")]),
                on: connection
            )
        }

        serverViewModel.sendPrompt(promptText: "hello after restart", images: [])

        // Wait for both requests
        let loadReq = await waitForSentRequest(connection: connection, method: "session/load")
        let promptReq = await waitForSentRequest(connection: connection, method: "session/prompt")
        XCTAssertNotNil(loadReq, "session/load preflight should fire for non-materialized session")
        XCTAssertNotNil(promptReq, "session/prompt should follow session/load")

        // Verify ordering: session/load comes before session/prompt
        let allRequests = sentRequests(connection: connection)
        let methods = allRequests.compactMap { $0["method"] as? String }
        if let loadIdx = methods.firstIndex(of: "session/load"),
           let promptIdx = methods.firstIndex(of: "session/prompt") {
            XCTAssertLessThan(loadIdx, promptIdx,
                              "session/load must be sent before session/prompt")
        }

        // Verify session is now materialized
        XCTAssertTrue(manager.isSessionMaterialized("orphaned-session-1"))
    }

    // MARK: - V5_TD7_ImageCompressionAndPayloadGateTests (AC-18 ~ AC-22)

    private func makeHighEntropyCGImage(width: Int, height: Int, withAlpha: Bool) throws -> CGImage {
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        var state: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(width &* 31 &+ height)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            pixels[i] = UInt8((state >> 24) & 0xFF)
            pixels[i + 1] = UInt8((state >> 32) & 0xFF)
            pixels[i + 2] = UInt8((state >> 40) & 0xFF)
            pixels[i + 3] = withAlpha ? UInt8(128 + ((state >> 48) & 0x7F)) : 255
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo: CGBitmapInfo = withAlpha
            ? CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
            : CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue)
        let provider = try XCTUnwrap(CGDataProvider(data: Data(pixels) as CFData))
        return try XCTUnwrap(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo,
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )
        )
    }

    private func encodeImageData(
        _ cgImage: CGImage,
        utType: UTType,
        exifOrientation: Int? = nil
    ) throws -> Data {
        let data = NSMutableData()
        let destination = try XCTUnwrap(
            CGImageDestinationCreateWithData(data, utType.identifier as CFString, 1, nil)
        )
        var properties: [CFString: Any] = [:]
        if let exifOrientation {
            properties[kCGImagePropertyOrientation] = exifOrientation
        }
        CGImageDestinationAddImage(destination, cgImage, properties.isEmpty ? nil : properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func decodePixelSize(fromBase64 base64: String) throws -> (width: Int, height: Int, data: Data) {
        let raw = try XCTUnwrap(Data(base64Encoded: base64))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(raw as CFData, nil))
        let cg = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        return (cg.width, cg.height, raw)
    }

    func testAC18_ImageProcessorDownscalesHighEntropyInputsTo1xJPEG08AndNormalizesEXIF() throws {
        XCTAssertEqual(ImageProcessor.maxDimension, 1600)
        XCTAssertEqual(ImageProcessor.jpegQuality, 0.8, accuracy: 0.0001)
        XCTAssertEqual(ImageProcessor.maxAttachments, 5)

        // 1. 1290x2796px RGBA PNG raw Data
        let portraitCG = try makeHighEntropyCGImage(width: 1290, height: 2796, withAlpha: true)
        let portraitPNG = try encodeImageData(portraitCG, utType: .png)
        let out1 = try XCTUnwrap(ImageProcessor.processImageData(portraitPNG))

        // 2. 3840x2160px 4K landscape PNG raw Data
        let fourKCG = try makeHighEntropyCGImage(width: 3840, height: 2160, withAlpha: false)
        let fourKPNG = try encodeImageData(fourKCG, utType: .png)
        let out2 = try XCTUnwrap(ImageProcessor.processImageData(fourKPNG))

        // 3. 2400x1200px with EXIF orientation 6 (.right, 90deg rotation -> oriented height > width)
        let rotatedCG = try makeHighEntropyCGImage(width: 2400, height: 1200, withAlpha: false)
        let rotatedJPEG = try encodeImageData(rotatedCG, utType: .jpeg, exifOrientation: 6)
        let out3 = try XCTUnwrap(ImageProcessor.processImageData(rotatedJPEG))

        // 4. @3x UIImage with real pixels 1290x2796px
        let uiImage3x = UIImage(cgImage: portraitCG, scale: 3.0, orientation: .up)
        let out4 = try XCTUnwrap(ImageProcessor.processImage(uiImage3x))

        for (label, att) in [("alpha-1290x2796", out1), ("4k-3840x2160", out2), ("exif-rot", out3), ("uiimage-3x", out4)] {
            XCTAssertEqual(att.mimeType, "image/jpeg", "\(label): must output image/jpeg")
            XCTAssertEqual(att.image.scale, 1.0, accuracy: 0.001, "\(label): must lock @1x scale")
            let decoded = try decodePixelSize(fromBase64: att.base64Data)
            XCTAssertLessThanOrEqual(max(decoded.width, decoded.height), 1600, "\(label): longest real pixel side <= 1600")
            let reencoded08 = try XCTUnwrap(att.image.jpegData(compressionQuality: 0.8))
            XCTAssertEqual(decoded.data, reencoded08, "\(label): must encode at exact jpegQuality 0.8")
            let losslessPNG = try XCTUnwrap(att.image.pngData())
            XCTAssertLessThan(decoded.data.count * 2, losslessPNG.count, "\(label): JPEG must be < 1/2 lossless PNG bytes")
        }

        // 4K 16:9 exact proportional downscale check: 1600x900 ± 1px
        let fourKDecoded = try decodePixelSize(fromBase64: out2.base64Data)
        XCTAssertLessThanOrEqual(abs(fourKDecoded.width - 1600), 1)
        XCTAssertLessThanOrEqual(abs(fourKDecoded.height - 900), 1)

        // EXIF 90deg rotation normalized -> width < height
        let rotDecoded = try decodePixelSize(fromBase64: out3.base64Data)
        XCTAssertLessThan(rotDecoded.width, rotDecoded.height, "EXIF orientation 6 must normalize to portrait (width < height)")
        XCTAssertLessThanOrEqual(abs(rotDecoded.height - 1600), 1)
        XCTAssertLessThanOrEqual(abs(rotDecoded.width - 800), 1)
    }

    func testAC19_ImageProcessorNeverUpscalesSmallImagesAcrossBothEntryPoints() throws {
        let smallCG = try makeHighEntropyCGImage(width: 400, height: 300, withAlpha: false)
        let smallData = try encodeImageData(smallCG, utType: .png)
        let smallUIImage3x = UIImage(cgImage: smallCG, scale: 3.0, orientation: .up)

        let fromData = try XCTUnwrap(ImageProcessor.processImageData(smallData))
        let fromUIImage = try XCTUnwrap(ImageProcessor.processImage(smallUIImage3x))

        for (label, att) in [("data", fromData), ("uiimage-3x", fromUIImage)] {
            XCTAssertEqual(att.mimeType, "image/jpeg", "\(label)")
            XCTAssertEqual(att.image.scale, 1.0, accuracy: 0.001, "\(label)")
            let decoded = try decodePixelSize(fromBase64: att.base64Data)
            XCTAssertEqual(decoded.width, 400, "\(label): must preserve exact 400px width without upscaling")
            XCTAssertEqual(decoded.height, 300, "\(label): must preserve exact 300px height without upscaling")
        }
    }

    private func makeDummyAttachment(base64ByteCount: Int) -> ImageAttachment {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let img = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2), format: format).image { ctx in
            UIColor.blue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        return ImageAttachment(
            id: UUID(),
            image: img,
            mimeType: "image/jpeg",
            base64Data: String(repeating: "A", count: base64ByteCount),
            originalSize: base64ByteCount
        )
    }

    func testAC20_PreSend12MBGateRejectsOverLimitSynchronouslyPreservingDraftAndZeroSend() async throws {
        XCTAssertEqual(ImageProcessor.maxPromptPayloadBytes, 12_582_912)
        XCTAssertEqual(ImageProcessor.fixedJsonEnvelopeOverheadBytes, 1024)

        let connection = RecordingWebSocketConnection()
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: RecordingWebSocketProvider(connection: connection)
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suite = "TD7_AC20.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)
        manager.markSessionMaterialized("sess-ac20")

        let storage = SessionStorage.inMemory()
        let serverId = UUID()
        storage.saveServer(makeStoredServer(id: serverId))
        let serverVM = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: TestCacheDelegate(),
            storage: storage
        )
        serverVM.updateAgentInfo(AgentProfile(
            id: nil, name: "test", title: "Test", version: "1.0", description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: true, promptCapabilities: .init(image: true))
        ))
        serverVM.setActiveSession("sess-ac20")
        let sessionVM = try XCTUnwrap(serverVM.currentSessionViewModel)

        let expectedAlert = AppLocalization.localized(
            "Message and images exceed the 12 MB size limit. Please remove some images and try again."
        )

        // Group 1: Multi-image accumulation == 12,582,913 bytes (12 MB + 1B)
        let text1 = "Hi" // 2 bytes
        let remaining1 = ImageProcessor.maxPromptPayloadBytes + 1 - ImageProcessor.fixedJsonEnvelopeOverheadBytes - text1.utf8.count
        let img1a = makeDummyAttachment(base64ByteCount: remaining1 / 2)
        let img1b = makeDummyAttachment(base64ByteCount: remaining1 - remaining1 / 2)
        XCTAssertEqual(ImageProcessor.estimatedPromptPayloadBytes(text: text1, images: [img1a, img1b]), 12_582_913)

        sessionVM.promptText = text1
        sessionVM.replaceAttachments([img1a, img1b])
        let accepted1 = serverVM.submitPrompt(promptText: text1, images: [img1a, img1b])
        XCTAssertFalse(accepted1, "AC-20: multi-image 12MB+1B must synchronously return false")
        XCTAssertEqual(sessionVM.promptText, text1, "AC-20: draft text must be preserved")
        XCTAssertEqual(sessionVM.attachedImages.count, 2, "AC-20: attached images must be preserved")
        XCTAssertEqual(sessionVM.chatMessages.count, 0, "AC-20: chatMessages must gain 0 entries")
        XCTAssertEqual(sessionVM.payloadSizeErrorMessage, expectedAlert)

        // Group 2: Single image + long text == 12,582,913 bytes (12 MB + 1B)
        let longText = String(repeating: "x", count: 50_000)
        let remaining2 = ImageProcessor.maxPromptPayloadBytes + 1 - ImageProcessor.fixedJsonEnvelopeOverheadBytes - longText.utf8.count
        let img2 = makeDummyAttachment(base64ByteCount: remaining2)
        XCTAssertEqual(ImageProcessor.estimatedPromptPayloadBytes(text: longText, images: [img2]), 12_582_913)

        sessionVM.promptText = longText
        sessionVM.replaceAttachments([img2])
        let accepted2 = serverVM.submitPrompt(promptText: longText, images: [img2])
        XCTAssertFalse(accepted2, "AC-20: single image + long text 12MB+1B must synchronously return false")
        XCTAssertEqual(sessionVM.promptText, longText)
        XCTAssertEqual(sessionVM.attachedImages.count, 1)
        XCTAssertEqual(sessionVM.chatMessages.count, 0)
        XCTAssertEqual(sessionVM.payloadSizeErrorMessage, expectedAlert)

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(
            sentRequests(connection: connection).filter { ($0["method"] as? String) == "session/prompt" }.count,
            0,
            "AC-20: sendPrompt must be called 0 times"
        )
        await service.disconnect()
    }

    func testAC21_PreSend12MBGateAllowsExactUpperBound12582912Bytes() async throws {
        let connection = RecordingWebSocketConnection()
        let client = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://localhost:1234")!, pingInterval: nil),
            socketProvider: RecordingWebSocketProvider(connection: connection)
        )
        let service = ACPService(client: client)
        try await service.connect()

        let suite = "TD7_AC21.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let manager = ACPClientManager(defaults: defaults, shouldStartNetworkMonitoring: false)
        manager.setServiceForTesting(service)
        Task {
            if let initReq = await self.waitForSentRequest(connection: connection, method: "initialize"),
               let initId = initReq["id"] as? Int {
                try? self.enqueueResponse(id: initId, result: .object([
                    "protocolVersion": .int(1),
                    "agentCapabilities": .object([
                        "loadSession": .bool(true),
                        "promptCapabilities": .object(["image": .bool(true)]),
                    ]),
                ]), on: connection)
            }
        }
        let initOk = await manager.initializeAndWait(payload: ACPInitializationPayload(protocolVersion: 1, clientName: "Agmente iOS", clientVersion: "0.1.0", clientCapabilities: [:]))
        XCTAssertTrue(initOk)
        manager.markSessionMaterialized("sess-ac21")

        let storage = SessionStorage.inMemory()
        let serverId = UUID()
        storage.saveServer(makeStoredServer(id: serverId))
        let serverVM = ServerViewModel(
            id: serverId,
            name: "Local",
            scheme: "ws",
            host: "localhost:1234",
            token: "",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { manager.service },
            append: { _ in },
            logWire: { _, _ in },
            cacheDelegate: TestCacheDelegate(),
            storage: storage
        )
        serverVM.updateAgentInfo(AgentProfile(
            id: nil, name: "test", title: "Test", version: "1.0", description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: true, promptCapabilities: .init(image: true))
        ))
        serverVM.setActiveSession("sess-ac21")
        let sessionVM = try XCTUnwrap(serverVM.currentSessionViewModel)

        let text = "ok" // 2 bytes
        let exactImgBytes = ImageProcessor.maxPromptPayloadBytes - ImageProcessor.fixedJsonEnvelopeOverheadBytes - text.utf8.count
        let img = makeDummyAttachment(base64ByteCount: exactImgBytes)
        XCTAssertEqual(ImageProcessor.estimatedPromptPayloadBytes(text: text, images: [img]), 12_582_912)

        let accepted = serverVM.submitPrompt(promptText: text, images: [img])
        XCTAssertTrue(accepted, "AC-21: exact 12,582,912B boundary must synchronously return true")
        XCTAssertNil(sessionVM.payloadSizeErrorMessage)

        let promptReq = await waitForSentRequest(connection: connection, method: "session/prompt")
        XCTAssertNotNil(promptReq, "AC-21: async sendPrompt must fire once")
        if let promptId = promptReq?["id"] as? Int {
            try enqueueResponse(id: promptId, result: .object(["stopReason": .string("end_turn")]), on: connection)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(
            sentRequests(connection: connection).filter { ($0["method"] as? String) == "session/prompt" }.count,
            1
        )
        await service.disconnect()
    }

    func testAC22_Close1009ClearsClientTurnIdShowsDedicatedLimitErrorAndPreventsReconnectDoubleError() async throws {
        let suite = "TD7_AC22.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }

        let storage = SessionStorage.inMemory()
        let conn1 = RecordingWebSocketConnection()
        let conn2 = RecordingWebSocketConnection()
        var nextIndex = 0
        final class QueueProvider: WebSocketProviding, @unchecked Sendable {
            private let lock = NSLock()
            private let items: [RecordingWebSocketConnection]
            private var idx = 0
            init(_ items: [RecordingWebSocketConnection]) { self.items = items }
            func makeConnection(url: URL) -> WebSocketConnection {
                lock.lock()
                defer { lock.unlock() }
                let c = items[min(idx, items.count - 1)]
                idx += 1
                return c
            }
        }
        let provider = QueueProvider([conn1, conn2])

        let appVM = AppViewModel(
            storage: storage,
            defaults: defaults,
            defaultSlotServiceFactory: { config, encoder in
                let client = ACPClient(configuration: config, socketProvider: provider, logger: NoOpLogger(), encoder: encoder)
                return ACPService(client: client)
            },
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false
        )
        appVM.addServer(name: "S1009", scheme: "ws", host: "127.0.0.1:18222", token: "tok", workingDirectory: "/tmp")
        let serverId = try XCTUnwrap(appVM.selectedServerId)
        let serverVM = try XCTUnwrap(appVM.serverViewModels[serverId])

        let client1 = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://127.0.0.1:18222")!, pingInterval: nil),
            socketProvider: RecordingWebSocketProvider(connection: conn1)
        )
        let service1 = ACPService(client: client1)
        try await service1.connect()
        appVM.setServiceForTesting(service1, for: serverId)
        Task {
            if let initReq = await self.waitForSentRequest(connection: conn1, method: "initialize"),
               let initId = initReq["id"] as? Int {
                try? self.enqueueResponse(id: initId, result: .object([
                    "protocolVersion": .int(1),
                    "agentCapabilities": .object([
                        "loadSession": .bool(true),
                        "promptCapabilities": .object(["image": .bool(true)]),
                    ]),
                ]), on: conn1)
            }
        }
        let initOk = await appVM.initializeAndWait()
        XCTAssertTrue(initOk)
        serverVM.updateAgentInfo(AgentProfile(
            id: nil, name: "test", title: "Test", version: "1.0", description: nil, modes: [],
            capabilities: AgentCapabilityState(loadSession: true, promptCapabilities: .init(image: true))
        ))
        appVM.slotConnectionManager(for: serverId).markSessionMaterialized("sess-1009")
        serverVM.setActiveSession("sess-1009")
        let sessionVM = try XCTUnwrap(serverVM.currentSessionViewModel)

        let accepted = serverVM.submitPrompt(promptText: "Large payload", images: [])
        XCTAssertTrue(accepted)
        _ = await waitForSentRequest(connection: conn1, method: "session/prompt")

        // Simulate WebSocket 1009 close frame from server
        conn1.enqueue(.closed(WebSocketCloseReason(code: 1009, reason: "Message too big")))

        let expected1009Message = AppLocalization.localized(
            "Message exceeded the server size limit. Please remove some images and try again."
        )
        for _ in 0..<100 {
            if !sessionVM.failedDeliveriesByMessageId.isEmpty { break }
            try await Task.sleep(nanoseconds: 15_000_000)
        }

        XCTAssertNil(appVM.syncCoordinator.pendingClientTurnIds[serverId]?["sess-1009"], "AC-22: pendingClientTurnId must be cleared immediately on 1009")
        XCTAssertEqual(sessionVM.failedDeliveriesByMessageId.count, 1)
        let errorBubblesBeforeReconnect = sessionVM.chatMessages.filter { $0.role == .system && $0.isError }
        XCTAssertEqual(errorBubblesBeforeReconnect.count, 1)
        XCTAssertEqual(errorBubblesBeforeReconnect.first?.content, expected1009Message)

        // Simulate reconnect + nonlocal/sync without that clientTurnId -> must NOT append a second generic disconnect error
        let client2 = ACPClient(
            configuration: .init(endpoint: URL(string: "ws://127.0.0.1:18222")!, pingInterval: nil),
            socketProvider: RecordingWebSocketProvider(connection: conn2)
        )
        let service2 = ACPService(client: client2)
        try await service2.connect()
        appVM.setServiceForTesting(service2, for: serverId)
        _ = appVM.beginInitialSyncIfNeeded(for: serverId)
        let syncReqRaw = await waitForSentRequest(connection: conn2, method: NonlocalMethods.sessionSync)
        let syncReq = try XCTUnwrap(syncReqRaw)
        if let syncId = syncReq["id"] as? Int {
            try enqueueResponse(id: syncId, result: .object([
                "instanceId": .string("inst-1009"),
                "materializedSessionIds": .array([.string("sess-1009")]),
                "sessions": .array([
                    .object([
                        "sessionId": .string("sess-1009"),
                    ])
                ])
            ]), on: conn2)
        }
        await appVM.awaitInitialSyncIfNeeded(for: serverId)

        let errorBubblesAfterReconnect = sessionVM.chatMessages.filter { $0.role == .system && $0.isError }
        XCTAssertEqual(errorBubblesAfterReconnect.count, 1, "AC-22: reconnect nonlocal/sync must not emit a duplicate generic disconnect error")
        XCTAssertEqual(errorBubblesAfterReconnect.first?.content, expected1009Message)
        _ = nextIndex
        await service2.disconnect()
    }

    func testDetectStaleMaterializedSessionAbsorbsOwnLocalTurnWithoutClearingMaterialized() {
        let manager = ACPClientManager()
        let serverVM = ServerViewModel(
            id: UUID(),
            name: "Local Stale Guard",
            scheme: "ws",
            host: "127.0.0.1:18223",
            token: "tok",
            workingDirectory: "/tmp",
            connectionManager: manager,
            getService: { nil },
            append: { _ in },
            logWire: { _, _ in }
        )
        serverVM.updateAgentInfo(AgentProfile(
            id: nil,
            name: "test-agent",
            title: "Test",
            version: "1.0",
            description: nil,
            modes: [],
            capabilities: AgentCapabilityState(loadSession: true, listSessions: true)
        ))
        let sid = "sess-own-turn-stale"
        let t0 = Date(timeIntervalSince1970: 1_764_000_000)

        manager.markSessionMaterialized(sid)
        serverVM.lastKnownServerUpdatedAt[sid] = t0

        // Local turn completed on this device -> marks baseline absorption
        serverVM.handleTurnPausedOrEnded(
            sessionId: sid,
            reasonCancelled: false,
            isError: false,
            requiresUserAction: false
        )
        XCTAssertTrue(serverVM.sessionsAwaitingStaleBaselineSync.contains(sid))

        // Session list returns t0 + 15s (our own turn's timestamp): must absorb baseline and keep materialized
        let t1 = t0.addingTimeInterval(15)
        serverVM.handleSessionListResult([
            SessionSummary(id: sid, title: "Image Chat", cwd: "/tmp", updatedAt: t1)
        ])
        XCTAssertTrue(manager.isSessionMaterialized(sid), "Own local turn timestamp advance must NOT clear materialized state")
        XCTAssertEqual(serverVM.lastKnownServerUpdatedAt[sid], t1)
        XCTAssertFalse(serverVM.sessionsAwaitingStaleBaselineSync.contains(sid))

        // Subsequent external update from another client at t1 + 15s (no local turn) MUST clear materialized
        let t2 = t1.addingTimeInterval(15)
        serverVM.handleSessionListResult([
            SessionSummary(id: sid, title: "Image Chat", cwd: "/tmp", updatedAt: t2)
        ])
        XCTAssertFalse(manager.isSessionMaterialized(sid), "Genuine external update (>2s without local turn) must clear materialized state")
        XCTAssertEqual(serverVM.lastKnownServerUpdatedAt[sid], t2)
    }
}
