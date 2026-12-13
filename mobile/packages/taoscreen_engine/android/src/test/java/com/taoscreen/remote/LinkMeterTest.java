package com.taoscreen.remote;

import static org.junit.Assert.assertEquals;
import java.util.Map;
import org.junit.Test;
import org.webrtc.RTCStats;
import org.webrtc.RTCStatsReport;

public final class LinkMeterTest {
    private RTCStatsReport report(long micros, String id, long sent, long received) {
        RTCStats pair = new RTCStats(micros, "candidate-pair", id, Map.of(
                "currentRoundTripTime", 0.018, "bytesReceived", 0L, "bytesSent", sent));
        RTCStats transport = new RTCStats(micros, "transport", "t", Map.of(
                "selectedCandidatePairId", id, "bytesSent", sent, "bytesReceived", received));
        return new RTCStatsReport(micros, Map.of(id, pair, "t", transport));
    }

    @Test public void asymmetricTransportAndRestart() {
        LinkMeter meter = new LinkMeter();
        assertEquals("18 ms", meter.read(report(1_000_000, "a", 20, 120)));
        assertEquals("18 ms  ↑1.0 KB/s  ↓1.25 MB/s", meter.read(report(2_500_000, "a", 1520, 1875120)));
        assertEquals("18 ms", meter.read(report(3_500_000, "b", 1520, 1875120)));
        assertEquals("18 ms", meter.read(report(4_500_000, "b", 0, 0)));
        assertEquals("18 ms  ↑0 B/s  ↓0 B/s", meter.read(report(5_500_000, "b", 0, 0)));
    }
}
