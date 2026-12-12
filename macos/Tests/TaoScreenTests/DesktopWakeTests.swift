import AppKit
import Network
import Testing
@testable import TaoScreen

struct DesktopWakeTests {
    @Test @MainActor func sleepDropsPresenceAndClosesViewerBeforeWake() async {
        let center = DesktopCenter()
        defer { center.shutdown() }
        await center.receive(.init(type: "hello"))
        let viewer = center.prepareViewer(for: DesktopPeer(id: UUID(), name: "Test Mac"))
        #expect(center.online && viewer.sessionID != nil)
        center.handleWorkspaceChange(NSWorkspace.willSleepNotification)
        #expect(!center.online && center.viewerSessions.isEmpty && viewer.sessionID == nil)
        await center.receive(.init(type: "hello"))
        #expect(!center.online)
        center.handleWorkspaceChange(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(center.sessionSuspended)
        center.handleWorkspaceChange(NSWorkspace.didWakeNotification)
        #expect(!center.sessionSuspended && !center.online)
    }

    @Test @MainActor func wakeWithoutSleepDropsStaleSignaling() async {
        let center = DesktopCenter()
        defer { center.shutdown() }
        await center.receive(.init(type: "hello"))
        #expect(center.online)
        center.handleWorkspaceChange(NSWorkspace.didWakeNotification)
        #expect(!center.sessionSuspended && !center.online)
    }

    @Test @MainActor func wakeCannotReactivateAnotherUser() {
        let center = DesktopCenter(isDirect: true)
        center.handleWorkspaceChange(NSWorkspace.sessionDidResignActiveNotification)
        center.handleWorkspaceChange(NSWorkspace.willSleepNotification)
        center.handleWorkspaceChange(NSWorkspace.didWakeNotification)
        #expect(center.sessionSuspended)
        center.handleWorkspaceChange(NSWorkspace.sessionDidBecomeActiveNotification)
        #expect(!center.sessionSuspended && !center.online)
    }

    @Test func wakeWaitsForNetworkAndCanBeCancelled() async {
        for status: NWPath.Status in [.unsatisfied, .requiresConnection, .satisfied] {
            let pair = AsyncStream<NWPath.Status>.makeStream()
            pair.continuation.yield(.unsatisfied)
            pair.continuation.yield(status)
            pair.continuation.finish()
            let ready = await DesktopWakeNetwork.wait(for: pair.stream)
            #expect(ready == (status != .unsatisfied))
        }
        let offline = AsyncStream<NWPath.Status>.makeStream()
        let pending = Task { await DesktopWakeNetwork.wait(for: offline.stream) }
        pending.cancel()
        let resumed = await pending.value
        #expect(!resumed)
    }

    @Test @MainActor func selectedDisplayCanAppearLate() async throws {
        var count = 0
        let selected: Int = try await DesktopCapture.waitForDisplay(isCurrent: { true }) {
            count += 1
            return count == 2 ? 42 : nil
        }
        #expect(selected == 42 && count == 2)
    }

    @Test @MainActor func missingDisplayTimesOutAndPermissionErrorsAreNotRetried() async throws {
        do {
            let _: Int = try await DesktopCapture.waitForDisplay(timeout: .zero, isCurrent: { true }) { nil }
            Issue.record("未找到所选屏幕时不应开始共享")
        } catch DesktopCaptureStartupError.displayUnavailable {}
        var count = 0
        do {
            let _: Int = try await DesktopCapture.waitForDisplay(isCurrent: { true }) {
                count += 1
                throw CocoaError(.fileReadNoPermission)
            }
            Issue.record("权限错误应立即返回")
        } catch let error as CocoaError { #expect(error.code == .fileReadNoPermission) }
        #expect(count == 1)
    }

    @Test @MainActor func staleDisplayProbeCannotStartCapture() async throws {
        var current = true
        do {
            let _: Int = try await DesktopCapture.waitForDisplay(isCurrent: { current }) {
                current = false
                return 42
            }
            Issue.record("过期会话不能启动屏幕采集")
        } catch is CancellationError {}
    }

    @Test func firstFrameMayArriveBeforeOrAfterStreamStarts() async throws {
        let early = DesktopFirstFrame()
        early.received()
        try await early.wait()
        let late = DesktopFirstFrame()
        let waiting = Task { try await late.wait() }
        late.received()
        try await waiting.value
    }

    @Test func frameTimeoutAndStreamStopAreDistinct() async throws {
        let missing = DesktopFirstFrame()
        do {
            try await missing.wait(timeout: .milliseconds(20))
            Issue.record("未采集到画面时不应接受邀请")
        } catch DesktopCaptureStartupError.noFrame {}
        let stopped = DesktopFirstFrame()
        stopped.stop()
        stopped.received()
        do {
            try await stopped.wait()
            Issue.record("旧流的迟到画面不应恢复共享")
        } catch is CancellationError {}
    }
}
