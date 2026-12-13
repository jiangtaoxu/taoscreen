import Foundation
import WebRTC

final class LinkMeter {
    private var previous: (id: String, time: Double, sent: Double, received: Double)?

    func read(_ report: RTCStatisticsReport) -> String {
        let last = previous
        previous = nil
        let stats = report.statistics
        // 非对称链路上，选中候选对并不一定包含所有接收字节。
        let transports = stats.filter { $0.value.type == "transport" && $0.value.values["selectedCandidatePairId"] != nil }
        guard transports.count == 1, let (key, transport) = transports.first,
              let selected = transport.values["selectedCandidatePairId"] as? String,
              let pair = stats[selected], pair.type == "candidate-pair" else { return "" }
        let id = key + "/" + selected
        let rtt = (pair.values["currentRoundTripTime"] as? NSNumber)?.doubleValue
        let delay = rtt.map { String(format: "%.0f ms", $0 * 1000) } ?? "—"
        guard let sent = (transport.values["bytesSent"] as? NSNumber)?.doubleValue,
              let received = (transport.values["bytesReceived"] as? NSNumber)?.doubleValue else { return delay }
        let time = transport.timestamp_us / 1_000_000
        previous = (id, time, sent, received)
        guard let last, id == last.id, time > last.time, sent >= last.sent, received >= last.received else { return delay }
        func speed(_ bytes: Double) -> String {
            let rate = bytes / (time - last.time)
            if rate >= 1_000_000 { return String(format: "%.2f MB/s", rate / 1_000_000) }
            if rate >= 1_000 { return String(format: "%.1f KB/s", rate / 1_000) }
            return String(format: "%.0f B/s", rate)
        }
        return "\(delay)  ↑\(speed(sent - last.sent))  ↓\(speed(received - last.received))"
    }
}
