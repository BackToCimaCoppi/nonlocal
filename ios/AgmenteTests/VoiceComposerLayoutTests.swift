import XCTest
import SwiftUI
import UIKit
import ACPClient
@testable import Agmente

@MainActor
final class VoiceComposerLayoutTests: XCTestCase {

    private var testSuiteName: String!
    private var isolatedDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testSuiteName = "com.nonlocal.tests.voice.layout.\(UUID().uuidString)"
        isolatedDefaults = UserDefaults(suiteName: testSuiteName)
        isolatedDefaults.removePersistentDomain(forName: testSuiteName)
    }

    override func tearDown() {
        if let suite = testSuiteName {
            isolatedDefaults?.removePersistentDomain(forName: suite)
        }
        isolatedDefaults = nil
        testSuiteName = nil
        super.tearDown()
    }

    private func makeSolidPNGData(width: Int = 32, height: Int = 32) -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
        let image = renderer.image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
        return image.pngData() ?? Data()
    }

    // MARK: - Strict 375x812 Narrow-Screen 5-Tier Composer Geometry & Voice Bar Hide Collapse

    func testNarrowScreen375x812FiveTierComposerOrderAndIdleVoiceBarHeight() async throws {
        let appVM = AppViewModel(
            storage: .inMemory(),
            defaults: isolatedDefaults,
            shouldStartNetworkMonitoring: false,
            shouldConnectOnStartup: false,
            voiceKeychainStore: InMemoryVoiceKeychainStore()
        )
        let serverId = appVM.addServer(
            name: "LayoutSrv",
            scheme: "ws",
            host: "127.0.0.1:19955",
            token: "tok",
            workingDirectory: "/tmp"
        )
        let svm = try XCTUnwrap(appVM.serverViewModels[serverId])
        svm.setSessionSummaries([SessionSummary(id: "s-layout", title: "Layout", cwd: "/tmp", updatedAt: Date())])
        svm.selectedSessionId = "s-layout"
        svm.sessionId = "s-layout"
        let sessionVM = svm.sessionViewModel(for: "s-layout")
        sessionVM.setSupportsImageAttachment(true)
        _ = await sessionVM.addImageAttachment(from: makeSolidPNGData())
        XCTAssertEqual(sessionVM.attachedImages.count, 1)

        var frames: [String: CGRect] = [:]
        let rootView = SessionDetailView(model: appVM, serverViewModel: svm, sessionViewModel: sessionVM)
            .onPreferenceChange(ComposerLayoutAnchorFramesKey.self) { updated in
                frames = updated
            }

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 375, height: 812))
        let host = UIHostingController(rootView: rootView)
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        for _ in 0..<20 where frames.count < 6 {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }

        let imageStrip = try XCTUnwrap(frames["acp-image-preview-strip"], "Expected acp-image-preview-strip. Found: \(frames.keys.sorted())")
        let toolbar = try XCTUnwrap(frames["acp-composer-toolbar"], "Expected acp-composer-toolbar")
        let voiceBar = try XCTUnwrap(frames["acp-voice-bar"], "Expected acp-voice-bar")
        let editor = try XCTUnwrap(frames["acp-prompt-editor"], "Expected acp-prompt-editor")
        let sendBtn = try XCTUnwrap(frames["acp-send-button"], "Expected acp-send-button")
        let usageBadge = try XCTUnwrap(frames["acp-usage-badge"], "Expected acp-usage-badge")

        // All 6 anchors lie cleanly inside the 375x812 narrow-screen viewport
        for (name, frame) in [
            ("acp-image-preview-strip", imageStrip),
            ("acp-composer-toolbar", toolbar),
            ("acp-voice-bar", voiceBar),
            ("acp-prompt-editor", editor),
            ("acp-send-button", sendBtn),
            ("acp-usage-badge", usageBadge),
        ] {
            XCTAssertGreaterThan(frame.width, 0, "\(name) must have non-zero width")
            XCTAssertGreaterThan(frame.height, 0, "\(name) must have non-zero height")
            XCTAssertGreaterThanOrEqual(frame.minX, -0.5, "\(name) minX out of bounds: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxX, 375.5, "\(name) maxX exceeds 375pt width: \(frame)")
            XCTAssertGreaterThanOrEqual(frame.minY, -0.5, "\(name) minY out of bounds: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxY, 812.5, "\(name) maxY exceeds 812pt height: \(frame)")
        }

        // Strict 5-tier vertical coordinate order: Tier 0 < Tier 1 < Tier 1.8 < Tier 2 < Tier 3
        XCTAssertLessThan(imageStrip.maxY, toolbar.minY, "Tier 0 image strip (\(imageStrip)) must sit above Tier 1 toolbar (\(toolbar))")
        XCTAssertLessThan(toolbar.maxY, voiceBar.minY, "Tier 1 toolbar (\(toolbar)) must sit above Tier 1.8 voice bar (\(voiceBar))")
        XCTAssertLessThan(voiceBar.maxY, editor.minY, "Tier 1.8 voice bar (\(voiceBar)) must sit above Tier 2 editor (\(editor))")
        XCTAssertLessThan(editor.maxY, usageBadge.minY, "Tier 2 editor (\(editor)) must sit above Tier 3 usage badge (\(usageBadge))")

        // Idle voice bar height within 36...42pt (38pt design spec) and accessibilityValue == "idle"
        XCTAssertGreaterThanOrEqual(voiceBar.height, 36.0)
        XCTAssertLessThanOrEqual(voiceBar.height, 42.0)
        XCTAssertEqual(
            appVM.voiceInputCoordinator.state(for: VoiceSessionTarget(serverId: serverId, sessionId: "s-layout")).accessibilityValue,
            "idle"
        )

        // Turning off voice bar visibility unmounts acp-voice-bar cleanly
        appVM.voiceInputCoordinator.isVoiceBarVisible = false
        for _ in 0..<20 where frames["acp-voice-bar"] != nil {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.03))
        }
        XCTAssertNil(frames["acp-voice-bar"], "Disabling voice bar toggle must unmount acp-voice-bar")
        XCTAssertNotNil(frames["acp-composer-toolbar"])
        XCTAssertNotNil(frames["acp-prompt-editor"])
    }
}
