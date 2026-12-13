import UIKit
import WebRTC

/// 视频线程直接提交给 Metal，只有尺寸变化或首帧通知回主线程。
final class MetalSink: NSObject, RTCVideoRenderer {
    let view = RTCMTLVideoView(frame: .zero)
    var changed: ((CGSize) -> Void)?
    private let lock = NSLock()
    private var size = CGSize.zero
    private var generation = 0

    func awaitFrame() {
        lock.lock()
        size = .zero
        generation += 1
        lock.unlock()
    }
    func setSize(_ size: CGSize) { view.setSize(size) }
    func renderFrame(_ frame: RTCVideoFrame?) {
        guard let frame, frame.width > 0, frame.height > 0 else { return }
        let rotated = frame.rotation == ._90 || frame.rotation == ._270
        let next = CGSize(width: Int(rotated ? frame.height : frame.width),
                          height: Int(rotated ? frame.width : frame.height))
        lock.lock()
        let notify = size != next
        let token = generation
        size = next
        lock.unlock()
        view.renderFrame(frame)
        if notify {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == token else { return }
                self.changed?(next)
            }
        }
    }
}

final class DesktopController: UIViewController {
    let renderer = MetalSink()
    private let call: DesktopSession
    private let status = UILabel()
    let traffic = UILabel()
    private let toolbar = UIStackView()
    private let canvas = UIView()
    private let cursor = UIView()
    private enum Mode: String, CaseIterable { case pad = "触控板", touch = "触屏", view = "仅观看" }
    private var mode = Mode.pad
    private let pad = UIView()
    private let padText = UILabel()
    private let mouse = UIStackView()
    private let keyPanel = UIStackView()
    private let keys: [(String,Int,Bool)] = [
        ("Esc",53,false), ("Tab",48,false), ("退格",51,false), ("回车",36,false),
        ("←",123,false), ("↑",126,false), ("↓",125,false), ("→",124,false),
        ("全选",0,true), ("复制",8,true), ("粘贴",9,true), ("撤销",6,true)
    ]
    private let header = UIStackView()
    private let handle = UIButton(type: .system)
    private var collapsed = false
    private var previousLandscape = false
    private lazy var modeButton = tool(mode.rawValue, "rectangle.split.2x1", #selector(modeChanged))
    private var controls = [UIButton]()
    private var aspect: CGFloat = 16 / 9
    private var zoom: CGFloat = 1
    private var offset = CGPoint.zero
    private var pointer = CGPoint(x: 0.5, y: 0.5)
    private var dragging = false
    private var twoFingerPan = false
    private var linkStatus = "正在建立加密连接…"
    private var lastSize = CGSize.zero
    private var canInput: Bool { call.canControl && mode != .view }
    private var trackpad: Bool { mode == .pad }
    private var oldIdle = false
    private var lastTap: (time: TimeInterval, point: CGPoint)?

    init(session: DesktopSession, name: String) {
        call = session
        super.init(nibName: nil, bundle: nil)
        title = name
        modalPresentationStyle = .fullScreen
        overrideUserInterfaceStyle = .dark
    }
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(red: 0.06, green: 0.1, blue: 0.1, alpha: 1)
        view.tintColor = UIColor(red: 0.4, green: 0.88, blue: 0.76, alpha: 1)
        oldIdle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let name = UILabel()
        name.text = title
        name.font = .boldSystemFont(ofSize: 16)
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabel
        status.text = linkStatus
        traffic.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        traffic.textColor = view.tintColor
        traffic.adjustsFontSizeToFitWidth = true
        let heading = UIStackView(arrangedSubviews: [name, status, traffic])
        heading.axis = .vertical
        heading.spacing = 3
        let end = button("结束", #selector(exitSession))
        end.setContentCompressionResistancePriority(.required, for: .horizontal)
        end.setTitleColor(.systemRed, for: .normal)
        let top = header
        top.addArrangedSubview(heading)
        top.addArrangedSubview(end)
        top.alignment = .center

        canvas.backgroundColor = .black
        canvas.clipsToBounds = true
        canvas.isMultipleTouchEnabled = true
        renderer.view.videoContentMode = .scaleAspectFit
        canvas.addSubview(renderer.view)
        cursor.backgroundColor = view.tintColor
        cursor.layer.borderColor = UIColor.white.cgColor
        cursor.layer.borderWidth = 1.5
        cursor.layer.cornerRadius = 6
        cursor.bounds.size = CGSize(width: 12, height: 12)
        cursor.isHidden = true
        canvas.addSubview(cursor)
        renderer.changed = { [weak self] size in
            guard let self else { return }
            self.aspect = size.width / size.height
            self.fit()
            self.call.firstFrame()
        }

        if !call.control { mode = .view }
        modeButton.isEnabled = call.control
        toolbar.distribution = .fillEqually
        toolbar.addArrangedSubview(modeButton)
        controls = [tool("键盘", "keyboard", #selector(typeText)), tool("快捷键", "command", #selector(shortcuts))]
        for item in controls { item.isEnabled = false; toolbar.addArrangedSubview(item) }
        toolbar.addArrangedSubview(tool("适配", "viewfinder", #selector(fit)))
        toolbar.addArrangedSubview(tool("手势", "questionmark.circle", #selector(help)))
        toolbar.addArrangedSubview(tool("收起", "chevron.down", #selector(toggleTools)))
        top.isLayoutMarginsRelativeArrangement = true
        top.layoutMargins = UIEdgeInsets(top: 0, left: 14, bottom: 0, right: 14)
        let panelColor = UIColor(red: 0.09, green: 0.155, blue: 0.16, alpha: 0.95)
        // iOS 13 上 UIStackView 不绘制背景，面板使用独立底层。
        keyPanel.axis = .vertical
        keyPanel.isHidden = true
        keyPanel.spacing = 4
        keyPanel.isLayoutMarginsRelativeArrangement = true
        keyPanel.layoutMargins = UIEdgeInsets(top: 6, left: 6, bottom: 6, right: 6)
        for group in 0..<3 {
            let row = UIStackView()
            row.distribution = .fillEqually
            row.spacing = 4
            for index in (group * 4)..<(group * 4 + 4) {
                let item = button(keys[index].0, #selector(sendShortcut(_:)))
                item.tag = index
                item.backgroundColor = UIColor.white.withAlphaComponent(0.08)
                item.layer.cornerRadius = 10
                row.addArrangedSubview(item)
            }
            keyPanel.addArrangedSubview(row)
        }
        for panel in [header, toolbar, pad, keyPanel] as [UIView] {
            let background = UIView()
            background.isUserInteractionEnabled = false
            background.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            background.frame = panel.bounds
            background.backgroundColor = panelColor
            background.layer.cornerRadius = 18
            background.layer.borderWidth = 1
            background.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
            panel.insertSubview(background, at: 0)
        }
        padText.text = "单指移动鼠标  ·  双指滚动\n轻点左键  ·  双击按住拖动"
        padText.numberOfLines = 2
        padText.textAlignment = .center
        padText.textColor = .secondaryLabel
        padText.font = .systemFont(ofSize: 14)
        pad.addSubview(padText)
        mouse.distribution = .fillEqually
        mouse.spacing = 8
        for (label, action) in [("左键", #selector(leftButton)), ("右键", #selector(rightButton))] {
            let item = button(label, action)
            item.backgroundColor = UIColor.white.withAlphaComponent(0.07)
            item.layer.cornerRadius = 12
            mouse.addArrangedSubview(item)
        }
        handle.setImage(UIImage(systemName: "rectangle.split.2x1"), for: .normal)
        handle.accessibilityLabel = "展开工具栏，可拖动"
        handle.backgroundColor = panelColor
        handle.layer.cornerRadius = 23
        handle.addTarget(self, action: #selector(toggleTools), for: .touchUpInside)
        handle.addGestureRecognizer(UIPanGestureRecognizer(target: self, action: #selector(dragHandle(_:))))
        for panel in [canvas, pad, mouse, header, keyPanel, toolbar, handle] as [UIView] { view.addSubview(panel) }
        for target in [canvas, pad] {
            let tap = UITapGestureRecognizer(target: self, action: #selector(click(_:)))
            let secondary = UITapGestureRecognizer(target: self, action: #selector(twoTap(_:)))
            secondary.numberOfTouchesRequired = 2
            let hold = UILongPressGestureRecognizer(target: self, action: #selector(rightClick(_:)))
            let pan = UIPanGestureRecognizer(target: self, action: #selector(pan(_:)))
            target.isMultipleTouchEnabled = true
            for gesture in [tap, secondary, hold, pan] as [UIGestureRecognizer] { target.addGestureRecognizer(gesture) }
        }
        canvas.addGestureRecognizer(UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:))))
        NotificationCenter.default.addObserver(self, selector: #selector(background),
            name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(releaseInput),
            name: UIApplication.willResignActiveNotification, object: nil)
    }

    private func button(_ title: String, _ action: Selector) -> UIButton {
        let result = UIButton(type: .system)
        result.setTitle(title, for: .normal)
        result.addTarget(self, action: action, for: .touchUpInside)
        result.heightAnchor.constraint(equalToConstant: 44).isActive = true
        return result
    }

    private func tool(_ title: String, _ symbol: String, _ action: Selector) -> UIButton {
        let item = UIButton(type: .system)
        configure(item, title: title, symbol: symbol)
        item.addTarget(self, action: action, for: .touchUpInside)
        return item
    }

    private func configure(_ item: UIButton, title: String, symbol: String) {
        let icon = NSTextAttachment()
        icon.image = UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18))
        let text = NSMutableAttributedString(attachment: icon)
        text.append(NSAttributedString(string: "\n" + title, attributes: [.font: UIFont.systemFont(ofSize: 11)]))
        item.titleLabel?.numberOfLines = 2
        item.titleLabel?.textAlignment = .center
        item.setAttributedTitle(text, for: .normal)
        item.accessibilityLabel = title
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let safe = view.safeAreaLayoutGuide.layoutFrame
        let landscape = safe.width > safe.height
        if previousLandscape != landscape {
            previousLandscape = landscape
            collapsed = landscape && call.canControl
            handle.frame = .zero
        }
        let w = min(safe.width - 20, 460)
        let split = !collapsed && trackpad && canInput && safe.height > max(500, 1.2 * safe.width)
        let height = min(safe.height - 316, max(safe.height * 0.37, safe.width * 0.57))
        canvas.frame = split ? CGRect(x: safe.minX, y: safe.minY + 88, width: safe.width, height: height) : safe
        header.frame = CGRect(x: safe.midX - w / 2, y: safe.minY + 9, width: w, height: 70)
        toolbar.frame = CGRect(x: safe.midX - w / 2, y: safe.maxY - 74, width: w, height: 64)
        keyPanel.frame = CGRect(x: safe.midX - w / 2, y: toolbar.frame.minY - 162, width: w, height: 152)
        if collapsed { keyPanel.isHidden = true }
        header.isHidden = collapsed
        toolbar.isHidden = collapsed
        handle.isHidden = !collapsed
        if handle.frame.isEmpty { handle.frame = CGRect(x: safe.maxX - 52, y: safe.midY - 23, width: 46, height: 46) }
        clampHandle()
        mouse.isHidden = !split
        pad.isHidden = !split
        if split {
            pad.frame = CGRect(x: safe.minX + 12, y: canvas.frame.maxY + 12, width: safe.width - 24,
                               height: toolbar.frame.minY - canvas.frame.maxY - 24)
            padText.frame = CGRect(x: 0, y: 0, width: pad.bounds.width, height: pad.bounds.height - 54)
            mouse.frame = CGRect(x: pad.frame.minX + 6, y: pad.frame.maxY - 50, width: pad.bounds.width - 12, height: 44)
        }
        if lastSize != canvas.bounds.size {
            lastSize = canvas.bounds.size
            if dragging { call.release() }
            layoutVideo()
        }
    }

    @objc private func toggleTools() {
        call.release()
        collapsed.toggle()
        view.setNeedsLayout()
    }
    private func clampHandle() {
        let box = view.safeAreaLayoutGuide.layoutFrame.insetBy(dx: 23, dy: 23)
        handle.center = CGPoint(x: max(box.minX, min(box.maxX, handle.center.x)),
                                y: max(box.minY, min(box.maxY, handle.center.y)))
    }
    @objc private func dragHandle(_ pan: UIPanGestureRecognizer) {
        let delta = pan.translation(in: view)
        handle.center.x += delta.x
        handle.center.y += delta.y
        pan.setTranslation(.zero, in: view)
        clampHandle()
    }

    @objc private func help() {
        let alert = UIAlertController(title: "操作手势", message: "触控板模式单指移动鼠标，轻点左键，双击按住拖动。触屏模式直接点按或拖动目标。\n\n长按或双指轻点为右键。双指滑动滚动页面，捏合缩放画面，放大后双指平移。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "知道了", style: .default))
        present(alert, animated: true)
    }

    @objc private func background() { call.stop("离开远程桌面，连接已结束") }
    @objc private func releaseInput() { call.release() }
    @objc private func exitSession() {
        let alert = UIAlertController(title: "断开远程连接？", message: title, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "断开", style: .destructive) { [weak self] _ in self?.call.stop("已结束连接") })
        present(alert, animated: true)
    }
    func finish() {
        NotificationCenter.default.removeObserver(self)
        UIApplication.shared.isIdleTimerDisabled = oldIdle
        presentingViewController?.dismiss(animated: false)
    }
    func update(_ text: String) {
        linkStatus = text
        if !call.canControl { collapsed = false }
        updateControls()
    }
    private func updateControls() {
        status.text = call.canControl ? "已连接 · " + mode.rawValue : linkStatus
        view.setNeedsLayout()
        if !canInput { keyPanel.isHidden = true }
        controls.forEach { $0.isEnabled = canInput }
        cursor.isHidden = !trackpad || !canInput
        positionCursor()
    }
    @objc private func modeChanged() {
        call.release()
        keyPanel.isHidden = true
        let options = UIAlertController(title: "操作方式", message: nil, preferredStyle: .alert)
        for option in Mode.allCases {
            options.addAction(UIAlertAction(title: option.rawValue, style: .default) { [weak self] _ in
                guard let self else { return }
                self.mode = option
                self.configure(self.modeButton, title: option.rawValue, symbol: "rectangle.split.2x1")
                self.updateControls()
            })
        }
        options.addAction(UIAlertAction(title: "取消", style: .cancel))
        present(options, animated: true)
    }
    func cancelDrag() { dragging = false; lastTap = nil }

    @objc private func fit() {
        zoom = 1
        offset = .zero
        layoutVideo()
    }
    private func layoutVideo() {
        let box = canvas.bounds
        let width = min(box.width, box.height * aspect) * zoom
        let height = width / aspect
        let dx = max(0, (width - box.width) / 2)
        let dy = max(0, (height - box.height) / 2)
        offset.x = min(dx, max(-dx, offset.x))
        offset.y = min(dy, max(-dy, offset.y))
        renderer.view.frame = CGRect(x: box.midX - width / 2 + offset.x,
                                     y: box.midY - height / 2 + offset.y, width: width, height: height)
        positionCursor()
    }
    private func positionCursor() {
        let frame = renderer.view.frame
        cursor.center = CGPoint(x: frame.minX + pointer.x * frame.width, y: frame.minY + pointer.y * frame.height)
    }
    private func point(_ location: CGPoint) -> CGPoint {
        let frame = renderer.view.frame
        return CGPoint(x: min(1, max(0, (location.x - frame.minX) / max(1, frame.width))),
                       y: min(1, max(0, (location.y - frame.minY) / max(1, frame.height))))
    }
    private func move() {
        positionCursor()
        call.input(["kind": "move", "x": pointer.x, "y": pointer.y])
    }
    private func mouse(_ button: Int, _ down: Bool, _ count: Int = 1) {
        call.input(["kind": "button", "button": button, "down": down, "clicks": count, "x": pointer.x, "y": pointer.y])
    }
    private func target(_ location: CGPoint) -> Bool {
        guard canInput else { return false }
        if !trackpad {
            guard renderer.view.frame.contains(location) else { return false }
            pointer = point(location)
        }
        return true
    }
    private func nearLastTap(_ start: CGPoint) -> Bool {
        guard let lastTap else { return false }
        return ProcessInfo.processInfo.systemUptime - lastTap.time < 0.32 &&
            hypot(start.x - lastTap.point.x, start.y - lastTap.point.y) < 24
    }
    @objc private func click(_ tap: UITapGestureRecognizer) {
        let location = tap.location(in: canvas)
        guard target(location) else { return }
        let twice = nearLastTap(location)
        lastTap = twice ? nil : (ProcessInfo.processInfo.systemUptime, location)
        move()
        mouse(0, true, twice ? 2 : 1)
        mouse(0, false, twice ? 2 : 1)
    }
    @objc private func leftButton() { if canInput { move(); mouse(0, true); mouse(0, false) } }
    @objc private func rightButton() { if canInput { move(); mouse(1, true); mouse(1, false) } }
    @objc private func twoTap(_ tap: UITapGestureRecognizer) {
        if target(tap.location(in: canvas)) { rightButton() }
    }
    @objc private func rightClick(_ hold: UILongPressGestureRecognizer) {
        guard hold.state == .began, target(hold.location(in: canvas)) else { return }
        move()
        mouse(1, true)
        mouse(1, false)
    }
    @objc private func pinch(_ gesture: UIPinchGestureRecognizer) {
        if dragging { call.release() }
        guard gesture.state == .changed else { return }
        let anchor = gesture.location(in: canvas)
        let old = zoom
        zoom = max(1, min(4, zoom * gesture.scale))
        gesture.scale = 1
        let ratio = zoom / old
        offset.x = offset.x * ratio + (anchor.x - canvas.bounds.midX) * (1 - ratio)
        offset.y = offset.y * ratio + (anchor.y - canvas.bounds.midY) * (1 - ratio)
        layoutVideo()
    }
    @objc private func pan(_ gesture: UIPanGestureRecognizer) {
        if gesture.state == .began { twoFingerPan = false }
        if gesture.state == .ended {
            if dragging {
                dragging = false
                mouse(0, false)
            }
            return
        }
        if gesture.state == .cancelled || gesture.state == .failed {
            if dragging { call.release() }
            return
        }
        let delta = gesture.translation(in: canvas)
        gesture.setTranslation(.zero, in: canvas)
        if gesture.numberOfTouches >= 2 {
            twoFingerPan = true
            lastTap = nil
            if dragging { call.release() }
            if zoom > 1 && gesture.view === canvas {
                offset.x += delta.x
                offset.y += delta.y
                layoutVideo()
            } else if canInput {
                call.input(["kind": "scroll", "dx": Int(min(1000,max(-1000,delta.x * 2))),
                            "dy": Int(min(1000,max(-1000,delta.y * 2)))])
            }
            return
        }
        guard canInput, !twoFingerPan else { return }
        let location = gesture.location(in: canvas)
        if gesture.state == .began {
            let start = CGPoint(x: location.x - delta.x, y: location.y - delta.y)
            guard target(start) else { return }
            if !trackpad || nearLastTap(start) {
                move()
                mouse(0, true)
                dragging = true
            }
            lastTap = nil
        }
        if trackpad {
            let gain = min(2.5, 0.7 + hypot(delta.x, delta.y) / 9)
            let frame = renderer.view.frame
            pointer.x = min(1,max(0,pointer.x + gain * delta.x / max(1,frame.width)))
            pointer.y = min(1,max(0,pointer.y + gain * delta.y / max(1,frame.height)))
            if zoom > 1 {
                let x = frame.minX + pointer.x * frame.width
                let y = frame.minY + pointer.y * frame.height
                offset.x += max(24, min(canvas.bounds.width - 24, x)) - x
                offset.y += max(24, min(canvas.bounds.height - 24, y)) - y
                layoutVideo()
            }
        } else if dragging { pointer = point(location) }
        else { return }
        move()
    }

    @objc private func typeText() {
        guard canInput else { return }
        keyPanel.isHidden = true
        let alert = UIAlertController(title: "向电脑输入文字", message: nil, preferredStyle: .alert)
        alert.addTextField { $0.placeholder = "输入或粘贴文字" }
        alert.addAction(UIAlertAction(title: "取消", style: .cancel))
        alert.addAction(UIAlertAction(title: "发送", style: .default) { [weak self, weak alert] _ in
            guard let self, self.canInput, let text = alert?.textFields?.first?.text, !text.isEmpty else { return }
            let packet: [String: Any] = ["kind": "clipboard", "transient": true, "text": text]
            guard text.utf8.count <= 16384, let data = try? JSONSerialization.data(withJSONObject: packet),
                  data.count <= 32768 else { self.status.text = "文字过长，请分段发送"; return }
            self.call.release()
            self.call.input(packet)
            self.key(9, command: true)
        })
        present(alert, animated: true)
    }
    @objc private func shortcuts() {
        guard canInput else { return }
        call.release()
        keyPanel.isHidden.toggle()
    }
    @objc private func sendShortcut(_ sender: UIButton) {
        let (_, code, modifier) = keys[sender.tag]
        key(code, command: modifier)
    }
    private func key(_ code: Int, command: Bool) {
        guard canInput else { return }
        func send(_ value: Int, _ down: Bool, _ flags: Int) {
            call.input(["kind": "key", "key": value, "down": down, "flags": flags])
        }
        let flags = command ? 1 << 20 : 0
        if command { send(55,true,flags) }
        send(code,true,flags)
        send(code,false,flags)
        if command { send(55,false,0) }
    }
}
