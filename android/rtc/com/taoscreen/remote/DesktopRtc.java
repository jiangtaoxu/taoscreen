package com.taoscreen.remote;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONObject;
import org.webrtc.DataChannel;
import org.webrtc.DefaultVideoDecoderFactory;
import org.webrtc.EglBase;
import org.webrtc.IceCandidate;
import org.webrtc.MediaConstraints;
import org.webrtc.MediaStream;
import org.webrtc.MediaStreamTrack;
import org.webrtc.PeerConnection;
import org.webrtc.PeerConnectionFactory;
import org.webrtc.RtpTransceiver;
import org.webrtc.SdpObserver;
import org.webrtc.SessionDescription;
import org.webrtc.VideoTrack;

import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.function.Consumer;

final class DesktopRtc implements AutoCloseable {
    interface Listener {
        void signal(String type, JSONObject payload);
        void connectionChanged(PeerConnection.PeerConnectionState state);
        void channelChanged(boolean open);
        void remoteLockChanged(boolean locked);
        void failed(String message);
    }

    static final class Engine implements AutoCloseable {
        final EglBase egl;
        final PeerConnectionFactory factory;

        Engine(Context context) {
            PeerConnectionFactory.initialize(PeerConnectionFactory.InitializationOptions
                    .builder(context.getApplicationContext()).createInitializationOptions());
            egl = EglBase.create();
            factory = PeerConnectionFactory.builder()
                    .setVideoDecoderFactory(new DefaultVideoDecoderFactory(egl.getEglBaseContext()))
                    .createPeerConnectionFactory();
        }

        @Override public void close() {
            factory.dispose();
            egl.release();
        }
    }

    private final Handler main = new Handler(Looper.getMainLooper());
    private final Listener listener;
    private final org.webrtc.VideoSink surface;
    private final PeerConnection connection;
    private final DataChannel control;
    private final List<IceCandidate> pendingRemote = new ArrayList<>();
    private final List<IceCandidate> pendingLocal = new ArrayList<>();
    private VideoTrack video;
    private boolean offered;
    private boolean answered;
    private boolean settingAnswer;
    private boolean closed;

    DesktopRtc(Engine engine, org.webrtc.VideoSink surface, List<PeerConnection.IceServer> ice, Listener listener) {
        this.surface = surface;
        this.listener = listener;
        PeerConnection.RTCConfiguration config = new PeerConnection.RTCConfiguration(ice);
        config.sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN;
        config.continualGatheringPolicy = PeerConnection.ContinualGatheringPolicy.GATHER_CONTINUALLY;
        connection = engine.factory.createPeerConnection(config, new Observer());
        if (connection == null) throw new IllegalStateException("无法启动 WebRTC");
        connection.addTransceiver(MediaStreamTrack.MediaType.MEDIA_TYPE_VIDEO, new RtpTransceiver.RtpTransceiverInit(
                RtpTransceiver.RtpTransceiverDirection.RECV_ONLY));
        control = connection.createDataChannel("control", new DataChannel.Init());
        if (control == null) {
            connection.dispose();
            throw new IllegalStateException("无法创建控制通道");
        }
        control.registerObserver(new DataChannel.Observer() {
            @Override public void onBufferedAmountChange(long previousAmount) {}
            @Override public void onStateChange() { post(() -> listener.channelChanged(isControlOpen())); }
            @Override public void onMessage(DataChannel.Buffer buffer) {
                if (buffer.binary || buffer.data.remaining() > 32 * 1024) return;
                byte[] bytes = new byte[buffer.data.remaining()];
                buffer.data.get(bytes);
                try {
                    JSONObject value = new JSONObject(new String(bytes, StandardCharsets.UTF_8));
                    if (value.optString("kind").equals("desktop-session.v1") && value.opt("locked") instanceof Boolean locked) {
                        post(() -> listener.remoteLockChanged(locked));
                    }
                } catch (org.json.JSONException ignored) {
                    // 远端还会通过同一通道发送版本化的桌面状态。
                }
            }
        });
    }

    void restartIce() {
        if (closed || !answered || settingAnswer || connection.signalingState() != PeerConnection.SignalingState.STABLE) return;
        offered = false;
        answered = false;
        offer(true);
    }

    void offer() { offer(false); }

    private void offer(boolean restart) {
        MediaConstraints constraints = new MediaConstraints();
        if (restart) constraints.mandatory.add(new MediaConstraints.KeyValuePair("IceRestart", "true"));
        connection.createOffer(sdpCallback("无法生成桌面连接请求", offer ->
                connection.setLocalDescription(sdpCallback("无法应用本地连接参数", ignored -> {
                    listener.signal("offer", Wire.json("sdp", offer.description, "iceRestart", restart));
                    offered = true;
                    for (IceCandidate value : pendingLocal) sendCandidate(value);
                    pendingLocal.clear();
                }), offer)), constraints);
    }

    void answer(String sdp) {
        if (answered || settingAnswer) return;
        if (sdp.isEmpty()) {
            listener.failed("被控端返回了无效的连接参数");
            return;
        }
        settingAnswer = true;
        connection.setRemoteDescription(sdpCallback("无法应用远端连接参数", ignored -> {
            answered = true;
            for (IceCandidate candidate : pendingRemote) connection.addIceCandidate(candidate);
            pendingRemote.clear();
        }), new SessionDescription(SessionDescription.Type.ANSWER, sdp));
    }

    void candidate(JSONObject value) {
        String sdp = value.optString("candidate");
        int line = value.optInt("line", -1);
        if (sdp.isEmpty() || line < 0) return;
        IceCandidate candidate = new IceCandidate(value.isNull("mid") ? null : value.optString("mid"), line, sdp);
        if (answered) connection.addIceCandidate(candidate);
        else if (pendingRemote.size() < 256) pendingRemote.add(candidate);
    }

    private void sendCandidate(IceCandidate candidate) {
        listener.signal("candidate", Wire.json("candidate", candidate.sdp, "mid", candidate.sdpMid,
                "line", candidate.sdpMLineIndex));
    }

    void statistics(Consumer<org.webrtc.RTCStatsReport> callback) {
        if (!closed) connection.getStats(report -> post(() -> callback.accept(report)));
    }

    boolean isControlOpen() { return !closed && control.state() == DataChannel.State.OPEN; }

    void input(JSONObject value) {
        if (!isControlOpen()) return;
        long buffered = control.bufferedAmount();
        String kind = value.optString("kind");
        if (buffered >= 24 * 1024 && (kind.equals("move") || kind.equals("scroll"))) return;
        byte[] data = value.toString().getBytes(StandardCharsets.UTF_8);
        if (buffered >= 128 * 1024 || !control.send(new DataChannel.Buffer(ByteBuffer.wrap(data), false))) {
            listener.failed("控制通道发送失败，请重新连接");
        }
    }

    private void post(Runnable runnable) {
        main.post(() -> { if (!closed) runnable.run(); });
    }

    private SdpObserver sdpCallback(String error, Consumer<SessionDescription> success) {
        return new SdpObserver() {
            @Override public void onCreateSuccess(SessionDescription value) { post(() -> success.accept(value)); }
            @Override public void onSetSuccess() { post(() -> success.accept(null)); }
            @Override public void onCreateFailure(String description) { post(() -> listener.failed(error)); }
            @Override public void onSetFailure(String description) { post(() -> listener.failed(error)); }
        };
    }

    @Override public void close() {
        if (closed) return;
        closed = true;
        if (video != null) video.removeSink(surface);
        control.unregisterObserver();
        control.close();
        control.dispose();
        connection.dispose();
    }

    private final class Observer implements PeerConnection.Observer {
        @Override public void onConnectionChange(PeerConnection.PeerConnectionState state) {
            post(() -> listener.connectionChanged(state));
        }
        @Override public void onIceCandidate(IceCandidate candidate) {
            post(() -> {
                if (offered) sendCandidate(candidate);
                else if (pendingLocal.size() < 256) pendingLocal.add(candidate);
            });
        }
        @Override public void onTrack(RtpTransceiver transceiver) {
            MediaStreamTrack track = transceiver.getReceiver().track();
            if (track instanceof VideoTrack incoming) {
                post(() -> {
                    if (video != null) video.removeSink(surface);
                    video = incoming;
                    video.addSink(surface);
                });
            }
        }
        @Override public void onDataChannel(DataChannel unexpected) {
            unexpected.close();
            unexpected.dispose();
        }
        @Override public void onSignalingChange(PeerConnection.SignalingState state) {}
        @Override public void onIceConnectionChange(PeerConnection.IceConnectionState state) {}
        @Override public void onIceConnectionReceivingChange(boolean receiving) {}
        @Override public void onIceGatheringChange(PeerConnection.IceGatheringState state) {}
        @Override public void onIceCandidatesRemoved(IceCandidate[] candidates) {}
        @Override public void onAddStream(MediaStream stream) {}
        @Override public void onRemoveStream(MediaStream stream) {}
        @Override public void onRenegotiationNeeded() {}
    }
}
