package com.taoscreen.remote;

import android.annotation.SuppressLint;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.SurfaceTexture;
import android.view.MotionEvent;
import android.view.TextureView;
import android.view.ViewConfiguration;
import android.widget.FrameLayout;

import org.json.JSONObject;
import org.webrtc.EglBase;
import org.webrtc.EglRenderer;
import org.webrtc.GlRectDrawer;
import org.webrtc.ThreadUtils;
import org.webrtc.VideoFrame;
import org.webrtc.VideoSink;

import java.util.concurrent.CountDownLatch;
import java.util.function.Consumer;

@SuppressLint("ViewConstructor") // 视频渲染器需要当前会话的 EGL 上下文。
final class DesktopCanvas extends FrameLayout implements VideoSink, TextureView.SurfaceTextureListener {
    enum Mode { TOUCH, TRACKPAD, VIEW }
    private enum Gesture { IDLE, TAP, DRAG, POINTER, LONG_PRESS, TWO_PENDING, SCROLL, PAN, PINCH, CONSUMED }

    private final TextureView texture;
    private final EglRenderer renderer = new EglRenderer("TaoScreen");
    private final RectF picture = new RectF();
    private final Paint cursor = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Consumer<JSONObject> input;
    private final Runnable firstFrame;
    private final int slop;
    private final int doubleTapSlop;
    private final float density;
    private final Runnable longPress = this::rightClick;
    private boolean rendering;
    private boolean canControl;
    private boolean shown;
    private Mode mode = Mode.TOUCH;
    private Gesture gesture = Gesture.IDLE;
    private float aspect = 16f / 9f;
    private int decodedWidth, decodedHeight;
    private float zoom = 1, offsetX, offsetY;
    private float startX, startY, previousX, previousY, startSpan, previousSpan;
    private float pointerX = .5f, pointerY = .5f;
    private float lastTapX, lastTapY;
    private long lastTap;
    private boolean doubleTap, onPad;
    private final Path arrow = new Path();

    DesktopCanvas(Context context, EglBase.Context egl, Consumer<JSONObject> input, Runnable firstFrame) {
        super(context);
        this.input = input;
        this.firstFrame = firstFrame;
        density = getResources().getDisplayMetrics().density;
        arrow.moveTo(0, 0);
        arrow.lineTo(0, 18 * density);
        arrow.lineTo(5 * density, 14 * density);
        arrow.lineTo(9 * density, 22 * density);
        arrow.lineTo(13 * density, 20 * density);
        arrow.lineTo(9 * density, 12 * density);
        arrow.lineTo(16 * density, 12 * density);
        arrow.close();
        ViewConfiguration config = ViewConfiguration.get(context);
        slop = config.getScaledTouchSlop();
        doubleTapSlop = config.getScaledDoubleTapSlop();
        setBackgroundColor(Color.rgb(7, 13, 11));
        setContentDescription("远程桌面画面");
        renderer.init(egl, EglBase.CONFIG_PLAIN, new GlRectDrawer());
        rendering = true;
        texture = new TextureView(context);
        texture.setSurfaceTextureListener(this);
        texture.setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        addView(texture);
    }

    @Override public void onFrame(VideoFrame frame) {
        int width = frame.getRotatedWidth(), height = frame.getRotatedHeight();
        if (width > 0 && height > 0 && (width != decodedWidth || height != decodedHeight)) {
            decodedWidth = width;
            decodedHeight = height;
            post(() -> {
                if (!rendering) return;
                float newAspect = width / (float) height;
                if (newAspect != aspect) {
                    aspect = newAspect;
                    resetZoom();
                }
                renderer.setLayoutAspectRatio(newAspect);
            });
        }
        renderer.onFrame(frame);
    }

    @Override public void onSurfaceTextureAvailable(SurfaceTexture surface, int width, int height) {
        if (rendering) renderer.createEglSurface(surface);
    }
    @Override public void onSurfaceTextureSizeChanged(SurfaceTexture surface, int width, int height) {}
    @Override public boolean onSurfaceTextureDestroyed(SurfaceTexture surface) {
        if (rendering) {
            CountDownLatch released = new CountDownLatch(1);
            renderer.releaseEglSurface(released::countDown);
            ThreadUtils.awaitUninterruptibly(released);
        }
        return true;
    }
    @Override public void onSurfaceTextureUpdated(SurfaceTexture surface) {
        if (!shown && rendering) {
            shown = true;
            firstFrame.run();
        }
    }

    void awaitNextFrame() { shown = false; }

    void release() {
        clearGesture();
        if (rendering) {
            rendering = false;
            renderer.release();
        }
    }

    void setInputMode(Mode value, boolean allowed) {
        if (value != mode || allowed != canControl) clearGesture();
        mode = value;
        canControl = allowed;
        invalidate();
    }

    void clearGesture() {
        removeCallbacks(longPress);
        if (gesture == Gesture.DRAG) input.accept(Wire.json("kind", "release"));
        gesture = Gesture.IDLE;
        lastTap = 0;
    }

    void resetZoom() {
        zoom = 1;
        offsetX = offsetY = 0;
        updatePicture();
    }

    @Override protected void onSizeChanged(int width, int height, int oldWidth, int oldHeight) {
        super.onSizeChanged(width, height, oldWidth, oldHeight);
        clearGesture();
        updatePicture();
    }

    private void updatePicture() {
        float width = Math.min(getWidth(), getHeight() * aspect) * zoom;
        float height = width / aspect;
        float limitX = Math.max(0, (width - getWidth()) / 2);
        float limitY = Math.max(0, (height - getHeight()) / 2);
        offsetX = Math.max(-limitX, Math.min(limitX, offsetX));
        offsetY = Math.max(-limitY, Math.min(limitY, offsetY));
        float left = (getWidth() - width) / 2 + offsetX;
        float top = (getHeight() - height) / 2 + offsetY;
        picture.set(left, top, left + width, top + height);
        // 缩放时保持解码 Surface 的像素尺寸稳定，仅更新合成矩阵。
        texture.setPivotX(0);
        texture.setPivotY(0);
        texture.setScaleX(zoom);
        texture.setScaleY(zoom);
        texture.setTranslationX(left);
        texture.setTranslationY(top);
        int w = Math.max(1, Math.round(width / zoom)), h = Math.max(1, Math.round(height / zoom));
        if (texture.getWidth() != w || texture.getHeight() != h) requestLayout();
        invalidate();
    }

    @Override protected void onMeasure(int widthSpec, int heightSpec) {
        super.onMeasure(widthSpec, heightSpec);
        texture.measure(MeasureSpec.makeMeasureSpec(Math.max(1, Math.round(picture.width() / zoom)), MeasureSpec.EXACTLY),
                MeasureSpec.makeMeasureSpec(Math.max(1, Math.round(picture.height() / zoom)), MeasureSpec.EXACTLY));
    }

    @Override protected void onLayout(boolean changed, int l, int t, int r, int b) {
        texture.layout(0, 0, texture.getMeasuredWidth(), texture.getMeasuredHeight());
    }

    @Override protected void dispatchDraw(Canvas canvas) {
        super.dispatchDraw(canvas);
        if (shown && canControl && mode == Mode.TRACKPAD) {
            float x = picture.left + pointerX * picture.width();
            float y = picture.top + pointerY * picture.height();
            canvas.save();
            canvas.translate(x, y);
            canvas.scale(x > getWidth() - 18 * density ? -1 : 1, y > getHeight() - 24 * density ? -1 : 1);
            cursor.setColor(Color.BLACK);
            cursor.setStyle(Paint.Style.STROKE);
            cursor.setStrokeJoin(Paint.Join.ROUND);
            cursor.setStrokeWidth(3 * density);
            canvas.drawPath(arrow, cursor);
            cursor.setColor(Color.rgb(99, 230, 190));
            cursor.setStyle(Paint.Style.FILL);
            canvas.drawPath(arrow, cursor);
            canvas.restore();
        }
    }

    @Override public boolean onInterceptTouchEvent(MotionEvent event) { return true; }

    void mouseClick(int button) {
        if (!canControl || !shown) return;
        clearGesture();
        click(button, 1);
    }

    @SuppressLint("ClickableViewAccessibility") // handle 在识别为轻点时调用 performClick。
    @Override public boolean onTouchEvent(MotionEvent event) { return handle(event, false); }
    boolean handle(MotionEvent event, boolean pad) {
        if (event.getActionMasked() == MotionEvent.ACTION_DOWN) onPad = pad;
        if (onPad != pad) return true;
        if (!shown || picture.isEmpty()) return true;
        float x = event.getX(), y = event.getY();
        switch (event.getActionMasked()) {
            case MotionEvent.ACTION_DOWN -> {
                startX = previousX = x;
                startY = previousY = y;
                doubleTap = lastTap != 0 && event.getEventTime() - lastTap <= ViewConfiguration.getDoubleTapTimeout()
                        && distance(x - lastTapX, y - lastTapY) < doubleTapSlop;
                gesture = canControl && (mode == Mode.TRACKPAD || picture.contains(x, y)) ? Gesture.TAP : Gesture.CONSUMED;
                if (gesture == Gesture.TAP && !doubleTap) postDelayed(longPress, ViewConfiguration.getLongPressTimeout());
            }
            case MotionEvent.ACTION_POINTER_DOWN -> {
                removeCallbacks(longPress);
                if (gesture == Gesture.DRAG) input.accept(Wire.json("kind", "release"));
                lastTap = 0;
                gesture = event.getPointerCount() == 2 ? Gesture.TWO_PENDING : Gesture.CONSUMED;
                if (event.getPointerCount() == 2) {
                    previousX = startX = (x + event.getX(1)) / 2;
                    previousY = startY = (y + event.getY(1)) / 2;
                    previousSpan = startSpan = distance(x - event.getX(1), y - event.getY(1));
                }
            }
            case MotionEvent.ACTION_MOVE -> {
                if (event.getPointerCount() == 2) moveTwo(event);
                else if (event.getPointerCount() == 1 && canControl) moveOne(x, y);
            }
            case MotionEvent.ACTION_POINTER_UP -> {
                if (canControl && gesture == Gesture.TWO_PENDING && event.getEventTime() - event.getDownTime() < 350) {
                    if (mode == Mode.TOUCH && picture.contains(startX, startY)) {
                        setTouchTarget(startX, startY);
                        click(1, 1);
                    } else if (mode == Mode.TRACKPAD) click(1, 1);
                }
                gesture = Gesture.CONSUMED;
            }
            case MotionEvent.ACTION_UP -> {
                removeCallbacks(longPress);
                if (canControl && gesture == Gesture.TAP) {
                    setTouchTarget(x, y);
                    click(0, doubleTap ? 2 : 1);
                    lastTap = doubleTap ? 0 : event.getEventTime();
                    lastTapX = x;
                    lastTapY = y;
                    performClick();
                } else if (canControl && gesture == Gesture.DRAG) {
                    setTouchTarget(x, y);
                    button(0, false, doubleTap ? 2 : 1);
                    lastTap = 0;
                } else lastTap = 0;
                gesture = Gesture.IDLE;
            }
            case MotionEvent.ACTION_CANCEL -> clearGesture();
            default -> { }
        }
        return true;
    }

    @Override public boolean performClick() { super.performClick(); return true; }

    private void moveOne(float x, float y) {
        if (gesture == Gesture.TAP && distance(x - startX, y - startY) > slop) {
            removeCallbacks(longPress);
            if (mode == Mode.TOUCH || doubleTap) {
                setTouchTarget(startX, startY);
                button(0, true, doubleTap ? 2 : 1);
                gesture = Gesture.DRAG;
            } else gesture = Gesture.POINTER;
        }
        if (gesture == Gesture.DRAG || gesture == Gesture.POINTER) {
            if (mode == Mode.TOUCH) setTouchTarget(x, y);
            else {
                // 慢移便于选中文字，快速划动可越过整个桌面。
                float dx = x - previousX, dy = y - previousY;
                float gain = Math.min(2.5f, .7f + distance(dx, dy) / (9 * density));
                pointerX = unit(pointerX + gain * dx / Math.max(1, picture.width()));
                pointerY = unit(pointerY + gain * dy / Math.max(1, picture.height()));
                float px = picture.left + pointerX * picture.width();
                float py = picture.top + pointerY * picture.height();
                float margin = 24 * density;
                offsetX += Math.max(margin, Math.min(getWidth() - margin, px)) - px;
                offsetY += Math.max(margin, Math.min(getHeight() - margin, py)) - py;
                updatePicture();
            }
            input.accept(Wire.json("kind", "move", "x", pointerX, "y", pointerY));
        }
        if (gesture != Gesture.TAP) {
            previousX = x;
            previousY = y;
        }
    }

    private void moveTwo(MotionEvent event) {
        float x = (event.getX() + event.getX(1)) / 2;
        float y = (event.getY() + event.getY(1)) / 2;
        float span = distance(event.getX() - event.getX(1), event.getY() - event.getY(1));
        if (gesture == Gesture.TWO_PENDING) {
            if (!onPad && Math.abs(span - startSpan) > slop * 1.5f) gesture = Gesture.PINCH;
            else if (distance(x - startX, y - startY) > slop * 1.5f) {
                gesture = zoom > 1 && !onPad ? Gesture.PAN : canControl ? Gesture.SCROLL : Gesture.CONSUMED;
                if (gesture == Gesture.SCROLL && mode == Mode.TOUCH && picture.contains(startX, startY)) {
                    setTouchTarget(startX, startY);
                    input.accept(Wire.json("kind", "move", "x", pointerX, "y", pointerY));
                }
            } else return;
        }
        if (gesture == Gesture.PINCH || gesture == Gesture.PAN) {
            float targetX = unit((previousX - picture.left) / picture.width());
            float targetY = unit((previousY - picture.top) / picture.height());
            if (gesture == Gesture.PINCH && previousSpan > 0) zoom = Math.max(1, Math.min(4, zoom * span / previousSpan));
            float width = Math.min(getWidth(), getHeight() * aspect) * zoom;
            float height = width / aspect;
            offsetX = x - targetX * width - (getWidth() - width) / 2;
            offsetY = y - targetY * height - (getHeight() - height) / 2;
            updatePicture();
        } else if (gesture == Gesture.SCROLL) {
            int dx = Math.round((x - previousX) / density * 2);
            int dy = Math.round((y - previousY) / density * 2);
            if (dx != 0 || dy != 0) input.accept(Wire.json("kind", "scroll",
                    "dx", Math.max(-1000, Math.min(1000, dx)), "dy", Math.max(-1000, Math.min(1000, dy))));
        }
        previousSpan = span;
        previousX = x;
        previousY = y;
    }

    private void rightClick() {
        if (!canControl || gesture != Gesture.TAP) return;
        setTouchTarget(startX, startY);
        click(1, 1);
        gesture = Gesture.LONG_PRESS;
    }

    private void setTouchTarget(float x, float y) {
        if (mode != Mode.TOUCH) return;
        pointerX = unit((x - picture.left) / picture.width());
        pointerY = unit((y - picture.top) / picture.height());
    }

    private void click(int number, int clicks) {
        input.accept(Wire.json("kind", "move", "x", pointerX, "y", pointerY));
        button(number, true, clicks);
        button(number, false, clicks);
    }

    private void button(int number, boolean down, int clicks) {
        input.accept(Wire.json("kind", "button", "button", number, "down", down,
                "clicks", clicks, "x", pointerX, "y", pointerY));
    }

    private static float unit(float value) { return Math.max(0, Math.min(1, value)); }
    private static float distance(float x, float y) { return (float) Math.hypot(x, y); }
}
