package com.taoscreen.remote;

import android.annotation.SuppressLint;
import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.res.Configuration;
import android.content.res.ColorStateList;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.text.InputType;
import android.view.Gravity;
import android.view.View;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.inputmethod.InputMethodManager;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

import org.json.JSONArray;
import org.json.JSONObject;
import org.webrtc.PeerConnection;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Consumer;

import okhttp3.Response;
import okhttp3.WebSocket;
import okhttp3.WebSocketListener;

public final class MainActivity extends Activity {
    private static final int BACKGROUND = 0xff101916, PANEL = 0xff1b2924, BORDER = 0xff344b42;
    private static final int TEXT = 0xffeff7f2, MUTED = 0xffadc2b7, GREEN = 0xff63e6be, ERROR = 0xffffb9a8;
    private static final long CONTROL = 1L << 18, COMMAND = 1L << 20;

    private final Handler ui = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private SessionStore store;
    private String deviceId;
    private boolean destroyed;
    private boolean busy;
    private FrameLayout root;
    private TextView notice;
    private EditText serverField;
    private TaoApi api;
    private TaoApi loginApi;
    private JSONObject providers;
    private Signal signal;
    private List<TaoApi.Peer> peers = java.util.Collections.emptyList();
    private DesktopRtc.Engine engine;
    private Viewing viewing;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        store = new SessionStore(this);
        deviceId = store.deviceId();
        root = new FrameLayout(this);
        root.setBackgroundColor(BACKGROUND);
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
            root.setOnApplyWindowInsetsListener((view, insets) -> {
                android.graphics.Insets inset = insets.getInsets(WindowInsets.Type.systemBars()
                        | WindowInsets.Type.displayCutout() | WindowInsets.Type.ime());
                view.setPadding(inset.left, inset.top, inset.right, inset.bottom);
                return insets;
            });
        }
        setContentView(root);
        if (Build.VERSION.SDK_INT >= 33) {
            getOnBackInvokedDispatcher().registerOnBackInvokedCallback(
                    android.window.OnBackInvokedDispatcher.PRIORITY_DEFAULT, this::back);
        }
        showLogin("正在读取登录状态…");
        Uri callback = callbackFrom(getIntent());
        setIntent(new Intent());
        run(() -> store.load(deviceId), value -> {
            if (value != null) openAccount(value);
            else if (callback != null) finishOAuth(callback);
            else showLogin("");
        }, error -> showLogin("读取已保存的登录失败，请重新登录"));
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        Uri callback = callbackFrom(intent);
        if (callback != null && api == null && !busy) finishOAuth(callback);
    }

    private Uri callbackFrom(Intent intent) {
        return Intent.ACTION_VIEW.equals(intent.getAction()) ? intent.getData() : null;
    }

    @Override protected void onPause() {
        if (viewing != null) viewing.releaseInput();
        super.onPause();
    }

    @Override protected void onStop() {
        if (viewing != null) endViewing("已离开应用，远程连接已结束", true);
        super.onStop();
    }

    @Override protected void onDestroy() {
        destroyed = true;
        if (viewing != null) {
            signalMessage("end", viewing.id, viewing.device.id(), null);
            viewing.close();
            viewing = null;
        }
        closeSignal();
        if (engine != null) engine.close();
        worker.shutdown();
        ui.removeCallbacksAndMessages(null);
        super.onDestroy();
    }

    @SuppressLint("GestureBackNavigation")
    @Override public void onBackPressed() {
        // 旧版系统的返回键使用该入口。
        back();
    }

    private void back() {
        if (viewing != null) endViewing("已结束连接", true);
        else finish();
    }

    private void showLogin(String message) {
        LinearLayout body = page();
        ImageView logo = new ImageView(this);
        logo.setImageResource(R.drawable.taoscreen_logo);
        body.addView(logo, new LinearLayout.LayoutParams(dp(62), dp(62)));
        title(body, "TaoScreen", "手机远程控制 Mac");
        LinearLayout card = card(body);
        label(card, "登录到 TaoScreen", 20, TEXT, true);
        label(card, "服务器地址", 13, MUTED, false);
        serverField = field("https://", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
        serverField.setText(loginApi == null ? store.lastServer() : loginApi.server());
        card.addView(serverField);
        button(card, loginApi == null ? "检查服务器" : "更换服务器", false, this::checkServer);
        if (providers != null) {
            JSONArray available = providers.optJSONArray("providers");
            int count = 0;
            if (available != null) for (int i = 0; i < available.length(); i++) {
                JSONObject provider = available.optJSONObject(i);
                if (provider == null || !provider.optBoolean("enabled")) continue;
                String id = provider.optString("id");
                if (!id.equals("github") && !id.equals("google")) continue;
                count++;
                button(card, id.equals("google") ? "使用 Google 登录" : "使用 GitHub 登录", true,
                        () -> startOAuth(id));
            }
            if (providers.optBoolean("password_login")) {
                count++;
                EditText email = field("邮箱", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_EMAIL_ADDRESS);
                EditText password = field("密码", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
                card.addView(email);
                card.addView(password);
                button(card, "邮箱登录", true, () -> passwordLogin(email, password));
            }
            if (count == 0) label(card, "该服务器未启用可用的登录方式", 14, ERROR, false);
        }
        notice = label(body, message, 14, MUTED, false);
    }

    private void checkServer() {
        if (busy) return;
        TaoApi target;
        try { target = new TaoApi(serverField.getText().toString(), deviceId); }
        catch (IOException error) { status(error.getMessage(), true); return; }
        hideKeyboard();
        loginApi = null;
        providers = null;
        store.rememberServer(target.server());
        showLogin("正在检查服务器…");
        run(() -> {
            store.clearOAuth();
            return target.providers();
        }, result -> {
            loginApi = target;
            providers = result;
            showLogin("请选择登录方式");
        }, error -> status(message(error), true));
    }

    private boolean selectedServerMatches() {
        try {
            if (loginApi != null && loginApi.server().equals(new TaoApi(serverField.getText().toString(), deviceId).server())) return true;
        } catch (IOException ignored) {
            // 编辑过的地址需先通过服务标识检查。
        }
        status("请先检查修改后的服务器地址", true);
        return false;
    }

    private void passwordLogin(EditText email, EditText password) {
        if (busy || !selectedServerMatches()) return;
        String user = email.getText().toString().trim(), secret = password.getText().toString();
        if (user.isEmpty() || secret.isEmpty()) { status("请填写邮箱和密码", true); return; }
        TaoApi target = loginApi;
        password.setText("");
        hideKeyboard();
        status("正在登录…", false);
        run(() -> {
            store.clearOAuth();
            target.login(user, secret);
            store.save(target);
            return target;
        }, this::openAccount, error -> status(message(error), true));
    }

    private void startOAuth(String provider) {
        if (busy || !selectedServerMatches()) return;
        TaoApi target = loginApi;
        status("正在打开浏览器授权…", false);
        run(() -> {
            TaoApi.OAuth oauth = target.newOAuth(provider);
            Uri url = target.startOAuth(oauth);
            store.saveOAuth(target, oauth);
            return url;
        }, url -> {
            try { startActivity(new Intent(Intent.ACTION_VIEW, url).addCategory(Intent.CATEGORY_BROWSABLE)); }
            catch (android.content.ActivityNotFoundException error) {
                store.clearOAuth();
                status("设备没有可打开授权页面的浏览器", true);
            }
        }, error -> status(message(error), true));
    }

    private void finishOAuth(Uri callback) {
        status("正在完成浏览器登录…", false);
        run(() -> {
            JSONObject pending = store.oauth();
            if (pending == null) throw new IOException("找不到这次浏览器登录，请重新发起授权");
            String state = pending.getString("state");
            if (callback.getQueryParameters("state").size() != 1 || !state.equals(callback.getQueryParameter("state"))) {
                throw new IOException("浏览器回调与本次登录不匹配");
            }
            TaoApi target = new TaoApi(pending.getString("server"), deviceId);
            try {
                target.finishOAuth(new TaoApi.OAuth(pending.getString("provider"), state,
                        pending.getString("verifier"), pending.getLong("started")), callback);
                store.save(target);
            } finally { store.clearOAuth(); }
            return target;
        }, this::openAccount, error -> status(message(error), true));
    }

    private void openAccount(TaoApi value) {
        api = value;
        value.onRefresh(() -> store.save(value));
        providers = null;
        loginApi = null;
        peers = java.util.Collections.emptyList();
        showDevices("正在连接桌面信令…");
        startSignal();
    }

    private void showDevices(String message) {
        LinearLayout body = page();
        title(body, "远程设备", api.credentials().email());
        LinearLayout actions = new LinearLayout(this);
        body.addView(actions);
        button(actions, "刷新设备", false, () -> refreshDevices("正在刷新设备…"));
        button(actions, "退出登录", false, this::confirmLogout);
        notice = label(body, message, 14, MUTED, false);
        if (peers.isEmpty()) {
            LinearLayout empty = card(body);
            label(empty, "暂无在线设备", 19, TEXT, true);
            label(empty, "在 Mac 登录同一账号并开启远程桌面，再刷新设备。", 14, MUTED, false);
        }
        for (TaoApi.Peer peer : peers) {
            LinearLayout tile = card(body);
            label(tile, peer.name(), 19, TEXT, true);
            button(tile, "连接", true, () -> connect(peer)).setContentDescription("连接 " + peer.name());
        }
    }

    private void refreshDevices(String message) {
        if (busy || viewing != null) return;
        if (signal == null) { startSignal(); return; }
        if (!signal.ready) return;
        status(message, false);
        TaoApi target = api;
        Signal expected = signal;
        run(target::peers, values -> {
            if (api != target || signal != expected) return;
            peers = values;
            showDevices("账号直连已就绪");
        }, error -> { if (api == target && signal == expected) accountError(error); });
    }

    private void confirmLogout() {
        if (busy) return;
        new AlertDialog.Builder(this).setTitle("退出当前账号？")
                .setNegativeButton("取消", null).setPositiveButton("退出登录", (dialog, which) -> {
                    TaoApi target = api;
                    run(() -> {
                        try { target.logout(); }
                        catch (TaoApi.ApiError error) { if (error.status != 401) throw error; }
                        store.clearSession();
                        return null;
                    }, ignored -> {
                        if (api == target) signedOut("已退出登录");
                    }, error -> { if (api == target) accountError(error); });
                }).show();
    }

    private void signedOut(String message) {
        if (viewing != null) endViewing(message, false);
        closeSignal();
        api = null;
        peers = java.util.Collections.emptyList();
        showLogin(message);
    }

    private void accountError(Exception error) {
        if (error instanceof TaoApi.ApiError apiError && apiError.status == 401) {
            expireLogin();
        } else if (viewing != null) endViewing(message(error), true);
        else status(message(error), true);
    }

    private void expireLogin() {
        worker.execute(() -> { try { store.clearSession(); } catch (IOException error) {
            ui.post(() -> { if (!destroyed && api == null) status(message(error), true); });
        } });
        signedOut("登录已失效，请重新登录");
    }

    private void startSignal() {
        if (signal != null || api == null || busy) return;
        Signal expected = new Signal();
        signal = expected;
        TaoApi target = api;
        status("正在连接桌面信令…", false);
        run(() -> target.openSignal(expected), socket -> {
            if (signal != expected) socket.cancel();
            else expected.socket = socket;
            if (signal == expected && expected.ready) refreshDevices("正在读取在线设备…");
        }, error -> {
            if (signal != expected) return;
            if (viewing != null && viewing.recovering && error instanceof IOException
                    && !(error instanceof javax.net.ssl.SSLException) && !(error instanceof TaoApi.ApiError)) {
                signalLost(expected, "暂时无法恢复桌面信令");
                return;
            }
            closeSignal();
            accountError(error);
        });
    }

    private void closeSignal() {
        Signal previous = signal;
        signal = null;
        if (previous != null && previous.socket != null) previous.socket.close(1000, null);
    }

    private final class Signal extends WebSocketListener {
        WebSocket socket;
        boolean ready;
        boolean keepalive, resume;
        @Override public void onMessage(WebSocket current, String text) {
            ui.post(() -> {
                if (signal != this || destroyed) return;
                socket = current;
                try { receive(this, new JSONObject(text)); }
                catch (org.json.JSONException error) {
                    resume = false;
                    if (viewing != null) endViewing("服务端信令格式无效", false);
                    signalLost(this, "服务端信令格式无效");
                }
            });
        }
        @Override public void onClosing(WebSocket current, int code, String reason) {
            current.close(1000, null);
            ui.post(() -> {
                if (signal != this || destroyed) return;
                if (code == 4001) expireLogin();
                else signalLost(this, "桌面信令已断开，请刷新设备");
            });
        }
        @Override public void onFailure(WebSocket current, Throwable error, Response response) {
            int code = response == null ? 0 : response.code();
            if (response != null) response.close();
            ui.post(() -> {
                if (signal != this || destroyed) return;
                if (code == 401) expireLogin();
                else if (code == 403 || error instanceof javax.net.ssl.SSLException) {
                    closeSignal();
                    if (viewing != null) endViewing("无法验证信令服务或设备授权", false);
                    else showDevices("无法验证信令服务或设备授权");
                }
                else signalLost(this, code == 409 ? "此设备已有信令连接，请稍后刷新" : "无法连接桌面信令，请刷新设备");
            });
        }
    }

    private void signalLost(Signal expected, String reason) {
        if (signal != expected) return;
        closeSignal();
        peers = java.util.Collections.emptyList();
        if (viewing != null && (viewing.recovering || (viewing.established && expected.resume))) {
            viewing.recoverSignal();
        } else if (viewing != null) endViewing(reason, false);
        else showDevices(reason);
    }

    private boolean signalMessage(String type, String id, String to, JSONObject payload) {
        if (signal == null || !signal.ready || signal.socket == null) return false;
        return signal.socket.send(TaoApi.json("type", type, "id", id, "to", to, "payload", payload).toString());
    }

    private void receive(Signal connection, JSONObject event) {
        String type = event.optString("type");
        JSONObject payload = event.optJSONObject("payload");
        if (payload == null) payload = new JSONObject();
        String id = event.optString("id");
        String from = event.optString("from");
        switch (type) {
            case "hello" -> {
                connection.ready = true;
                connection.keepalive = payload.optBoolean("keepalive");
                connection.resume = payload.optBoolean("resume");
                if (viewing != null && viewing.recovering) {
                    viewing.resumeToken = UUID.randomUUID().toString();
                    if (!connection.resume) endViewing("服务端不支持恢复原会话", false);
                    else if (!signalMessage("resume", viewing.id, viewing.device.id(),
                            TaoApi.json("resume_token", viewing.resumeToken))) signalLost(connection, "恢复请求未能发送");
                } else if (!busy) refreshDevices("正在读取在线设备…");
            }
            case "peers_changed" -> {
                if (viewing == null) refreshDevices("正在更新设备列表…");
            }
            case "session_revoked" -> expireLogin();
            case "heartbeat" -> {
                if (viewing != null && viewing.established && !viewing.recovering && connection.keepalive) {
                    signalMessage("keepalive", viewing.id, viewing.device.id(), null);
                }
            }
            case "invite" -> {
                if (!id.isEmpty() && !from.isEmpty()) signalMessage("reject", id, from, TaoApi.json("message", "安卓客户端当前仅作为控制端"));
            }
            default -> {
                Viewing current = viewing;
                if (current == null || !current.id.equalsIgnoreCase(id)
                        || (!type.equals("error") && !current.device.id().equalsIgnoreCase(from))) return;
                switch (type) {
                    case "resumed" -> {
                        if (!current.recovering || current.resumeToken == null ||
                                !current.resumeToken.equals(payload.optString("resume_token"))) return;
                        current.recovering = false;
                        current.resumeToken = null;
                        ui.removeCallbacks(current.recoveryDeadline);
                        ui.removeCallbacks(current.reconnect);
                        current.attempt = 0;
                        for (JSONObject candidate : current.queuedIce) {
                            if (!signalMessage("candidate", current.id, current.device.id(), candidate)) {
                                endViewing("未能恢复媒体连接", false);
                                return;
                            }
                        }
                        current.queuedIce.clear();
                        current.updateControls();
                        if (!current.connected) current.scheduleRestart();
                    }
                    case "accept" -> {
                        if (current.accepted) return;
                        current.accepted = true;
                        current.controlAllowed = payload.optBoolean("control");
                        current.displayStatus("正在建立加密连接…");
                        current.arm(40_000, "画面连接超时，请检查网络和中继配置");
                        try {
                            current.rtc = new DesktopRtc(engine, current.surface, current.ice, current);
                            current.rtc.offer();
                        } catch (RuntimeException error) { current.failed("无法初始化远程桌面"); }
                    }
                    case "answer" -> { if (current.rtc != null) current.rtc.answer(payload.optString("sdp")); }
                    case "candidate" -> { if (current.rtc != null) current.rtc.candidate(payload); }
                    case "end", "reject", "error" -> endViewing(payload.optString("message",
                            type.equals("end") ? "对方已结束共享" : type.equals("reject") ? "对方拒绝了连接" : "连接请求失败"), false);
                    default -> { }
                }
            }
        }
    }

    private void connect(TaoApi.Peer device) {
        if (busy || viewing != null || signal == null || !signal.ready) return;
        TaoApi target = api;
        Signal expected = signal;
        status("正在准备连接 " + device.name() + "…", false);
        run(target::iceServers, ice -> {
            if (signal != expected || api != target) return;
            try {
                if (engine == null) engine = new DesktopRtc.Engine(this);
                viewing = new Viewing(device, ice);
                if (!signalMessage("invite", viewing.id, device.id(), TaoApi.json("videoPreset", "standard"))) {
                    endViewing("未能发送连接请求，请刷新设备", false);
                } else viewing.arm(60_000, "对方未在有效期内确认，请重新连接");
            } catch (RuntimeException error) { endViewing("无法初始化远程桌面，请重新连接", true); }
        }, error -> { if (api == target && signal == expected) accountError(error); });
    }

    private void endViewing(String message, boolean notify) {
        Viewing current = viewing;
        if (current != null) {
            current.releaseInput();
            if (notify) signalMessage("end", current.id, current.device.id(), null);
            current.close();
            viewing = null;
        }
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED);
        showDevices(message);
    }

    private final class Viewing implements DesktopRtc.Listener {
        final String id = UUID.randomUUID().toString();
        final TaoApi.Peer device;
        final List<PeerConnection.IceServer> ice;
        final RemoteSurface surface;
        final TextView sessionStatus;
        final TextView modeButton;
        final TextView keyboardButton;
        final TextView shortcutsButton;
        DesktopRtc rtc;
        Runnable timeout;
        boolean established, recovering, connected, mediaDisconnected;
        String resumeToken;
        int attempt;
        final List<JSONObject> queuedIce = new ArrayList<>();
        final Runnable reconnect = this::retrySignal;
        final Runnable recoveryDeadline = () -> {
            if (viewing == this && recovering) endViewing("信令未能在一分钟内恢复，请重新连接", false);
        };
        final Runnable restart = () -> {
            if (viewing == this && !connected && !recovering && rtc != null) rtc.restartIce();
        };

        void scheduleRestart() {
            ui.removeCallbacks(restart);
            ui.postDelayed(restart, 2000);
        }

        void retrySignal() {
            if (viewing != this || !recovering || destroyed || signal != null) return;
            if (busy) ui.postDelayed(reconnect, 250);
            else startSignal();
        }

        void recoverSignal() {
            if (!recovering) {
                releaseInput();
                recovering = true;
                updateControls();
                ui.postDelayed(recoveryDeadline, 60_000);
            }
            resumeToken = null;
            displayStatus("信令中断，正在验证原会话…");
            ui.removeCallbacks(reconnect);
            ui.postDelayed(reconnect, 1000L << Math.min(3, attempt++));
        }
        RemoteSurface.Mode mode = RemoteSurface.Mode.TOUCH;
        boolean accepted, controlAllowed, channelOpen, remoteLocked, videoReady;

        Viewing(TaoApi.Peer device, List<PeerConnection.IceServer> ice) {
            this.device = device;
            this.ice = ice;
            LinearLayout layout = new LinearLayout(MainActivity.this);
            layout.setOrientation(LinearLayout.VERTICAL);
            layout.setBackgroundColor(BACKGROUND);
            root.removeAllViews();
            root.addView(layout, new FrameLayout.LayoutParams(-1, -1));
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

            LinearLayout top = new LinearLayout(MainActivity.this);
            top.setGravity(Gravity.CENTER_VERTICAL);
            top.setPadding(dp(8), dp(3), dp(8), dp(3));
            layout.addView(top);
            LinearLayout heading = new LinearLayout(MainActivity.this);
            heading.setOrientation(LinearLayout.VERTICAL);
            heading.setPadding(dp(8), 0, dp(8), 0);
            top.addView(heading, new LinearLayout.LayoutParams(0, -2, 1));
            TextView name = label(heading, device.name(), 16, TEXT, true);
            name.setSingleLine();
            name.setEllipsize(android.text.TextUtils.TruncateAt.END);
            sessionStatus = label(heading, "等待 Mac 确认…", 13, MUTED, false);
            tool(top, "结束", () -> endViewing("已结束连接", true));

            surface = new RemoteSurface(MainActivity.this, engine.egl.getEglBaseContext(), this::input, () -> {
                videoReady = true;
                updateControls();
            });
            layout.addView(surface, new LinearLayout.LayoutParams(-1, 0, 1));

            HorizontalScrollView scroller = new HorizontalScrollView(MainActivity.this);
            scroller.setHorizontalScrollBarEnabled(false);
            scroller.setFillViewport(true);
            layout.addView(scroller, new LinearLayout.LayoutParams(-1, -2));
            LinearLayout tools = new LinearLayout(MainActivity.this);
            tools.setGravity(Gravity.CENTER);
            tools.setPadding(dp(4), dp(3), dp(4), dp(3));
            scroller.addView(tools);
            modeButton = tool(tools, "触屏", this::selectMode);
            keyboardButton = tool(tools, "键盘", this::showKeyboard);
            shortcutsButton = tool(tools, "快捷键", this::showShortcuts);
            tool(tools, "适配", surface::resetZoom).setContentDescription("恢复画面适配");
            tool(tools, "旋转", () -> setRequestedOrientation(
                    getResources().getConfiguration().orientation == Configuration.ORIENTATION_LANDSCAPE
                            ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT : ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE));
            updateControls();
        }

        void arm(long delay, String reason) {
            disarm();
            timeout = () -> { if (viewing == this) endViewing(reason, true); };
            ui.postDelayed(timeout, delay);
        }

        private void disarm() {
            if (timeout != null) ui.removeCallbacks(timeout);
            timeout = null;
        }

        void displayStatus(String value) { sessionStatus.setText(value); }

        boolean inputAllowed() {
            return !recovering && connected && channelOpen && controlAllowed && !remoteLocked && videoReady
                    && mode != RemoteSurface.Mode.VIEW;
        }

        private void updateControls() {
            surface.setInputMode(mode, inputAllowed());
            keyboardButton.setEnabled(inputAllowed());
            shortcutsButton.setEnabled(inputAllowed());
            keyboardButton.setAlpha(inputAllowed() ? 1 : .4f);
            shortcutsButton.setAlpha(inputAllowed() ? 1 : .4f);
            if (recovering) { displayStatus("正在恢复原会话…"); return; }
            if (mediaDisconnected) { displayStatus("网络不稳定，正在等待恢复…"); return; }
            if (!connected) return;
            if (!videoReady) displayStatus("已连接 · 等待第一帧");
            else if (remoteLocked) displayStatus("Mac 已锁屏 · 仅观看");
            else if (!controlAllowed || mode == RemoteSurface.Mode.VIEW) displayStatus("已连接 · 仅观看");
            else if (!channelOpen) displayStatus("已连接 · 正在准备控制通道");
            else displayStatus("已连接 · " + (mode == RemoteSurface.Mode.TRACKPAD ? "触控板" : "触屏"));
            if (videoReady && (!controlAllowed || channelOpen)) disarm();
        }

        private void selectMode() {
            String[] labels = {"触屏", "触控板", "仅观看"};
            new AlertDialog.Builder(MainActivity.this).setTitle("操作方式").setSingleChoiceItems(labels, mode.ordinal(), (dialog, which) -> {
                releaseInput();
                mode = RemoteSurface.Mode.values()[which];
                modeButton.setText(labels[which]);
                updateControls();
                dialog.dismiss();
            }).setNegativeButton("取消", null).show();
        }

        private void showKeyboard() {
            if (!inputAllowed()) return;
            LinearLayout editor = new LinearLayout(MainActivity.this);
            editor.setPadding(dp(20), dp(4), dp(20), dp(8));
            EditText text = field("在此输入或粘贴", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
            text.setSingleLine(false);
            text.setMinLines(2);
            text.setMaxLines(5);
            editor.addView(text, new LinearLayout.LayoutParams(-1, -2));
            AlertDialog dialog = new AlertDialog.Builder(MainActivity.this).setTitle("向 Mac 输入文字").setView(editor)
                    .setNegativeButton("取消", null).setPositiveButton("发送", null).create();
            dialog.setOnShowListener(ignored -> {
                dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
                        | WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
                text.requestFocus();
                text.post(() -> getSystemService(InputMethodManager.class).showSoftInput(text, InputMethodManager.SHOW_IMPLICIT));
                dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(button -> {
                    if (viewing != this || !inputAllowed()) { dialog.dismiss(); return; }
                    String value = text.getText().toString();
                    JSONObject clipboard = TaoApi.json("kind", "clipboard", "text", value, "transient", true);
                    if (value.getBytes(StandardCharsets.UTF_8).length > 16 * 1024
                            || clipboard.toString().getBytes(StandardCharsets.UTF_8).length > 32 * 1024) {
                        text.setError("文字过长，请分段发送");
                        return;
                    }
                    if (!value.isEmpty()) {
                        releaseInput();
                        input(clipboard);
                        keyCombo(9, COMMAND); // ⌘V
                    }
                    dialog.dismiss();
                });
            });
            dialog.show();
        }

        private void showShortcuts() {
            if (!inputAllowed()) return;
            String[] labels = {"Esc", "Tab", "回车", "退格", "上", "下", "左", "右",
                    "全选 ⌘A", "复制 ⌘C", "粘贴 ⌘V", "撤销 ⌘Z", "切换应用 ⌘Tab",
                    "显示桌面 F11", "调度中心 ⌃↑"};
            int[] codes = {53, 48, 36, 51, 126, 125, 123, 124, 0, 8, 9, 6, 48, 103, 126};
            long[] flags = {0, 0, 0, 0, 0, 0, 0, 0, COMMAND, COMMAND, COMMAND,
                    COMMAND, COMMAND, 0, CONTROL};
            new AlertDialog.Builder(MainActivity.this).setTitle("Mac 快捷键")
                    .setItems(labels, (dialog, which) -> keyCombo(codes[which], flags[which])).show();
        }

        void input(JSONObject event) {
            if (inputAllowed() && rtc != null) rtc.input(event);
        }

        private void keyCombo(int code, long flags) {
            int modifier = modifierKey(flags);
            if (modifier >= 0) key(modifier, true, flags);
            key(code, true, flags);
            key(code, false, flags);
            if (modifier >= 0) key(modifier, false, 0);
        }

        void key(int code, boolean down, long flags) {
            input(TaoApi.json("kind", "key", "key", code, "down", down, "flags", flags));
        }

        void releaseInput() {
            surface.clearGesture();
            if (rtc != null && channelOpen && controlAllowed) rtc.input(TaoApi.json("kind", "release"));
        }

        @Override public void signal(String type, JSONObject payload) {
            if (recovering && type.equals("candidate")) {
                if (queuedIce.size() < 256) queuedIce.add(payload);
                return;
            }
            if (viewing == this && !signalMessage(type, id, device.id(), payload)) failed("未能发送桌面信令");
        }

        @Override public void connectionChanged(PeerConnection.PeerConnectionState state) {
            if (viewing != this) return;
            switch (state) {
                case CONNECTED -> {
                    if (connected) return;
                    ui.removeCallbacks(restart);
                    mediaDisconnected = false;
                    established = connected = true;
                    arm(20_000, "已连接，但未收到画面或控制通道");
                    updateControls();
                }
                case DISCONNECTED -> {
                    if (mediaDisconnected) return;
                    mediaDisconnected = true;
                    releaseInput();
                    connected = videoReady = false;
                    surface.awaitNextFrame();
                    if (established && !recovering) scheduleRestart();
                    updateControls();
                    displayStatus("网络不稳定，正在等待恢复…");
                    arm(18_000, "画面连接已断开，请重新连接");
                }
                case FAILED, CLOSED -> failed("画面连接已断开，请重新连接");
                default -> { }
            }
        }

        @Override public void channelChanged(boolean open) {
            if (viewing != this) return;
            boolean wasOpen = channelOpen;
            channelOpen = open;
            if (!open && wasOpen && controlAllowed) failed("控制通道已关闭，请重新连接");
            else updateControls();
        }

        @Override public void remoteLockChanged(boolean locked) {
            if (viewing != this) return;
            if (locked) releaseInput();
            remoteLocked = locked;
            updateControls();
        }

        @Override public void failed(String message) {
            if (viewing == this) endViewing(message, true);
        }

        void close() {
            ui.removeCallbacks(reconnect);
            ui.removeCallbacks(recoveryDeadline);
            ui.removeCallbacks(restart);
            disarm();
            if (rtc != null) rtc.close();
            surface.release();
            getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        }
    }

    private static int modifierKey(long flag) {
        if (flag == COMMAND) return 55;
        if (flag == CONTROL) return 59;
        return -1;
    }

    private interface Work<T> { T get() throws Exception; }

    private <T> void run(Work<T> work, Consumer<T> done, Consumer<Exception> failed) {
        busy = true;
        worker.execute(() -> {
            try {
                T value = work.get();
                ui.post(() -> { if (!destroyed) { busy = false; done.accept(value); } });
            } catch (Exception error) {
                ui.post(() -> { if (!destroyed) { busy = false; failed.accept(error); } });
            }
        });
    }

    private String message(Exception error) {
        if (error instanceof TaoApi.ApiError || error.getClass() == IOException.class) return error.getMessage();
        if (error instanceof java.net.SocketTimeoutException) return "访问服务超时，请检查网络后重试";
        if (error instanceof javax.net.ssl.SSLException) return "无法验证服务的 HTTPS 连接";
        if (error instanceof java.net.UnknownHostException || error instanceof java.net.ConnectException) {
            return "无法访问服务器，请检查地址和网络";
        }
        return "操作未完成，请检查服务器状态后重试";
    }

    private void status(String value, boolean error) {
        if (notice == null) return;
        notice.setText(value);
        notice.setTextColor(error ? ERROR : MUTED);
    }

    private LinearLayout page() {
        root.removeAllViews();
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        root.addView(scroll, new FrameLayout.LayoutParams(-1, -1));
        FrameLayout page = new FrameLayout(this);
        scroll.addView(page);
        LinearLayout body = new LinearLayout(this);
        body.setOrientation(LinearLayout.VERTICAL);
        body.setPadding(dp(22), dp(22), dp(22), dp(22));
        body.setFocusableInTouchMode(true);
        FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(-1, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL);
        page.addView(body, params);
        page.addOnLayoutChangeListener((view, l, t, r, b, oldL, oldT, oldR, oldB) -> {
            int width = Math.min(r - l, dp(580));
            if (width > 0 && params.width != width) {
                params.width = width;
                body.setLayoutParams(params);
            }
        });
        body.requestFocus();
        return body;
    }

    private void title(LinearLayout body, String heading, String subtitle) {
        label(body, heading, 35, TEXT, true);
        TextView text = label(body, subtitle, 15, MUTED, false);
        text.setPadding(0, dp(3), 0, dp(12));
    }

    private LinearLayout card(LinearLayout parent) {
        LinearLayout tile = new LinearLayout(this);
        tile.setOrientation(LinearLayout.VERTICAL);
        tile.setBackground(shape(PANEL, 20, BORDER));
        tile.setPadding(dp(16), dp(13), dp(16), dp(13));
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-1, -2);
        params.topMargin = dp(12);
        params.bottomMargin = dp(3);
        parent.addView(tile, params);
        return tile;
    }

    private TextView label(LinearLayout parent, String value, int size, int color, boolean strong) {
        TextView text = new TextView(this);
        text.setText(value);
        text.setTextColor(color);
        text.setTextSize(size);
        if (strong) text.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        text.setPadding(0, dp(4), 0, dp(3));
        parent.addView(text);
        return text;
    }

    private EditText field(String hint, int type) {
        EditText text = new EditText(this);
        text.setSingleLine();
        text.setInputType(type);
        text.setTextColor(TEXT);
        text.setHintTextColor(MUTED);
        text.setTextSize(15);
        text.setHint(hint);
        text.setMinHeight(dp(52));
        text.setSelectAllOnFocus(type == (InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI));
        return text;
    }

    private TextView button(LinearLayout parent, String title, boolean primary, Runnable action) {
        TextView text = button(title, primary, action);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                parent.getOrientation() == LinearLayout.VERTICAL ? -1 : -2, -2);
        params.topMargin = dp(7);
        if (parent.getOrientation() == LinearLayout.HORIZONTAL) params.rightMargin = dp(8);
        parent.addView(text, params);
        return text;
    }

    private TextView tool(LinearLayout parent, String title, Runnable action) {
        TextView text = button(title, false, action);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(-2, -2);
        params.setMarginStart(dp(2));
        params.setMarginEnd(dp(2));
        parent.addView(text, params);
        return text;
    }

    private TextView button(String title, boolean primary, Runnable action) {
        TextView button = new TextView(this) {
            @Override public CharSequence getAccessibilityClassName() { return android.widget.Button.class.getName(); }
        };
        button.setText(title);
        button.setGravity(Gravity.CENTER);
        button.setTextSize(14);
        button.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        button.setTextColor(primary ? 0xff09251b : TEXT);
        button.setMinHeight(dp(48));
        button.setMinWidth(dp(52));
        button.setPadding(dp(10), 0, dp(10), 0);
        button.setBackground(new RippleDrawable(ColorStateList.valueOf(0x337a9b8d),
                shape(primary ? GREEN : PANEL, 11, primary ? GREEN : BORDER), null));
        button.setFocusable(true);
        button.setOnClickListener(ignored -> action.run());
        return button;
    }

    private GradientDrawable shape(int fill, int radius, int stroke) {
        GradientDrawable background = new GradientDrawable();
        background.setColor(fill);
        background.setCornerRadius(dp(radius));
        background.setStroke(dp(1), stroke);
        return background;
    }

    private int dp(float value) { return Math.round(value * getResources().getDisplayMetrics().density); }
    private void hideKeyboard() {
        getSystemService(InputMethodManager.class).hideSoftInputFromWindow(root.getWindowToken(), 0);
    }
}
