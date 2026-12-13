package com.taoscreen.remote;

import android.app.Activity;
import android.content.Intent;
import java.util.List;
import io.flutter.embedding.engine.plugins.FlutterPlugin;
import io.flutter.embedding.engine.plugins.activity.ActivityAware;
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding;

/** 连接参数仅保留在进程内。进程重建时不从 Intent 恢复旧授权。 */
public final class TaoscreenEnginePlugin implements FlutterPlugin, ActivityAware, Messages.DesktopEngine {
    private Activity host;
    private Messages.DesktopEvents events;
    static Session active;

    static final class Session implements Messages.VoidResult {
        final String id, peer;
        final boolean control;
        final List<Messages.IceServer> servers;
        final Messages.DesktopEvents events;
        DesktopActivity screen;
        boolean paused;

        Session(String id, String peer, boolean control, List<Messages.IceServer> servers, Messages.DesktopEvents events) {
            this.id = id;
            this.peer = peer;
            this.control = control;
            this.servers = servers;
            this.events = events;
        }
        void finish(String reason) {
            if (active != this) return;
            active = null;
            if (screen != null) screen.shutdown();
            screen = null;
            if (reason != null) events.ended(id, reason, this);
        }
        public void success() {}
        public void error(Throwable error) { finish(null); }
    }

    public void onAttachedToEngine(FlutterPluginBinding binding) {
        events = new Messages.DesktopEvents(binding.getBinaryMessenger());
        Messages.DesktopEngine.setUp(binding.getBinaryMessenger(), this);
    }
    public void onDetachedFromEngine(FlutterPluginBinding binding) {
        Messages.DesktopEngine.setUp(binding.getBinaryMessenger(), null);
        if (active != null && active.events == events) active.finish(null);
        events = null;
    }
    public void onAttachedToActivity(ActivityPluginBinding binding) { host = binding.getActivity(); }
    public void onDetachedFromActivityForConfigChanges() { host = null; }
    public void onReattachedToActivityForConfigChanges(ActivityPluginBinding binding) { onAttachedToActivity(binding); }
    public void onDetachedFromActivity() { host = null; }

    @Override public void open(String session, String peer, Boolean control, List<Messages.IceServer> servers) {
        if (host == null || host.isFinishing() || active != null) throw new IllegalStateException("无法打开远程桌面");
        active = new Session(session, peer, control, servers, events);
        try {
            host.startActivity(new Intent(host, DesktopActivity.class).putExtra("session", session));
        } catch (RuntimeException e) {
            active = null;
            throw e;
        }
    }
    private boolean matches(String id) { return active != null && active.events == events && active.id.equals(id); }
    public void answer(String session, String sdp) {
        if (matches(session) && active.screen != null) active.screen.rtc.answer(sdp);
    }
    public void candidate(String session, String candidate, String mid, Long line) {
        if (matches(session) && active.screen != null) active.screen.rtc.candidate(
                Wire.json("candidate", candidate, "mid", mid, "line", line));
    }
    public void pauseInput(String session, Boolean paused) {
        if (!matches(session)) return;
        active.paused = paused;
        if (active.screen != null) active.screen.pauseInput(paused);
    }
    public void close(String session) { if (matches(session)) active.finish(null); }
}
