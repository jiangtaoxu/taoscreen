import Foundation
import WebRTC

// 媒体由 SDK 直接送到 Metal。会话状态与输入只在主线程变更。
final class DesktopSession: NSObject, RTCPeerConnectionDelegate, RTCDataChannelDelegate {
    private static let factory: RTCPeerConnectionFactory = {
        RTCInitializeSSL()
        return RTCPeerConnectionFactory(encoderFactory: RTCDefaultVideoEncoderFactory(),
                                        decoderFactory: RTCDefaultVideoDecoderFactory())
    }()
    let id: String
    let events: DesktopEvents
    let control: Bool
    weak var screen: DesktopController?
    var onClose: (() -> Void)?
    private var pc: RTCPeerConnection?
    private var channel: RTCDataChannel?
    private var video: RTCVideoTrack?
    private var outgoing = [RTCIceCandidate](), incoming = [RTCIceCandidate]()
    private var offered = false, answered = false, settingAnswer = false
    private var closed = false, connected = false, disconnected = false
    private var ready = false, open = false, locked = false, paused = false
    private var meter: LinkMeter?
    private func sample(_ current: LinkMeter) {
        guard !closed, meter === current else { return }
        pc?.statistics { [weak self] report in
            self?.perform { call in
                guard call.meter === current else { return }
                call.screen?.traffic.text = current.read(report)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak call] in call?.sample(current) }
            }
        }
    }

    private var deadline: DispatchWorkItem?, restart: DispatchWorkItem?
    var canControl: Bool { !closed && connected && ready && open && control && !locked && !paused }

    init(id: String, events: DesktopEvents, control: Bool) {
        self.id = id
        self.events = events
        self.control = control
    }

    func start(_ servers: [IceServer]) {
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        config.iceServers = servers.map {
            RTCIceServer(urlStrings: $0.urls, username: $0.username, credential: $0.credential)
        }
        guard let pc = Self.factory.peerConnection(with: config, constraints: constraints(), delegate: self)
        else { stop("无法初始化 WebRTC"); return }
        self.pc = pc
        let receive = RTCRtpTransceiverInit()
        receive.direction = .recvOnly
        let data = RTCDataChannelConfiguration()
        data.isOrdered = true
        guard pc.addTransceiver(of: .video, init: receive) != nil,
              let channel = pc.dataChannel(forLabel: "control", configuration: data)
        else { stop("无法创建远程通道"); return }
        self.channel = channel
        channel.delegate = self
        offer(false)
    }

    private func constraints(_ restart: Bool = false) -> RTCMediaConstraints {
        RTCMediaConstraints(mandatoryConstraints: restart ? ["IceRestart": "true"] : nil, optionalConstraints: nil)
    }

    private func perform(_ action: @escaping (DesktopSession) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed else { return }
            action(self)
        }
    }

    private func delivered(_ result: Result<Void, PigeonError>) {
        if case .failure = result { stop(nil) }
    }

    private func offer(_ restarting: Bool) {
        guard let pc, !closed else { return }
        offered = false
        answered = false
        pc.offer(for: constraints(restarting)) { [weak self] description, error in
            self?.perform { call in
                guard let description, error == nil else { call.stop("无法生成连接请求"); return }
                call.pc?.setLocalDescription(description) { [weak call] error in
                    call?.perform { current in
                        guard error == nil else { current.stop("无法应用本地连接参数"); return }
                        current.events.offer(session: current.id, sdp: description.sdp, restart: restarting,
                                             completion: current.delivered)
                        current.offered = true
                        current.outgoing.forEach(current.sendCandidate)
                        current.outgoing.removeAll()
                    }
                }
            }
        }
    }

    func answer(_ sdp: String) {
        guard offered, !settingAnswer, !answered, !closed else { return }
        settingAnswer = true
        pc?.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: sdp)) { [weak self] error in
            self?.perform { call in
                guard error == nil else { call.stop("无法应用远端连接参数"); return }
                call.settingAnswer = false
                call.answered = true
                call.incoming.forEach(call.add)
                call.incoming.removeAll()
            }
        }
    }

    func add(_ candidate: RTCIceCandidate) {
        if answered { pc?.add(candidate) { _ in } }
        else if incoming.count < 256 { incoming.append(candidate) }
    }

    private func sendCandidate(_ candidate: RTCIceCandidate) {
        events.candidate(session: id, candidate: candidate.sdp, mid: candidate.sdpMid,
                         line: Int64(candidate.sdpMLineIndex), completion: delivered)
    }

    private func arm(_ seconds: Int, _ reason: String) {
        deadline?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.stop(reason) }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(seconds), execute: work)
    }

    private func scheduleRestart() {
        restart?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.disconnected, !self.paused, self.answered,
                  self.pc?.signalingState == .stable else { return }
            self.offer(true)
        }
        restart = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    func pause(_ value: Bool) {
        if value { release() }
        paused = value
        if !value && disconnected { scheduleRestart() }
        update()
    }

    func firstFrame() { ready = true; update() }

    private func update() {
        if connected && ready && (!control || open) { deadline?.cancel() }
        let text: String
        if paused { text = "正在恢复原会话…" }
        else if disconnected { text = "正在恢复媒体连接…" }
        else if !connected { text = "正在建立加密连接…" }
        else if !ready { text = "等待第一帧…" }
        else if locked { text = "电脑已锁定 · 仅观看" }
        else if !control { text = "仅观看" }
        else if !open { text = "等待控制通道…" }
        else { text = "已连接" }
        screen?.update(text)
    }

    func input(_ payload: [String: Any]) {
        guard canControl, let channel else { return }
        if channel.bufferedAmount >= 24 * 1024, let kind = payload["kind"] as? String,
           kind == "move" || kind == "scroll" { return }
        guard let data = try? JSONSerialization.data(withJSONObject: payload), data.count <= 32768,
              channel.bufferedAmount < 128 * 1024, channel.sendData(RTCDataBuffer(data: data, isBinary: false))
        else { stop("控制通道发送失败"); return }
    }

    func release() {
        screen?.cancelDrag()
        if control && channel?.readyState == .open {
            _ = channel?.sendData(RTCDataBuffer(data: Data(#"{"kind":"release"}"#.utf8), isBinary: false))
        }
    }

    func stop(_ reason: String?) {
        guard !closed else { return }
        closed = true
        meter = nil
        release()
        restart?.cancel()
        deadline?.cancel()
        if let renderer = screen?.renderer { video?.remove(renderer) }
        channel?.delegate = nil
        channel?.close()
        pc?.delegate = nil
        pc?.close()
        screen?.finish()
        onClose?()
        if let reason { events.ended(session: id, reason: reason) { _ in } }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        perform { call in
            switch newState {
            case .connected:
                guard !call.connected else { return }
                call.restart?.cancel()
                call.connected = true
                call.disconnected = false
                let meter = LinkMeter()
                call.meter = meter
                call.sample(meter)
                call.events.connected(session: call.id, completion: call.delivered)
                call.arm(20, "画面或控制通道未就绪")
            case .disconnected:
                guard !call.disconnected else { return }
                call.release()
                call.connected = false
                call.disconnected = true
                call.meter = nil
                call.screen?.traffic.text = nil
                call.ready = false
                call.screen?.renderer.awaitFrame()
                call.arm(18, "媒体连接中断")
                call.scheduleRestart()
            case .failed, .closed: call.stop("媒体连接已结束")
            default: return
            }
            call.update()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {
        perform { call in
            if call.offered { call.sendCandidate(candidate) }
            else if call.outgoing.count < 256 { call.outgoing.append(candidate) }
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd receiver: RTCRtpReceiver, streams: [RTCMediaStream]) {
        guard let track = receiver.track as? RTCVideoTrack else { return }
        perform { call in
            guard let renderer = call.screen?.renderer else { return }
            call.video?.remove(renderer)
            call.video = track
            track.add(renderer)
        }
    }

    func dataChannelDidChangeState(_ dataChannel: RTCDataChannel) {
        let state = dataChannel.readyState
        perform { call in
            if call.open && state != .open && call.control { call.stop("控制通道已关闭"); return }
            call.open = state == .open
            call.update()
        }
    }

    func dataChannel(_ dataChannel: RTCDataChannel, didReceiveMessageWith buffer: RTCDataBuffer) {
        guard !buffer.isBinary, buffer.data.count <= 32768,
              let msg = try? JSONSerialization.jsonObject(with: buffer.data) as? [String: Any],
              msg["kind"] as? String == "desktop-session.v1", let locked = msg["locked"] as? Bool else { return }
        perform { call in
            if locked { call.release() }
            call.locked = locked
            call.update()
        }
    }

    func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) { dataChannel.close() }
}
