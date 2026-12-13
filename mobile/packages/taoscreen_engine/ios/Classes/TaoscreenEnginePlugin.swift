import Flutter
import UIKit
import WebRTC

public final class TaoscreenEnginePlugin: NSObject, FlutterPlugin, DesktopEngine {
    private let events: DesktopEvents
    private var active: DesktopSession?
    private var registrar: FlutterPluginRegistrar?

    private init(_ registrar: FlutterPluginRegistrar) {
        self.registrar = registrar
        events = DesktopEvents(binaryMessenger: registrar.messenger())
        super.init()
    }

    public static func register(with registrar: FlutterPluginRegistrar) {
        let plugin = TaoscreenEnginePlugin(registrar)
        DesktopEngineSetup.setUp(binaryMessenger: registrar.messenger(), api: plugin)
        registrar.publish(plugin)
    }

    public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
        active?.stop(nil)
        self.registrar = nil
        DesktopEngineSetup.setUp(binaryMessenger: registrar.messenger(), api: nil)
    }

    func open(session: String, peer: String, control: Bool, servers: [IceServer]) throws {
        guard active == nil, let parent = registrar?.viewController,
              parent.viewIfLoaded?.window != nil, parent.presentedViewController == nil,
              UIApplication.shared.applicationState == .active else {
            throw PigeonError(code: "unavailable", message: "无法打开远程桌面", details: nil)
        }
        let call = DesktopSession(id: session, events: events, control: control)
        active = call
        call.onClose = { [weak self, weak call] in
            if self?.active === call { self?.active = nil }
        }
        let screen = DesktopController(session: call, name: peer)
        call.screen = screen
        parent.present(screen, animated: false)
        call.start(servers)
    }

    func answer(session: String, sdp: String) {
        if active?.id == session { active?.answer(sdp) }
    }

    func candidate(session: String, candidate: String, mid: String?, line: Int64) {
        guard active?.id == session, !candidate.isEmpty, line >= 0, let index = Int32(exactly: line) else { return }
        active?.add(RTCIceCandidate(sdp: candidate, sdpMLineIndex: index, sdpMid: mid))
    }

    func pauseInput(session: String, paused: Bool) {
        if active?.id == session { active?.pause(paused) }
    }

    func close(session: String) {
        if active?.id == session { active?.stop(nil) }
    }
}
