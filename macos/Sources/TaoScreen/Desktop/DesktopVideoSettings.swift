import Foundation

enum DesktopVideoPreset: String, Codable, CaseIterable {
    case economy, standard, smooth, high, ultra

    var title: String {
        switch self {
        case .economy: L10n.text("节省流量 · 720p · 15 帧")
        case .standard: L10n.text("标准 · 1080p · 30 帧")
        case .smooth: L10n.text("流畅优先 · 1080p · 60 帧")
        case .high: L10n.text("高清 · 1440p · 30 帧")
        case .ultra: L10n.text("超清 · 4K · 30 帧")
        }
    }

    var framesPerSecond: Int { self == .economy ? 15 : self == .smooth ? 60 : 30 }
    var maximumLongEdge: Int {
        switch self {
        case .economy: 1280
        case .standard, .smooth: 1920
        case .high: 2560
        case .ultra: 3840
        }
    }
    var maximumPixels: Int { maximumLongEdge * maximumLongEdge / 16 * 9 }
    var initialBitrate: Int {
        switch self {
        case .economy: 2_000_000
        case .standard: 4_000_000
        case .smooth, .ultra: 8_000_000
        case .high: 6_000_000
        }
    }
    var maximumBitrate: Int {
        switch self {
        case .economy: 4_000_000
        case .standard: 8_000_000
        case .smooth, .high: 16_000_000
        case .ultra: 24_000_000
        }
    }
}

/// 被控端确认的采集配置；不是接收端测得的实时分辨率或帧率。
struct DesktopVideoFormat: Equatable {
    let preset: DesktopVideoPreset
    let width: Int
    let height: Int

    var isValid: Bool {
        width >= 2 && height >= 2 && width % 2 == 0 && height % 2 == 0
            && width <= preset.maximumLongEdge && height <= preset.maximumLongEdge
            && width * height <= preset.maximumPixels
    }
    var description: String { L10n.text("采集 \(width)×\(height) · 帧率上限 \(preset.framesPerSecond) 帧/秒") }
}

/// 独立类型防止旧版把画面协商误当作键鼠输入。请求 ID 对应唯一一次应用结果。
struct DesktopVideoMessage: Codable, Equatable {
    enum Action: String, Codable { case request, status }
    var kind = "desktop-video.v1"
    var action: Action
    var requestID: UUID? = nil
    var preset: DesktopVideoPreset
    var width: Int? = nil
    var height: Int? = nil
    var failure: String? = nil

    var format: DesktopVideoFormat? {
        guard let width, let height else { return nil }
        let format = DesktopVideoFormat(preset: preset, width: width, height: height)
        return format.isValid ? format : nil
    }
    var isValid: Bool {
        guard kind == "desktop-video.v1", failure.map({ !$0.isEmpty && $0.utf8.count <= 2048 }) ?? true else { return false }
        switch action {
        case .request: return requestID != nil && width == nil && height == nil && failure == nil
        case .status:
            return format != nil || (width == nil && height == nil && failure != nil)
        }
    }
}

/// 只保存成功确认的选择；超时保留请求 ID，迟到的回执仍能确认真实结果。
struct DesktopVideoSelection {
    var preference = DesktopVideoPreset.ultra
    private(set) var supported = false
    private(set) var confirmed: DesktopVideoFormat?
    private(set) var request: DesktopVideoMessage?
    private(set) var changing = false
    private(set) var failure: String?
    private(set) var retryPreset: DesktopVideoPreset?

    var selectedPreset: DesktopVideoPreset { request?.preset ?? confirmed?.preset ?? preference }
    var statusText: String {
        if !supported { return L10n.text("对方尚未声明支持画面设置，请确认被控端已升级。") }
        if changing { return L10n.text("正在应用画面设置…") }
        if let failure { return failure }
        return confirmed?.description ?? L10n.text("画面设置状态未确认。")
    }

    mutating func begin(_ preset: DesktopVideoPreset) -> DesktopVideoMessage? {
        guard supported, !changing else { return nil }
        let value = DesktopVideoMessage(action: .request, requestID: UUID(), preset: preset)
        request = value; changing = true; failure = nil; retryPreset = preset
        return value
    }

    @discardableResult
    mutating func receive(_ value: DesktopVideoMessage) -> Bool {
        guard value.isValid, value.action == .status else { return false }
        if let requestID = value.requestID {
            guard let request, request.requestID == requestID,
                  value.failure != nil || value.preset == request.preset else { return false }
            if value.failure == nil { preference = value.preset; retryPreset = nil }
            self.request = nil; changing = false
        }
        supported = true
        confirmed = value.format
        // 采集重建的主动状态不能把尚未完成的请求标记为成功。
        if request == nil { failure = value.failure }
        return true
    }

    mutating func expire(_ requestID: UUID) {
        guard request?.requestID == requestID else { return }
        changing = false; confirmed = nil
        failure = L10n.text("尚未收到画面切换结果，当前设置状态未确认，请重试。")
    }

    mutating func sendFailed(_ requestID: UUID) {
        guard request?.requestID == requestID else { return }
        request = nil; changing = false
        failure = L10n.text("画面设置未能发送，请检查连接后重试。")
    }
}

enum DesktopVideoUpdateFailure: LocalizedError {
    case restored(String), unknown(String)
    var errorDescription: String? {
        switch self {
        case .restored(let reason): L10n.text("画面切换失败，已恢复原配置：\(reason)")
        case .unknown(let reason): L10n.text("画面切换失败且无法确认原配置，共享已停止：\(reason)")
        }
    }
}

enum DesktopVideoUpdate {
    /// 两项配置都成功才确认；失败显式恢复原值，恢复不成功则不得继续宣称配置已确认。
    @MainActor static func apply(_ preset: DesktopVideoPreset, previous: DesktopVideoPreset,
                                encoder: (DesktopVideoPreset) throws -> Void,
                                capture: (DesktopVideoPreset) async throws -> Void) async throws {
        do {
            try encoder(preset)
            try await capture(preset)
        } catch {
            let reason = error.localizedDescription
            do {
                try await capture(previous)
                try encoder(previous)
            } catch {
                throw DesktopVideoUpdateFailure.unknown(L10n.text("\(reason)；恢复失败：\(error.localizedDescription)"))
            }
            throw DesktopVideoUpdateFailure.restored(reason)
        }
    }
}

/// 只使用当前视频流的统计增量。切流、计数器重置和缺少样本时不推断丢包或带宽。
struct DesktopVideoSample {
    var stream: String
    var time: TimeInterval
    var bytes, received, lost, decoded, decodeTime: Double?
    var jitter, fps, width, height: Double?
    var codec: String?
    var availableBps: Double?

    static func read(_ stats: [String: (type: String, values: [String: NSObject])]) -> Self? {
        let video = stats.filter { $0.value.type == "inbound-rtp" && $0.value.values["kind"] as? String == "video" }
        guard video.count == 1, let (id, report) = video.first else { return nil }
        var availableBps: Double?
        if let transport = report.values["transportId"] as? String,
           let pair = stats[transport]?.values["selectedCandidatePairId"] as? String,
           let rate = (stats[pair]?.values["availableIncomingBitrate"] as? NSNumber)?.doubleValue,
           rate.isFinite, rate > 0 { availableBps = rate }
        func value(_ key: String) -> Double? {
            guard let n = (report.values[key] as? NSNumber)?.doubleValue, n.isFinite, n >= 0 else { return nil }
            return n
        }
        let codec = (report.values["codecId"] as? String).flatMap { stats[$0]?.values["mimeType"] as? String }
        return Self(stream: id, time: ProcessInfo.processInfo.systemUptime,
                    bytes: value("bytesReceived"), received: value("packetsReceived"), lost: value("packetsLost"),
                    decoded: value("framesDecoded"), decodeTime: value("totalDecodeTime"), jitter: value("jitter"),
                    fps: value("framesPerSecond"), width: value("frameWidth"), height: value("frameHeight"),
                    codec: codec, availableBps: availableBps)
    }
}

struct DesktopVideoMetrics {
    var sample: DesktopVideoSample?
    var loss, mbps, decodeMS: Double?
    mutating func update(_ next: DesktopVideoSample?) {
        defer { sample = next }
        loss = nil; mbps = nil; decodeMS = nil
        guard let last = sample, let next, last.stream == next.stream, next.time > last.time else { return }
        func delta(_ key: KeyPath<DesktopVideoSample, Double?>) -> Double? {
            guard let a = last[keyPath: key], let b = next[keyPath: key], b >= a else { return nil }
            return b - a
        }
        if let bytes = delta(\.bytes) { mbps = bytes * 8 / (next.time - last.time) / 1_000_000 }
        if let received = delta(\.received), let lost = delta(\.lost), received + lost > 0 {
            loss = lost / (received + lost)
        }
        if let decoded = delta(\.decoded), let seconds = delta(\.decodeTime), decoded > 0 {
            decodeMS = 1000 * seconds / decoded
        }
    }
}

/// 自动档按持续拥塞降档，稳定更长时间才升档。手动档不参与。
struct DesktopAdaptiveQuality {
    private var bad = 0, good = 0
    mutating func target(current: DesktopVideoPreset, metrics: DesktopVideoMetrics,
                         rtt: Double?, longEdge: Double) -> DesktopVideoPreset? {
        let ladder: [DesktopVideoPreset] = [.economy, .standard, .high, .ultra]
        guard let rtt, let loss = metrics.loss, let jitter = metrics.sample?.jitter,
              let index = ladder.firstIndex(of: current), longEdge > 0 else {
            bad = 0; good = 0; return nil
        }
        let ceiling = ladder.firstIndex { Double($0.maximumLongEdge) >= longEdge } ?? ladder.count - 1
        // 静止桌面帧率与接收码率会降低，不能据此判断网络拥塞。
        var overloaded = rtt > 180 || loss > 0.04 || jitter > 0.055
        if let decodeMS = metrics.decodeMS, decodeMS > 30 { overloaded = true }
        var mayUpgrade = index < ceiling && loss < 0.01 && jitter < 0.025 && rtt < 85
        if let rate = metrics.sample?.availableBps {
            if rate < Double(current.initialBitrate) * 0.8 { overloaded = true }
            if mayUpgrade && rate < Double(ladder[index + 1].initialBitrate) * 1.2 { mayUpgrade = false }
        }
        bad = overloaded || index > ceiling ? bad + 1 : 0
        good = !overloaded && mayUpgrade ? good + 1 : 0
        if bad >= 3, index > 0 { bad = 0; return ladder[index - 1] }
        if good >= 10 { good = 0; return ladder[index + 1] }
        return nil
    }
}
