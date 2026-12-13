import Network
import ServiceManagement
import SwiftUI

struct DesktopDirectView: View {
    @ObservedObject var service: DesktopDirectService

    var body: some View {
        DesktopDirectContent(service: service, center: service.center)
            .onAppear {
                service.center.permissions.refresh()
                service.startBrowsing()
                service.ensureReceivingIfPreferred()
            }
            .onDisappear(perform: service.stopBrowsing)
    }
}

struct DesktopDirectContent: View {
    @ObservedObject var service: DesktopDirectService
    @ObservedObject var center: DesktopCenter
    @State private var nearbyRequest: DesktopNearbyDevice?
    @State private var showPermissions = false
    @State private var showTrustedDevices = false
    @State private var showUnattendedPassword = false
    @State private var pendingShare: DesktopSharedConnection?
    @State private var manual = false
    @State private var initializedForm = false
    @State private var shareAddress: String?
    @State private var targetAddress = ""
    @State private var credential = ""
    @State private var showCredential = false
    @State private var copiedBadge: String?
    @FocusState private var focusedField: ConnectField?

    private enum ConnectField { case address, credential }

    private var parsedCredential: DesktopDirectCredential {
        DesktopDirectCredential.parse(credential)
    }

    private var canSubmitQuickConnect: Bool {
        guard !service.busy else { return false }
        switch parsedCredential {
        case .directURI:
            return true
        case .legacyCode, .temporaryPassword, .fixedPassword:
            return DesktopDirectEndpoint.parse(targetAddress) != nil
        case .invalid:
            return false
        }
    }

    private var connectableTrustedDevices: [DesktopTrustedDevice] {
        service.trustedDevices.filter { trusted in
            trusted.canConnect && (trusted.address == nil || !service.recentPeers.contains { $0.publicKey == trusted.publicKey })
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            DesktopProactivePermissionBanner(permissions: center.permissions, showPermissions: $showPermissions)

            if let viewer = center.selectedViewer {
                HStack(spacing: 12) {
                    Label(viewer.peer?.name ?? L10n.text("远程 Mac"), systemImage: "display").font(.headline)
                    Spacer()
                    Button(L10n.text("打开远程窗口")) { center.showDesktopWindow() }.buttonStyle(.borderedProminent)
                    Button(L10n.text("断开连接"), role: .destructive) { viewer.disconnect() }
                }
                .padding(12)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
            } else if service.busy && center.invitation == nil && !center.isHost {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(L10n.text("正在验证连接并建立会话…"))
                    Spacer()
                    Button(L10n.text("取消"), action: service.cancelConnection)
                }
                .padding(10)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
            }

            if let message = service.message ?? center.message {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    Text(message).font(.callout).textSelection(.enabled)
                    Spacer()
                    Button(L10n.text("关闭")) {
                        service.message = nil
                        center.message = nil
                    }.controlSize(.small)
                }
                .padding(10)
                .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack(alignment: .top, spacing: 18) {
                hostColumn.frame(minWidth: 330, idealWidth: 350, maxWidth: 390, maxHeight: .infinity)
                connectColumn.frame(minWidth: 350, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .onAppear {
            guard !initializedForm else { return }
            initializedForm = true
            manual = service.recentPeers.isEmpty && connectableTrustedDevices.isEmpty
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .alert(L10n.text("请确认目标地址"), isPresented: Binding(
            get: { pendingShare != nil }, set: { if !$0 { pendingShare = nil } }
        ), presenting: pendingShare) { info in
            Button(L10n.text("使用粘贴的地址")) { applyShare(info) }
            Button(L10n.text("取消"), role: .cancel) {}
        } message: { info in
            Text(L10n.text("当前地址：\(targetAddress)\n粘贴地址：\(info.address)"))
        }
        .sheet(isPresented: $showPermissions) { DesktopPermissionSettingsView(center: center) }
        .sheet(isPresented: $showTrustedDevices) { DesktopTrustedDevicesView(service: service) }
        .sheet(isPresented: $showUnattendedPassword) { DesktopUnattendedPasswordSheet(service: service) }
        .sheet(item: $nearbyRequest) { device in
            DesktopDirectConnectSheet(device: device, connect: service.connect(endpoint:credential:))
        }
    }

    private var hostColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    columnHeading(L10n.text("此电脑"), symbol: "desktopcomputer")
                    Spacer()
                    DesktopPermissionButton(permissions: center.permissions) { showPermissions = true }
                        .controlSize(.small)
                }

                addressCard
                temporaryPasswordCard
                DisclosureGroup(L10n.text("无人值守")) { unattendedPasswordCard }
                    .font(.headline)
            }
            .padding(.trailing, 4)
        }
    }

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.text("本机连接地址"), systemImage: "network").font(.subheadline.weight(.semibold))
                Spacer()
                if let copiedBadge {
                    Text(copiedBadge).font(.caption).foregroundStyle(.green)
                }
                Button { service.refreshNetworkInfo() } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help(L10n.text("刷新本机网络与 Tailscale 节点"))
            }

            if let selected = selectedAddress {
                Picker(L10n.text("分享地址"), selection: Binding(get: { selected }, set: { shareAddress = $0 })) {
                    ForEach(addresses, id: \.self) { address in
                        Text(address == service.networkInfo.tailscaleIP ? "Tailscale · \(address)" :
                             address == service.networkInfo.tailscaleDNSName ? "MagicDNS · \(address)" :
                             "\(L10n.text("局域网 IP")) · \(address)").tag(address)
                    }
                }
                Button(L10n.text("复制地址")) { copyPlain(selected, badge: L10n.text("已复制地址")) }
                    .controlSize(.small)
            }
            if service.networkInfo.tailscaleIP == nil && service.networkInfo.tailscaleDNSName == nil && service.networkInfo.lanAddresses.isEmpty {
                Text(L10n.text("暂未检测到 Tailscale 或局域网地址，请确认网络或 Tailscale 已连接。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .desktopWorkspacePanel()
    }

    private var addresses: [String] {
        let info = service.networkInfo
        return [info.tailscaleDNSName, info.tailscaleIP].compactMap { $0 } + info.lanAddresses
    }

    private var selectedAddress: String? {
        if let shareAddress, addresses.contains(shareAddress) { return shareAddress }
        return addresses.first
    }

    private var temporaryPasswordCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.text("临时连接密码"), systemImage: "key.fill").font(.subheadline.weight(.semibold))
                Spacer()
                Toggle(L10n.text("允许临时连接"), isOn: Binding(
                    get: { service.receiving },
                    set: { service.setAutoReceive($0) }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(service.busy)
            }

            if service.receiving {
                if let temp = service.formattedTemporaryPassword, let raw = service.temporaryPassword {
                    HStack(alignment: .center, spacing: 12) {
                        Text(temp)
                            .font(.system(size: 26, weight: .bold, design: .monospaced))
                            .textSelection(.enabled)
                        Spacer()
                        Button(L10n.text("复制密码")) { copyConcealed(raw, badge: L10n.text("已复制临时密码")) }
                        Button(L10n.text("刷新")) { service.refreshTemporaryPassword() }
                    }
                    HStack(spacing: 8) {
                        if let summary = shareSummaryText {
                            Button(L10n.text("复制地址与密码")) { copyConcealed(summary, badge: L10n.text("已复制连接信息")) }
                        }
                        if service.code != nil || service.directShareURI != nil {
                            Menu(L10n.text("兼容连接码")) {
                                if let address = selectedAddress, let uri = service.shareLink(for: address) {
                                    Button(L10n.text("复制连接链接")) { copyConcealed(uri, badge: L10n.text("已复制连接链接")) }
                                }
                                if let code = service.code {
                                    Button(L10n.text("复制完整连接码 (TS1-)")) { copyConcealed(code, badge: L10n.text("已复制完整连接码")) }
                                }
                            }
                        }
                        Spacer()
                    }.controlSize(.small)
                    Text(L10n.text("对方连接后仍需在此 Mac 确认共享；端口 \(service.listeningPort ?? DesktopDirectEndpoint.port.rawValue)。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text(L10n.text("正在开启临时连接接收…")).font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(L10n.text("开启后自动生成 6 位临时密码并允许附近局域网发现。"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if !center.permissions.snapshot.screenRecording {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(L10n.text("未授予屏幕录制权限，暂时无法共享屏幕")).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.text("去授权")) { showPermissions = true }.controlSize(.mini)
                }
            }
        }
        .desktopWorkspacePanel()
    }

    private var unattendedPasswordCard: some View {
        let missing = center.permissions.snapshot.missing(control: service.unattendedPasswordSettings.grant.control)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label(L10n.text("Tailscale 无人值守"), systemImage: "lock.shield").font(.subheadline.weight(.semibold))
                Spacer()
                Toggle(L10n.text("固定密码免确认"), isOn: Binding(
                    get: { service.unattendedPasswordSettings.enabled },
                    set: { enabled in
                        if enabled && !service.hasUnattendedPassword {
                            showUnattendedPassword = true
                        } else {
                            service.setUnattendedPasswordEnabled(enabled)
                        }
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                Circle()
                    .fill(service.unattendedPasswordListeningPort != nil ? .green : (service.unattendedPasswordSettings.enabled ? .orange : .secondary))
                    .frame(width: 7, height: 7)
                Text(service.unattendedPasswordStatus)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if service.hasUnattendedPassword {
                let grant = service.unattendedPasswordSettings.grant
                let displayTitle = grant.shareDisplay.virtualPreset?.title ?? L10n.text("主屏幕")
                Text(L10n.text("默认权限：\(displayTitle) · \(grant.control ? L10n.text("允许控制键鼠") : L10n.text("仅观看")) · \(grant.audio ? L10n.text("共享系统声音") : L10n.text("不共享声音"))"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.text("仅限 Tailscale 内网：设置固定密码后无需人工点确认，支持锁屏下直连远程 Mac。"))
                    .font(.caption).foregroundStyle(.secondary)
            }

            if service.unattendedPasswordSettings.enabled && !missing.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(L10n.text("缺少\(missing.map { $0 == .screenRecording ? L10n.text("录屏") : L10n.text("辅助功能") }.joined(separator: "、"))权限，连接将被拒绝"))
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button(L10n.text("立即授权")) { showPermissions = true }.controlSize(.mini)
                }
            }

            HStack(spacing: 8) {
                Button(service.hasUnattendedPassword ? L10n.text("管理固定密码与权限…") : L10n.text("设置固定密码…")) {
                    showUnattendedPassword = true
                }
                Button(L10n.text("可信设备 (\(service.trustedDevices.count))…")) {
                    showTrustedDevices = true
                }
            }.controlSize(.small)

            if service.unattendedEnabled {
                Text(L10n.text("已配对可信设备：\(service.unattendedStatus)"))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .desktopWorkspacePanel()
    }

    private var connectColumn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    columnHeading(L10n.text("连接远程电脑"), symbol: "arrow.up.right.square")
                    Spacer()
                    Button(L10n.text("粘贴连接信息"), action: pasteShare).disabled(service.busy)
                }
                DisclosureGroup(isExpanded: $manual) {
                    quickConnectCard.padding(.top, 8)
                } label: {
                    Label(L10n.text("手动连接"), systemImage: "bolt.fill")
                        .font(.subheadline.weight(.semibold))
                }
                recentPeersSection
                trustedDevicesSection
                tailscalePeersSection
                if !service.nearby.isEmpty || service.browseMessage != nil || service.networkInfo.tailscalePeers.isEmpty {
                    nearbyDevicesSection
                }
            }
            .padding(.trailing, 4)
        }
    }

    private var quickConnectCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            TextField(L10n.text("目标地址：Tailscale IP、MagicDNS 或局域网 IP"), text: $targetAddress)
                .focused($focusedField, equals: .address)
                .onSubmit { focusedField = .credential }

            HStack(spacing: 6) {
                Group {
                    if showCredential {
                        TextField(L10n.text("6 位临时密码、固定密码或连接码"), text: $credential)
                    } else {
                        SecureField(L10n.text("6 位临时密码、固定密码或连接码"), text: $credential)
                    }
                }
                .focused($focusedField, equals: .credential)
                .onSubmit(submitQuickConnect)

                Button { showCredential.toggle() } label: {
                    Image(systemName: showCredential ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help(showCredential ? L10n.text("隐藏密码") : L10n.text("显示密码"))
            }

            HStack {
                Text(L10n.text("临时密码需要对方确认，固定密码仅用于 Tailscale。"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button(action: submitQuickConnect) { Label(L10n.text("连接"), systemImage: "arrow.right") }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canSubmitQuickConnect)
            }
        }
        .textFieldStyle(.roundedBorder)
        .controlSize(.large)
        .desktopWorkspacePanel(emphasized: true)
    }

    private func columnHeading(_ title: String, symbol: String) -> some View {
        Label {
            Text(title).font(.title3.weight(.semibold))
        } icon: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(DesktopWorkspaceStyle.accent)
                .frame(width: 32, height: 32)
                .background(DesktopWorkspaceStyle.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    @ViewBuilder
    private var tailscalePeersSection: some View {
        if !service.networkInfo.tailscalePeers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("Tailscale 在线 Mac")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(service.networkInfo.tailscalePeers) { peer in
                    HStack(spacing: 10) {
                        Image(systemName: "desktopcomputer").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(peer.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(peer.preferredAddress).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button(L10n.text("输入密码")) {
                            manual = true
                            credential = ""
                            targetAddress = peer.preferredAddress
                            focusedField = .credential
                        }
                    }
                    .controlSize(.small)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    @ViewBuilder
    private var trustedDevicesSection: some View {
        if !connectableTrustedDevices.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("已配对可信设备")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(connectableTrustedDevices) { device in
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.shield").foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(device.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(device.address ?? L10n.text("尚未记录 Tailscale 地址"))
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if let address = device.address,
                           DesktopDirectEndpoint.parse(address, defaultPort: DesktopTailscaleAddress.port) != nil {
                            Button(L10n.text("一键免密")) {
                                service.connectTrusted(device.publicKey, address: address)
                            }.disabled(service.busy)
                        } else {
                            Button(L10n.text("填写地址…")) { showTrustedDevices = true }
                        }
                    }
                    .controlSize(.small)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var nearbyDevicesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.text("局域网附近设备")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
            if let browseMessage = service.browseMessage {
                Text(browseMessage).font(.caption).foregroundStyle(.secondary)
            }
            if service.nearby.isEmpty {
                if service.networkInfo.tailscalePeers.isEmpty && connectableTrustedDevices.isEmpty && service.recentPeers.isEmpty {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "network").foregroundStyle(DesktopWorkspaceStyle.accent)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(L10n.text("暂无自动发现的设备")).font(.callout.weight(.medium))
                            Text(L10n.text("通过 Tailscale 跨网连接时，可在上方输入对方的地址和连接密码。"))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .desktopWorkspacePanel(padding: 12)
                } else {
                    Text(L10n.text("同一局域网下打开接收的 Mac 会自动出现在这里。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                ForEach(service.nearby) { device in
                    HStack(spacing: 10) {
                        Label(device.name, systemImage: "desktopcomputer").lineLimit(1)
                        Spacer()
                        Button(L10n.text("连接…")) { nearbyRequest = device }.disabled(service.busy)
                    }
                    .controlSize(.small)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    @ViewBuilder
    private var recentPeersSection: some View {
        if !service.recentPeers.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("最近连接")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(service.recentPeers) { peer in
                    let trusted = service.trustedDevices.first { $0.publicKey == peer.publicKey && $0.canConnect }
                    HStack(spacing: 10) {
                        Image(systemName: "clock").foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(trusted?.name ?? peer.name).font(.callout.weight(.medium)).lineLimit(1)
                            Text(trusted?.address ?? peer.address).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            Text(peer.lastConnectedAt.formatted(date: .abbreviated, time: .shortened)).font(.caption2).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let trusted, let address = trusted.address, DesktopDirectEndpoint.parse(address) != nil {
                            Button(L10n.text("一键免密")) { service.connectTrusted(trusted.publicKey, address: address) }
                                .buttonStyle(.borderedProminent).disabled(service.busy)
                        } else {
                            Button(L10n.text("输入密码")) {
                                manual = true
                                credential = ""
                                targetAddress = trusted?.address ?? peer.address
                                focusedField = .credential
                            }
                        }
                        Button {
                            service.removeRecentPeer(address: peer.address)
                        } label: {
                            Image(systemName: "xmark")
                        }.buttonStyle(.borderless).help(L10n.text("移除记录"))
                    }
                    .controlSize(.small)
                    .padding(10)
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }

    private var shareSummaryText: String? {
        guard let temp = service.formattedTemporaryPassword else { return nil }
        guard let address = selectedAddress else { return nil }
        return L10n.text("地址：\(address)\n临时密码：\(temp)")
    }

    private func pasteShare() {
        guard let value = NSPasteboard.general.string(forType: .string),
              let info = DesktopSharedConnection(value) else {
            service.message = L10n.text("请复制完整的地址与临时密码，或连接链接。")
            return
        }
        if info.conflicts(with: targetAddress) { pendingShare = info }
        else { applyShare(info) }
    }

    private func applyShare(_ info: DesktopSharedConnection) {
        service.message = nil
        showCredential = false
        manual = true
        targetAddress = info.address
        credential = info.credential
        focusedField = .credential
    }

    private func submitQuickConnect() {
        guard canSubmitQuickConnect else { return }
        if let info = DesktopSharedConnection(credential), info.conflicts(with: targetAddress) {
            pendingShare = info
            return
        }
        let value = credential
        credential = ""
        service.connect(address: targetAddress, credential: value)
    }

    private func copyPlain(_ value: String, badge: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        showCopiedBadge(badge)
    }

    private func copyConcealed(_ value: String, badge: String) {
        let item = NSPasteboardItem()
        item.setString(value, forType: .string)
        item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
        showCopiedBadge(badge)
    }

    private func showCopiedBadge(_ badge: String) {
        copiedBadge = badge
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copiedBadge == badge { copiedBadge = nil }
        }
    }
}

private struct DesktopUnattendedPasswordSheet: View {
    @ObservedObject var service: DesktopDirectService
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var showPassword = false
    @State private var saving = false
    @State private var feedback: String?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label(L10n.text("Tailscale 固定密码无人值守"), systemImage: "lock.shield").font(.title2.bold())
                Text(L10n.text("开启后，仅允许来自 Tailscale 内网的连接凭固定密码直接查看或控制此 Mac，无需桌面人工确认。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(service.hasUnattendedPassword ? L10n.text("已设置固定访问密码（更换密码）") : L10n.text("设置固定访问密码"))
                                .font(.headline)
                            Spacer()
                            if service.hasUnattendedPassword {
                                Button(L10n.text("清除密码"), role: .destructive) {
                                    service.clearUnattendedPassword()
                                    password = ""
                                    feedback = L10n.text("已清除固定访问密码并关闭固定密码无人值守。")
                                }.controlSize(.small)
                            }
                        }

                        HStack(spacing: 8) {
                            Group {
                                if showPassword {
                                    TextField(L10n.text("至少 8 个字符的固定访问密码"), text: $password)
                                } else {
                                    SecureField(L10n.text("至少 8 个字符的固定访问密码"), text: $password)
                                }
                            }
                            Button { showPassword.toggle() } label: {
                                Image(systemName: showPassword ? "eye.slash" : "eye")
                            }.buttonStyle(.borderless)
                        }
                        .textFieldStyle(.roundedBorder)

                        HStack(spacing: 8) {
                            Button(L10n.text("随机生成强密码")) {
                                password = DesktopDirectPassword.generateStrongFixed()
                                showPassword = true
                                feedback = L10n.text("已生成随机密码，请复制保存后点击「保存固定密码」。")
                            }
                            if !password.isEmpty {
                                Button(L10n.text("复制当前密码")) {
                                    let item = NSPasteboardItem()
                                    item.setString(password, forType: .string)
                                    item.setData(Data(), forType: .init("org.nspasteboard.ConcealedType"))
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.writeObjects([item])
                                    feedback = L10n.text("已复制固定密码到剪贴板。")
                                }
                            }
                            Spacer()
                            Button(saving ? L10n.text("正在保存…") : L10n.text("保存固定密码")) {
                                savePassword()
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(saving || DesktopDirectPassword.validateFixed(password) != nil)
                        }.controlSize(.small)

                        if let validation = DesktopDirectPassword.validateFixed(password), !password.isEmpty {
                            Text(validation).font(.caption).foregroundStyle(.orange)
                        } else {
                            Text(L10n.text("本地仅在 macOS 钥匙串保存加盐 PBKDF2 校验摘要，不保存明文密码。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(6)
                }

                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle(L10n.text("启用仅限 Tailscale 的固定密码无人值守"), isOn: Binding(
                            get: { service.unattendedPasswordSettings.enabled },
                            set: { service.setUnattendedPasswordEnabled($0) }
                        )).disabled(!service.hasUnattendedPassword)

                        DesktopShareDisplayPicker(center: service.center, selection: Binding(
                            get: { service.unattendedPasswordSettings.grant.shareDisplay },
                            set: { value in
                                var next = service.unattendedPasswordSettings
                                next.grant.virtualDisplayPreset = value.virtualPreset
                                service.updateUnattendedPasswordSettings(next)
                            }
                        ), allowsFixedDisplay: false)

                        Toggle(L10n.text("允许控制鼠标和键盘"), isOn: Binding(
                            get: { service.unattendedPasswordSettings.grant.control },
                            set: { value in
                                var next = service.unattendedPasswordSettings
                                next.grant.control = value
                                service.updateUnattendedPasswordSettings(next)
                            }
                        ))

                        Toggle(L10n.text("共享系统声音"), isOn: Binding(
                            get: { service.unattendedPasswordSettings.grant.audio },
                            set: { value in
                                var next = service.unattendedPasswordSettings
                                next.grant.audio = value
                                service.updateUnattendedPasswordSettings(next)
                            }
                        ))

                        Toggle(L10n.text("登录 macOS 后启动 TaoScreen"), isOn: $launchAtLogin)
                            .onChange(of: launchAtLogin) { _, value in
                                let app = SMAppService.mainApp
                                do {
                                    if value, app.status != .enabled { try app.register() }
                                    if !value, app.status == .enabled || app.status == .requiresApproval { try app.unregister() }
                                    launchMessage = app.status == .requiresApproval ? L10n.text("请在系统设置的登录项中允许 TaoScreen。") : nil
                                } catch { launchMessage = error.localizedDescription }
                            }
                        if let launchMessage { Text(launchMessage).font(.caption).foregroundStyle(.orange) }
                    }
                    .padding(6)
                }

                DesktopPermissionSection(permissions: service.center.permissions,
                                         control: service.unattendedPasswordSettings.grant.control,
                                         restart: service.center.restartForPermissions)

                Text(service.unattendedPasswordStatus).font(.caption).foregroundStyle(.secondary)
                if let feedback { Text(feedback).font(.caption).foregroundStyle(.green) }
                if let message = service.message { Text(message).font(.callout).foregroundStyle(.orange) }

                HStack {
                    Spacer()
                    Button(L10n.text("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(24)
        }
        .frame(width: 600, height: 680)
    }

    private func savePassword() {
        let candidate = password
        saving = true
        feedback = nil
        Task { @MainActor in
            let ok = await service.saveUnattendedPassword(candidate)
            saving = false
            if ok {
                password = ""
                showPassword = false
                feedback = L10n.text("固定访问密码已保存并启用。")
            }
        }
    }
}

private struct DesktopTrustedDevicesView: View {
    @ObservedObject var service: DesktopDirectService
    @Environment(\.dismiss) private var dismiss
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var launchMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(L10n.text("可信设备")).font(.title2.bold())
                Toggle(L10n.text("允许已配对设备通过 Tailscale 无人值守"), isOn: Binding(get: { service.unattendedEnabled }, set: service.setUnattended))
                Text(service.unattendedStatus).font(.caption).foregroundStyle(.secondary)
                Toggle(L10n.text("登录 macOS 后启动 TaoScreen"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, value in
                        let app = SMAppService.mainApp
                        do {
                            if value, app.status != .enabled { try app.register() }
                            if !value, app.status == .enabled || app.status == .requiresApproval { try app.unregister() }
                            launchMessage = app.status == .requiresApproval ? L10n.text("请在系统设置的登录项中允许 TaoScreen。") : nil
                        } catch { launchMessage = error.localizedDescription }
                    }
                if let launchMessage { Text(launchMessage).font(.caption).foregroundStyle(.orange) }
                if let message = service.message { Text(message).font(.callout).foregroundStyle(.orange) }
                DesktopPermissionSection(permissions: service.center.permissions, control: true, restart: service.center.restartForPermissions)
                Divider()
                if service.trustedDevices.isEmpty {
                    ContentUnavailableView(L10n.text("暂无可信设备"), systemImage: "laptopcomputer",
                        description: Text(L10n.text("先使用临时密码或连接码建立直连，再在被控端的确认窗口中选择「记为可信设备」。")))
                        .frame(minHeight: 160)
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(service.trustedDevices) { device in
                            DesktopTrustedDeviceRow(device: device, service: service)
                        }
                    }
                }
                HStack {
                    Spacer()
                    Button(L10n.text("完成")) { dismiss() }.keyboardShortcut(.defaultAction)
                }
            }.padding(24)
        }.frame(width: 600, height: 640)
    }
}

private struct DesktopTrustedDeviceRow: View {
    let device: DesktopTrustedDevice
    @ObservedObject var service: DesktopDirectService
    @State private var address: String

    init(device: DesktopTrustedDevice, service: DesktopDirectService) {
        self.device = device; self.service = service
        _address = State(initialValue: device.address ?? "")
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Label(device.name, systemImage: "desktopcomputer").font(.headline)
                    Spacer()
                    Button(L10n.text("移除"), role: .destructive) { service.removeTrustedDevice(device.publicKey) }
                }
                if device.canRequest {
                    Toggle(L10n.text("允许此设备无人值守连接到本机"), isOn: Binding(get: { device.grant != nil }, set: { enabled in
                        service.updateGrant(enabled ? DesktopTrustedGrant() : nil, for: device.publicKey)
                    }))
                    if let grant = device.grant {
                        DesktopShareDisplayPicker(center: service.center, selection: Binding(get: { grant.shareDisplay }, set: { value in
                            var grant = grant; grant.virtualDisplayPreset = value.virtualPreset
                            service.updateGrant(grant, for: device.publicKey)
                        }), allowsFixedDisplay: false)
                        Toggle(L10n.text("允许控制鼠标和键盘"), isOn: Binding(get: { grant.control }, set: { value in
                            var grant = grant; grant.control = value
                            service.updateGrant(grant, for: device.publicKey)
                        }))
                        Toggle(L10n.text("共享系统声音"), isOn: Binding(get: { grant.audio }, set: { value in
                            var grant = grant; grant.audio = value
                            service.updateGrant(grant, for: device.publicKey)
                        }))
                    }
                }
                if device.canConnect {
                    HStack {
                        TextField(L10n.text("此设备的 Tailscale IP 或 MagicDNS 名称"), text: $address).textFieldStyle(.roundedBorder)
                        Button(L10n.text("一键免密")) { service.connectTrusted(device.publicKey, address: address) }
                            .disabled(service.busy || DesktopDirectEndpoint.parse(address, defaultPort: DesktopTailscaleAddress.port) == nil)
                    }
                }
            }.padding(5)
        }
    }
}

private struct DesktopDirectConnectSheet: View {
    let device: DesktopNearbyDevice
    let connect: (NWEndpoint, String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var credential = ""

    private var canSubmit: Bool {
        switch DesktopDirectCredential.parse(credential) {
        case .temporaryPassword, .legacyCode: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.text("连接 \(device.name)")).font(.title2.bold())
            SecureField(L10n.text("输入被控 Mac 显示的 6 位临时密码或完整连接码"), text: $credential)
                .onSubmit {
                    guard canSubmit else { return }
                    connect(device.endpoint, credential)
                    dismiss()
                }
            HStack {
                Spacer()
                Button(L10n.text("取消"), role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.text("请求连接")) {
                    connect(device.endpoint, credential)
                    dismiss()
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!canSubmit)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width: 440)
    }
}
