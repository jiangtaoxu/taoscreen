package com.taoscreen.remote;

import org.webrtc.RTCStats;
import org.webrtc.RTCStatsReport;
import java.util.Locale;
import java.util.Map;

/** 收发可能使用不同 ICE 路径。速率取会话 transport 的总量，RTT 取选中路径。 */
final class LinkMeter {
    private String previous;
    private double time, sent, received;

    String read(RTCStatsReport report) {
        String last = previous;
        previous = null;
        Map<String, RTCStats> stats = report.getStatsMap();
        RTCStats transport = null;
        String id = null;
        for (RTCStats item : stats.values()) {
            if (!"transport".equals(item.getType())) continue;
            if (!(item.getMembers().get("selectedCandidatePairId") instanceof String selected)) continue;
            if (transport != null) return "";
            transport = item;
            id = selected;
        }
        RTCStats pair = id == null ? null : stats.get(id);
        if (transport == null || pair == null || !"candidate-pair".equals(pair.getType())) return "";
        Map<String, Object> values = transport.getMembers();
        String delay = pair.getMembers().get("currentRoundTripTime") instanceof Number rtt
                ? Math.round(rtt.doubleValue() * 1000) + " ms" : "—";
        if (!(values.get("bytesSent") instanceof Number up) ||
            !(values.get("bytesReceived") instanceof Number down)) return delay;
        String key = transport.getId() + "/" + id;
        double now = transport.getTimestampUs() / 1_000_000d;
        String result = delay;
        if (key.equals(last) && now > time && up.doubleValue() >= sent && down.doubleValue() >= received) {
            result += "  ↑" + speed((up.doubleValue() - sent) / (now - time))
                    + "  ↓" + speed((down.doubleValue() - received) / (now - time));
        }
        previous = key;
        time = now;
        sent = up.doubleValue();
        received = down.doubleValue();
        return result;
    }

    private static String speed(double rate) {
        if (rate >= 1_000_000) return String.format(Locale.ROOT, "%.2f MB/s", rate / 1_000_000);
        if (rate >= 1_000) return String.format(Locale.ROOT, "%.1f KB/s", rate / 1_000);
        return Math.round(rate) + " B/s";
    }
}
