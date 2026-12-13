package com.taoscreen.remote;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.pm.ActivityInfo;
import android.content.res.ColorStateList;
import android.content.res.Configuration;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.RippleDrawable;
import android.os.*;
import android.text.InputType;
import android.view.*;
import android.view.inputmethod.InputMethodManager;
import android.widget.*;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import org.json.JSONObject;
import org.webrtc.PeerConnection;

public final class DesktopActivity extends Activity implements DesktopRtc.Listener {
    private final Handler ui = new Handler(Looper.getMainLooper());
    private TaoscreenEnginePlugin.Session session;
    private DesktopRtc.Engine engine;
    DesktopRtc rtc;
    private DesktopCanvas surface;
    private TextView traffic;
    private LinkMeter meter;
    private final Runnable sample = new Runnable() {
        @Override public void run() {
            LinkMeter active = meter;
            if (active == null || rtc == null) return;
            rtc.statistics(report -> {
                if (active != meter) return;
                traffic.setText(active.read(report));
                ui.postDelayed(this, 1000);
            });
        }
    };
    private TextView sessionStatus, modeButton, keyboardButton, shortcutsButton;
    private boolean connected, established, recovering, mediaDisconnected, controlAllowed, channelOpen, remoteLocked, videoReady;
    private DesktopCanvas.Mode mode = DesktopCanvas.Mode.TRACKPAD;
    private Runnable timeout;
    private final Runnable restart = () -> {
        if (rtc != null && !connected && !recovering) rtc.restartIce();
    };
    private void scheduleRestart() {
        ui.removeCallbacks(restart);
        ui.postDelayed(restart, 2000);
    }
    @Override protected void onCreate(Bundle saved) {
        super.onCreate(saved);
        session = TaoscreenEnginePlugin.active;
        if (session == null || !session.id.equals(getIntent().getStringExtra("session")) || session.screen != null) {
            session = null;
            finish();
            return;
        }
        session.screen = this;
        controlAllowed = session.control;
        recovering = session.paused;
        try {
            engine = new DesktopRtc.Engine(this);
            buildScreen();
            List<PeerConnection.IceServer> servers = new ArrayList<>();
            for (Messages.IceServer ice : session.servers) {
                PeerConnection.IceServer.Builder server = PeerConnection.IceServer.builder(ice.getUrls());
                if (ice.getUsername() != null) server.setUsername(ice.getUsername());
                if (ice.getCredential() != null) server.setPassword(ice.getCredential());
                servers.add(server.createIceServer());
            }
            rtc = new DesktopRtc(engine, surface, servers, this);
            rtc.offer();
        } catch (RuntimeException e) {
            session.finish("远程引擎初始化失败");
        }
    }

    void pauseInput(boolean paused) {
        if (paused) releaseInput();
        recovering = paused;
        updateControls();
        if (!paused && mediaDisconnected) scheduleRestart();
    }

    @Override public void signal(String type, JSONObject payload) {
        if ("offer".equals(type)) session.events.offer(session.id, payload.optString("sdp"), payload.optBoolean("iceRestart"), session);
        if ("candidate".equals(type)) session.events.candidate(session.id, payload.optString("candidate"),
                payload.optString("mid", null), payload.optLong("line"), session);
    }
    @Override protected void onPause() {
        if (rtc != null) releaseInput();
        super.onPause();
    }
    @Override protected void onStop() {
        if (session != null) session.finish("离开远程桌面，连接已结束");
        super.onStop();
    }
    void shutdown() {
        ui.removeCallbacksAndMessages(null);
        if (rtc != null) { releaseInput(); rtc.close(); rtc = null; }
        meter = null;
        if (surface != null) surface.release();
        if (engine != null) engine.close();
        if (!isFinishing()) finish();
    }
    private static final int BACKGROUND = 0xff101916, PANEL = 0xff1b2924, BORDER = 0xff344b42;
    private static final int TEXT = 0xffeff7f2, MUTED = 0xffadc2b7, GREEN = 0xff63e6be, ERROR = 0xffffb9a8;
    private static final long COMMAND = 1L << 20;

    private LinearLayout heading, dock, pad, keyPanel;
    private FrameLayout workspace;
    private ToolHandle handle;
    private boolean collapsed;
    private int previousWidth, previousHeight;

    private FrameLayout.LayoutParams frame(int w, int h, int gravity, int margin) {
        FrameLayout.LayoutParams params = new FrameLayout.LayoutParams(w, h, gravity);
        params.setMargins(margin, margin, margin, margin);
        return params;
    }

    private TextView action(String title, int icon, int tint, Runnable tap) {
        TextView item = new TextView(this);
        item.setText(title);
        item.setTextSize(11);
        item.setTextColor(tint);
        item.setGravity(Gravity.CENTER);
        item.setMinHeight(dp(52));
        item.setContentDescription(title);
        item.setBackground(new RippleDrawable(ColorStateList.valueOf(0x4463e6be), null, shape(-1, 12, -1)));
        android.graphics.drawable.Drawable image = getDrawable(icon).mutate();
        image.setTint(tint);
        item.setCompoundDrawablesWithIntrinsicBounds(null, image, null, null);
        item.setCompoundDrawablePadding(dp(3));
        item.setOnClickListener(v -> tap.run());
        return item;
    }

    private TextView dockItem(String title, int icon, Runnable tap) {
        TextView item = action(title, icon, TEXT, tap);
        dock.addView(item, new LinearLayout.LayoutParams(0, -2, 1));
        return item;
    }

    private void buildScreen() {
        FrameLayout root = new FrameLayout(this);
        root.setBackgroundColor(BACKGROUND);
        workspace = new FrameLayout(this);
        root.addView(workspace);
        setContentView(root);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        root.setOnApplyWindowInsetsListener((v, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                v.setPadding(safe.left, safe.top, safe.right, safe.bottom);
            }
            return insets;
        });
        surface = new DesktopCanvas(this, engine.egl.getEglBaseContext(), this::input, () -> {
            videoReady = true;
            updateControls();
        });
        workspace.addView(surface);
        heading = new LinearLayout(this);
        heading.setGravity(Gravity.CENTER_VERTICAL);
        heading.setBackground(shape(0xee121f20, 18, BORDER));
        heading.setPadding(dp(14), 0, dp(6), 0);
        LinearLayout info = new LinearLayout(this);
        info.setOrientation(LinearLayout.VERTICAL);
        heading.addView(info, new LinearLayout.LayoutParams(0, -2, 1));
        TextView name = label(info, session.peer, 15, TEXT, true);
        name.setSingleLine();
        name.setEllipsize(android.text.TextUtils.TruncateAt.END);
        sessionStatus = label(info, "正在建立加密连接…", 11, MUTED, false);
        traffic = label(info, "", 11, GREEN, false);
        traffic.setSingleLine();
        traffic.setTypeface(Typeface.MONOSPACE);
        traffic.setAutoSizeTextTypeUniformWithConfiguration(8, 11, 1, android.util.TypedValue.COMPLEX_UNIT_SP);
        heading.addView(action("断开", R.drawable.ts_power, ERROR, this::confirmEnd), new LinearLayout.LayoutParams(dp(50),-2));
        workspace.addView(heading);
        pad = makePad();
        workspace.addView(pad);
        dock = new LinearLayout(this);
        dock.setGravity(Gravity.CENTER);
        dock.setPadding(dp(4),dp(5),dp(4),dp(5));
        dock.setBackground(shape(0xf51b292b,22,0xff385151));
        dock.setElevation(dp(5));
        dock.setClickable(true);
        heading.setClickable(true);
        workspace.addView(dock);
        keyPanel = shortcutPanel();
        workspace.addView(keyPanel);
        if (!controlAllowed) mode = DesktopCanvas.Mode.VIEW;
        modeButton = dockItem(controlAllowed ? "触控板" : "仅观看", R.drawable.ts_pad, this::selectMode);
        modeButton.setEnabled(controlAllowed);
        modeButton.setTextColor(GREEN);
        keyboardButton = dockItem("键盘", R.drawable.ts_keyboard, this::showKeyboard);
        shortcutsButton = dockItem("快捷键", R.drawable.ts_keys, this::showShortcuts);
        dockItem("适配", R.drawable.ts_fit, surface::resetZoom);
        dockItem("更多", R.drawable.ts_more, this::more);
        dockItem("收起", R.drawable.ts_hide, () -> setCollapsed(true));
        handle = new ToolHandle();
        handle.setOnClickListener(v -> setCollapsed(false));
        handle.setImageResource(R.drawable.ts_pad);
        handle.setColorFilter(GREEN);
        handle.setBackground(shape(0xcb172827,22,BORDER));
        handle.setContentDescription("展开工具栏，可拖动");
        workspace.addView(handle, frame(dp(46),dp(46),Gravity.END|Gravity.CENTER_VERTICAL,dp(6)));
        workspace.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or,ob) -> {
            if (previousWidth == r-l && previousHeight == b-t) return;
            previousWidth = r-l;
            previousHeight = b-t;
            handle.setTranslationX(0);
            handle.setTranslationY(0);
            setCollapsed(previousWidth > previousHeight && connected && videoReady);
        });
        updateControls();
    }

    private LinearLayout makePad() {
        LinearLayout panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackground(shape(0xff182728,20,BORDER));
        TextView help = new TextView(this) {
            private final android.graphics.Paint dots = new android.graphics.Paint();
            @Override protected void onDraw(android.graphics.Canvas canvas) {
                dots.setColor(0x355b8885);
                for (int x=dp(14); x<getWidth(); x+=dp(18))
                    for (int y=dp(14); y<getHeight(); y+=dp(18))
                        if (Math.abs(y-getHeight()/2)>dp(29)) canvas.drawCircle(x,y,dp(1),dots);
                super.onDraw(canvas);
            }
            // 触控板与画面共用手势判定，单击的无障碍事件由 DesktopCanvas 发出。
            @android.annotation.SuppressLint("ClickableViewAccessibility")
            @Override public boolean onTouchEvent(MotionEvent event) { return surface.handle(event,true); }
            @Override public boolean performClick() { return super.performClick(); }
        };
        help.setText("单指移动鼠标  ·  双指滚动\n轻点左键  ·  双击按住拖动");
        help.setLineSpacing(dp(5),1);
        help.setTextColor(MUTED);
        help.setTextSize(13);
        help.setGravity(Gravity.CENTER);
        panel.addView(help,new LinearLayout.LayoutParams(-1,0,1));
        LinearLayout buttons = new LinearLayout(this);
        for (int i=0; i<2; i++) {
            final int key=i;
            TextView button = button(i==0?"左键":"右键",false,()->surface.mouseClick(key));
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(0,dp(48),1);
            lp.setMargins(dp(4),0,dp(4),dp(6));
            buttons.addView(button,lp);
        }
        panel.addView(buttons);
        return panel;
    }

    @android.annotation.SuppressLint("ViewConstructor")
    private final class ToolHandle extends ImageButton {
        ToolHandle() { super(DesktopActivity.this); }
        @Override public boolean performClick() { return super.performClick(); }
        float x,y,left,top;
        boolean moved;
        @Override public boolean onTouchEvent(MotionEvent e) {
            View v = this;
            switch (e.getActionMasked()) {
                case MotionEvent.ACTION_DOWN -> {
                    x=e.getRawX(); y=e.getRawY(); left=v.getX(); top=v.getY(); moved=false;
                }
                case MotionEvent.ACTION_MOVE -> {
                    float dx=e.getRawX()-x, dy=e.getRawY()-y;
                    moved |= Math.hypot(dx,dy)>dp(6);
                    if (moved) {
                        v.setX(Math.max(0,Math.min(previousWidth-v.getWidth(),left+dx)));
                        v.setY(Math.max(0,Math.min(previousHeight-v.getHeight(),top+dy)));
                    }
                }
                case MotionEvent.ACTION_UP -> { if (!moved) performClick(); }
                default -> { }
            }
            return true;
        }
    }

    private void setCollapsed(boolean value) {
        collapsed = value;
        keyPanel.setVisibility(View.GONE);
        heading.setVisibility(value ? View.GONE : View.VISIBLE);
        dock.setVisibility(value ? View.GONE : View.VISIBLE);
        handle.setVisibility(value ? View.VISIBLE : View.GONE);
        arrange();
    }

    private void arrange() {
        int w = previousWidth, h = previousHeight;
        if (w == 0 || h == 0) return;
        boolean split = !collapsed && inputAllowed() && mode == DesktopCanvas.Mode.TRACKPAD
                && h > w * 1.2f && h > dp(500);
        int width = Math.min(w - dp(20), dp(460));
        heading.setLayoutParams(frame(width,dp(70),Gravity.TOP|Gravity.CENTER_HORIZONTAL,dp(9)));
        dock.setLayoutParams(frame(width,dp(64),Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL,dp(10)));
        pad.setVisibility(split ? View.VISIBLE : View.GONE);
        int videoHeight = split ? Math.min(h-dp(316),Math.max(Math.round(h*.37f),Math.round(w*.57f))) : h;
        FrameLayout.LayoutParams video = frame(-1,videoHeight,Gravity.TOP,0);
        video.topMargin=split?dp(88):0;
        surface.setLayoutParams(video);
        FrameLayout.LayoutParams keys = frame(width, -2, Gravity.BOTTOM|Gravity.CENTER_HORIZONTAL, dp(10));
        keys.bottomMargin = dp(84);
        keyPanel.setLayoutParams(keys);
        if (split) {
            FrameLayout.LayoutParams section=frame(-1,-1,Gravity.TOP,dp(12));
            section.topMargin=video.topMargin+videoHeight+dp(12);
            section.bottomMargin=dp(86);
            pad.setLayoutParams(section);
        }
    }

    private void more() {
        new AlertDialog.Builder(this).setTitle("远程桌面").setItems(new String[]{"旋转屏幕","操作手势","断开连接"}, (dialog,index)->{
            if (index==0) setRequestedOrientation(getResources().getConfiguration().orientation==Configuration.ORIENTATION_LANDSCAPE
                    ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT:ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE);
            if (index==1) new AlertDialog.Builder(this).setTitle("操作手势")
                .setMessage("触控板：单指移动，轻点左键，双击按住拖动。\n\n触屏：点按目标，滑动拖拽。\n\n长按或双指轻点为右键。双指滑动滚动页面，捏合缩放画面，放大后双指移动视野。").setPositiveButton("知道了",null).show();
            if (index==2) confirmEnd();
        }).show();
    }

    private void confirmEnd() {
        new AlertDialog.Builder(this).setTitle("断开与 " + session.peer + " 的连接？")
            .setPositiveButton("断开",(d,i)->session.finish("已结束连接")).setNegativeButton("取消",null).show();
    }

    void arm(long delay, String reason) {
        disarm();
        timeout = () -> { if (rtc != null) session.finish(reason); };
        ui.postDelayed(timeout, delay);
    }

    private void disarm() {
        if (timeout != null) ui.removeCallbacks(timeout);
        timeout = null;
    }

    void displayStatus(String value) { sessionStatus.setText(value); }

    boolean inputAllowed() {
        return !recovering && connected && channelOpen && controlAllowed && !remoteLocked && videoReady
                && mode != DesktopCanvas.Mode.VIEW;
    }

    private void updateControls() {
        surface.setInputMode(mode, inputAllowed());
        if (recovering || mediaDisconnected || remoteLocked) setCollapsed(false);
        else arrange();
        keyboardButton.setEnabled(inputAllowed());
        shortcutsButton.setEnabled(inputAllowed());
        if (!inputAllowed()) keyPanel.setVisibility(View.GONE);
        keyboardButton.setAlpha(inputAllowed() ? 1 : .4f);
        shortcutsButton.setAlpha(inputAllowed() ? 1 : .4f);
        if (recovering) { displayStatus("正在恢复原会话…"); return; }
        if (mediaDisconnected) { displayStatus("网络不稳定，正在等待恢复…"); return; }
        if (!connected) return;
        if (!videoReady) displayStatus("已连接 · 等待第一帧");
        else if (remoteLocked) displayStatus("电脑已锁屏 · 仅观看");
        else if (!controlAllowed || mode == DesktopCanvas.Mode.VIEW) displayStatus("已连接 · 仅观看");
        else if (!channelOpen) displayStatus("已连接 · 正在准备控制通道");
        else displayStatus("已连接 · " + (mode == DesktopCanvas.Mode.TRACKPAD ? "触控板" : "触屏"));
        if (videoReady && (!controlAllowed || channelOpen)) disarm();
    }

    private void selectMode() {
        keyPanel.setVisibility(View.GONE);
        String[] labels = {"触屏 · 直接点按画面", "触控板 · 滑动控制鼠标", "仅观看 · 停用键鼠"};
        new AlertDialog.Builder(DesktopActivity.this).setTitle("操作方式").setSingleChoiceItems(labels, mode.ordinal(), (dialog, which) -> {
            releaseInput();
            mode = DesktopCanvas.Mode.values()[which];
            modeButton.setText(labels[which].split(" ")[0]);
            modeButton.setContentDescription(labels[which]);
            updateControls();
            dialog.dismiss();
        }).setNegativeButton("取消", null).show();
    }

    private void showKeyboard() {
        if (!inputAllowed()) return;
        keyPanel.setVisibility(View.GONE);
        LinearLayout editor = new LinearLayout(DesktopActivity.this);
        editor.setPadding(dp(20), dp(4), dp(20), dp(8));
        EditText text = field("在此输入或粘贴", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_MULTI_LINE);
        text.setSingleLine(false);
        text.setMinLines(2);
        text.setMaxLines(5);
        editor.addView(text, new LinearLayout.LayoutParams(-1, -2));
        AlertDialog dialog = new AlertDialog.Builder(this).setTitle("向电脑输入文字").setView(editor)
                .setNegativeButton("取消", null).setPositiveButton("发送", null).create();
        dialog.setOnShowListener(ignored -> {
            dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE
                    | WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
            text.requestFocus();
            text.post(() -> getSystemService(InputMethodManager.class).showSoftInput(text, InputMethodManager.SHOW_IMPLICIT));
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(button -> {
                if (rtc == null || !inputAllowed()) { dialog.dismiss(); return; }
                String value = text.getText().toString();
                JSONObject clipboard = Wire.json("kind", "clipboard", "text", value, "transient", true);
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
        dialog.getWindow().setGravity(Gravity.BOTTOM);
    }

    private void showShortcuts() {
        if (!inputAllowed()) return;
        releaseInput();
        keyPanel.setVisibility(keyPanel.getVisibility()==View.VISIBLE ? View.GONE : View.VISIBLE);
    }

    private LinearLayout shortcutPanel() {
        LinearLayout panel = new LinearLayout(this);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setBackground(shape(0xfc162324,18,BORDER));
        panel.setElevation(dp(6));
        panel.setClickable(true);
        panel.setPadding(dp(4),dp(4),dp(4),dp(4));
        String[] names={"Esc","Tab","退格","回车","←","↑","↓","→","全选","复制","粘贴","撤销"};
        int[] codes={53,48,51,36,123,126,125,124,0,8,9,6};
        for(int i=0;i<3;i++) {
            LinearLayout row=new LinearLayout(this);
            for(int j=0;j<4;j++) {
                int key=i*4+j;
                TextView item=button(names[key],false,()->keyCombo(codes[key],key>=8 ? COMMAND:0));
                LinearLayout.LayoutParams params=new LinearLayout.LayoutParams(0,dp(46),1);
                params.setMargins(dp(2),dp(2),dp(2),dp(2));
                row.addView(item,params);
            }
            panel.addView(row);
        }
        panel.setVisibility(View.GONE);
        return panel;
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
        input(Wire.json("kind", "key", "key", code, "down", down, "flags", flags));
    }

    void releaseInput() {
        surface.clearGesture();
        if (rtc != null && channelOpen && controlAllowed) rtc.input(Wire.json("kind", "release"));
    }
    @Override public void connectionChanged(PeerConnection.PeerConnectionState state) {
        if (rtc == null) return;
        switch (state) {
            case CONNECTED -> {
                if (connected) return;
                ui.removeCallbacks(restart);
                mediaDisconnected = false;
                established = connected = true;
                meter = new LinkMeter();
                sample.run();
                session.events.connected(session.id, session);
                arm(20_000, "已连接，但未收到画面或控制通道");
                updateControls();
            }
            case DISCONNECTED -> {
                if (mediaDisconnected) return;
                mediaDisconnected = true;
                meter = null;
                ui.removeCallbacks(sample);
                traffic.setText("");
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
        if (rtc == null) return;
        boolean wasOpen = channelOpen;
        channelOpen = open;
        if (!open && wasOpen && controlAllowed) failed("控制通道已关闭，请重新连接");
        else updateControls();
    }

    @Override public void remoteLockChanged(boolean locked) {
        if (rtc == null) return;
        if (locked) releaseInput();
        remoteLocked = locked;
        updateControls();
    }

    @Override public void failed(String message) {
        if (rtc != null) ui.post(() -> session.finish(message));
    }

    private static int modifierKey(long flag) {
        if (flag == COMMAND) return 55;
        return -1;
    }
    private TextView label(LinearLayout parent, String value, int size, int color, boolean strong) {
        TextView text = new TextView(this);
        text.setText(value);
        text.setTextColor(color);
        text.setTextSize(size);
        if (strong) text.setTypeface(Typeface.DEFAULT, Typeface.BOLD);
        text.setPadding(0, dp(1), 0, dp(1));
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
}
