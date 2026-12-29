import AppKit
import Combine
import SwiftUI

// MARK: - 简光品牌标识（与 lumofyi.com /lumo-mark.svg 一致）

struct LumoBrandMark: View {
    var size: CGFloat = 46
    @Environment(\.colorScheme) private var scheme

    private struct Letter: Shape {
        func path(in r: CGRect) -> Path {
            let k = min(r.width, r.height) / 100
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * k, y: r.minY + y * k) }
            var s = Path()
            s.move(to: p(32, 6)); s.addLine(to: p(42.4, 6))
            s.addCurve(to: p(47.3, 12.6), control1: p(46.6, 6), control2: p(48.3, 8.3))
            s.addLine(to: p(35.7, 60.2))
            s.addCurve(to: p(41.8, 68), control1: p(34.4, 65.4), control2: p(36.4, 68))
            s.addLine(to: p(88.5, 68))
            s.addCurve(to: p(93.5, 74.5), control1: p(92.8, 68), control2: p(94.5, 70.3))
            s.addLine(to: p(91.6, 82.3))
            s.addCurve(to: p(76.5, 94), control1: p(89.6, 90.5), control2: p(85.2, 94))
            s.addLine(to: p(24.2, 94))
            s.addCurve(to: p(7.5, 73), control1: p(10.2, 94), control2: p(4.2, 86.6))
            s.addLine(to: p(21.3, 16))
            s.addCurve(to: p(32, 6), control1: p(23.1, 8.6), control2: p(25.6, 6))
            s.closeSubpath()
            return s
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Letter().fill(scheme == .dark ? Color.white : Color(red: 0x22 / 255, green: 0x2B / 255, blue: 0x45 / 255))
            Circle().fill(Color(red: 0x82 / 255, green: 0x93 / 255, blue: 1))
                .frame(width: size * 0.38, height: size * 0.38)
                .offset(x: size * 0.56, y: size * 0.06)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 微信扫码会话管理器（poll_secret 仅存内存，关窗/切走立即销毁）

final class WechatQRController: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, pending, scanned, expired, confirmed, unavailable, failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var qrImage: NSImage?
    @Published private(set) var warning: String?

    var onConfirmed: ((_ needsBindHint: Bool) -> Void)?
    var onUnavailableFallback: (() -> Void)?

    private var session: WechatQRSession?
    private var pollTimer: Timer?
    private var expiryTimer: Timer?
    private var autoRefreshLeft = 2
    private var netFailures = 0
    private var generation = 0

    func start(manual: Bool = true) {
        stop()
        if manual { autoRefreshLeft = 2 }
        generation += 1
        let g = generation
        phase = .loading
        qrImage = nil
        warning = nil
        netFailures = 0

        AuthStore.shared.startWechatLogin { [weak self] result in
            guard let self, g == self.generation else { return }
            switch result {
            case .failure(let err):
                self.phase = .unavailable
                self.warning = err.message
                self.onUnavailableFallback?()
            case .success(let session):
                guard let image = LumoAccountHelper.renderQRImage(from: session.url, size: 200) else {
                    self.phase = .failed("二维码生成失败，请刷新重试")
                    return
                }
                self.session = session
                self.qrImage = image
                self.phase = .pending
                self.scheduleExpiry(after: TimeInterval(session.expiresIn), generation: g)
                self.schedulePoll(after: TimeInterval(session.pollIntervalMs) / 1000.0, generation: g)
            }
        }
    }

    func stop() {
        generation += 1
        pollTimer?.invalidate()
        pollTimer = nil
        expiryTimer?.invalidate()
        expiryTimer = nil
        session = nil
        warning = nil
    }

    private func scheduleExpiry(after seconds: TimeInterval, generation g: Int) {
        expiryTimer?.invalidate()
        expiryTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, g == self.generation else { return }
            self.handleExpired()
        }
    }

    private func schedulePoll(after seconds: TimeInterval, generation g: Int) {
        pollTimer?.invalidate()
        pollTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in
            guard let self, g == self.generation else { return }
            self.pollOnce(generation: g)
        }
    }

    private func handleExpired() {
        pollTimer?.invalidate()
        pollTimer = nil
        expiryTimer?.invalidate()
        expiryTimer = nil
        session = nil
        if autoRefreshLeft > 0 {
            autoRefreshLeft -= 1
            start(manual: false)
        } else {
            phase = .expired
        }
    }

    private func pollOnce(generation g: Int) {
        guard let session else { return }
        AuthStore.shared.pollWechatLogin(ticket: session.ticket, pollSecret: session.pollSecret) { [weak self] status in
            guard let self, g == self.generation else { return }
            switch status {
            case .pending:
                self.netFailures = 0
                self.warning = nil
                self.schedulePoll(after: TimeInterval(session.pollIntervalMs) / 1000.0, generation: g)
            case .scanned:
                self.netFailures = 0
                self.warning = nil
                self.phase = .scanned
                self.schedulePoll(after: TimeInterval(session.pollIntervalMs) / 1000.0, generation: g)
            case .expired:
                self.handleExpired()
            case .confirmed(let needsBindHint):
                self.stop()
                self.phase = .confirmed
                self.onConfirmed?(needsBindHint)
            case .failure(let msg):
                self.netFailures += 1
                if self.netFailures >= 4 {
                    self.stop()
                    self.phase = .failed("网络连接不稳定，未能确认扫码结果，请刷新重试")
                } else {
                    self.warning = msg
                    let backoff = min(Double(session.pollIntervalMs) / 1000.0 * pow(2.0, Double(self.netFailures)), 10.0)
                    self.schedulePoll(after: backoff, generation: g)
                }
            }
        }
    }
}

// MARK: - 简光账号登录 / 绑定 / 账号管理界面

struct LoginView: View {
    @ObservedObject private var auth = AuthStore.shared
    @ObservedObject private var sync = CloudSyncManager.shared
    @ObservedObject var qr: WechatQRController

    @State private var selectedWay: AuthStore.LoginWay = .wechat
    @State private var bindMode: AuthStore.LoginWay? = nil
    @State private var showAfterWxBindHint = false
    @State private var identifier = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var infoMessage: String?
    @State private var resendCountdown = 0
    @State private var logoutArmed = false

    var initialBindWay: AuthStore.LoginWay?
    var onClose: (() -> Void)?
    private let resendTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    private static let brandBlue = Color(red: 0x51 / 255, green: 0x64 / 255, blue: 0xCE / 255)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                LumoBrandMark(size: 42)
                Spacer()
                if let onClose {
                    Button(action: {
                        qr.stop()
                        onClose()
                    }) {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(Color.primary.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                    .help("关闭")
                }
            }
            .padding(.bottom, 16)

            if let activeBind = bindMode {
                bindView(way: activeBind)
            } else if showAfterWxBindHint {
                afterWechatBindView
            } else if auth.isLoggedIn {
                accountCardView
            } else {
                loginFlowView
            }
        }
        .padding(28)
        .frame(width: 390, alignment: .leading)
        .onAppear {
            bindMode = initialBindWay
            qr.onConfirmed = { needsBindHint in
                if needsBindHint {
                    showAfterWxBindHint = true
                } else {
                    infoMessage = "登录成功，正在同步便签…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { onClose?() }
                }
            }
            qr.onUnavailableFallback = {
                if selectedWay == .wechat {
                    selectedWay = auth.phoneEnabled ? .phone : .email
                }
            }
            auth.loadConfig {
                if !auth.isLoggedIn && bindMode == nil {
                    if !auth.wechatEnabled {
                        qr.stop()
                        selectedWay = auth.phoneEnabled ? .phone : .email
                    } else if selectedWay == .wechat && qr.phase == .idle {
                        qr.start(manual: true)
                    }
                }
            }
            if !auth.isLoggedIn && bindMode == nil && auth.wechatEnabled && selectedWay == .wechat && qr.phase == .idle {
                qr.start(manual: true)
            }
        }
        .onDisappear {
            qr.stop()
        }
        .onReceive(resendTimer) { _ in
            if resendCountdown > 0 { resendCountdown -= 1 }
        }
    }

    // MARK: 登录流（微信扫码 + 手机验证码 + 邮箱验证码）

    private var availableWays: [AuthStore.LoginWay] {
        var list: [AuthStore.LoginWay] = []
        if auth.wechatEnabled { list.append(.wechat) }
        if auth.phoneEnabled { list.append(.phone) }
        list.append(.email)
        return list
    }

    private var loginFlowView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("登录简光")
                    .font(.system(size: 22, weight: .bold))
                Text("使用与简光导航（lumofyi.com）相同的账号登录，跨设备自动同步便签、项目与完成历史。")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if availableWays.count > 1 {
                HStack(spacing: 4) {
                    ForEach(availableWays) { way in
                        Button(action: { switchWay(to: way) }) {
                            Text(way.label)
                                .font(.system(size: 12.5, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(selectedWay == way ? Color(nsColor: .controlBackgroundColor) : .clear)
                                        .shadow(color: selectedWay == way ? Color.black.opacity(0.08) : .clear, radius: 1.5, y: 1)
                                )
                                .foregroundColor(selectedWay == way ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.06)))
            }

            if selectedWay == .wechat {
                wechatPanel
            } else {
                codeFormPanel(way: selectedWay, isBinding: false)
            }

            if let infoMessage {
                Text(infoMessage).font(.system(size: 11.5)).foregroundColor(.green)
            }
            if let errorMessage {
                Text(errorMessage).font(.system(size: 11.5)).foregroundColor(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(selectedWay == .wechat
                 ? "首次扫码会自动关注“简光AI”服务号建立账号，取消关注服务号会删除未绑定手机/邮箱的账号与云端便签。"
                 : "首次登录会自动建立账号。退出登录后本机便签会完整保留。")
                .font(.system(size: 10.5))
                .foregroundColor(.secondary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var wechatPanel: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                if let img = qr.qrImage, qr.phase != .loading {
                    Image(nsImage: img)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(8)
                }
                if qr.phase == .loading {
                    ProgressView().controlSize(.regular)
                }
                if case .scanned = qr.phase {
                    qrOverlay(icon: "checkmark.circle.fill", iconColor: .green, text: "已扫码", showRefresh: false)
                } else if case .confirmed = qr.phase {
                    qrOverlay(icon: "checkmark.circle.fill", iconColor: .green, text: "登录成功", showRefresh: false)
                } else if case .expired = qr.phase {
                    qrOverlay(icon: nil, iconColor: .primary, text: "二维码已过期", showRefresh: true)
                } else if case .failed(let msg) = qr.phase {
                    qrOverlay(icon: nil, iconColor: .primary, text: msg, showRefresh: true)
                } else if case .unavailable = qr.phase {
                    qrOverlay(icon: nil, iconColor: .primary, text: "扫码暂不可用", showRefresh: true)
                }
            }
            .frame(width: 192, height: 192)
            .frame(maxWidth: .infinity)

            Text(wechatStatusTip)
                .font(.system(size: 12.5))
                .foregroundColor(.primary.opacity(0.85))
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 6)
    }

    private var wechatStatusTip: String {
        if let warning = qr.warning, !warning.isEmpty, qr.phase == .pending || qr.phase == .scanned {
            return warning
        }
        switch qr.phase {
        case .idle, .loading: return "正在获取二维码…"
        case .pending: return "用微信扫码关注“简光AI”，再点“确认登录”"
        case .scanned: return "已扫码，请在微信里点“确认登录”"
        case .confirmed: return "登录成功"
        case .expired: return "二维码已过期，点「刷新二维码」换一个"
        case .unavailable: return "微信扫码登录暂不可用，请切换手机或邮箱登录"
        case .failed(let msg): return msg
        }
    }

    private func qrOverlay(icon: String?, iconColor: Color, text: String, showRefresh: Bool) -> some View {
        VStack(spacing: 8) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 28))
                    .foregroundColor(iconColor)
            }
            Text(text)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Color(red: 0.1, green: 0.12, blue: 0.16))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 10)
            if showRefresh {
                Button("刷新二维码") { qr.start(manual: true) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.94)))
    }

    // MARK: 手机 / 邮箱验证码表单

    private func codeFormPanel(way: AuthStore.LoginWay, isBinding: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField(way == .phone ? "手机号（中国大陆）" : "你的邮箱", text: $identifier)
                .textFieldStyle(.plain)
                .font(.system(size: 13.5))
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                .disabled(codeSent)
                .opacity(codeSent ? 0.65 : 1)

            if codeSent {
                HStack(spacing: 8) {
                    TextField("6 位验证码", text: $code)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13.5))
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
                        .onChange(of: code) { newVal in
                            let digits = String(newVal.filter(\.isNumber).prefix(6))
                            if digits != newVal { code = digits }
                        }
                    Button(resendCountdown > 0 ? "\(resendCountdown)s 后重发" : "重新发送") {
                        sendCode(way: way)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                    .disabled(resendCountdown > 0 || isBusy)
                }
            }

            Button(action: {
                if codeSent {
                    submitCode(way: way, isBinding: isBinding)
                } else {
                    sendCode(way: way)
                }
            }) {
                HStack(spacing: 6) {
                    if isBusy { ProgressView().controlSize(.small) }
                    Text(codeSent ? (isBinding ? "确认绑定" : "登录") : "获取验证码")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.brandBlue.opacity(isBusy ? 0.6 : 1)))
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .keyboardShortcut(.defaultAction)

            if codeSent {
                Button(way == .phone ? "换个手机号" : "换个邮箱") {
                    codeSent = false
                    code = ""
                    errorMessage = nil
                    infoMessage = nil
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundColor(Self.brandBlue)
            }
        }
    }

    // MARK: 微信纯扫码首次登录后引导绑定

    private var afterWechatBindView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("登录成功")
                .font(.system(size: 20, weight: .bold))
            Text("以前用邮箱或手机号登录过简光吗？绑定一下，便签和网站收藏就合在一起。仅用微信登录时，取消关注服务号会删掉这个账号和云端便签。")
                .font(.system(size: 12.5))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("绑定邮箱") {
                    showAfterWxBindHint = false
                    startBind(.email)
                }
                .buttonStyle(.borderedProminent)
                if auth.phoneEnabled {
                    Button("绑定手机号") {
                        showAfterWxBindHint = false
                        startBind(.phone)
                    }
                    .buttonStyle(.bordered)
                }
            }
            Button("以后再说") {
                showAfterWxBindHint = false
                onClose?()
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundColor(.secondary)
        }
    }

    // MARK: 绑定另一种登录方式

    private func bindView(way: AuthStore.LoginWay) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(way == .phone ? "绑定手机号" : "绑定邮箱")
                .font(.system(size: 20, weight: .bold))
            Text("绑定后两种方式登录的是同一个账号；如果对方已经是单独账号，两边的便签与收藏会自动合并。")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            codeFormPanel(way: way, isBinding: true)

            if let infoMessage {
                Text(infoMessage).font(.system(size: 11.5)).foregroundColor(.green)
            }
            if let errorMessage {
                Text(errorMessage).font(.system(size: 11.5)).foregroundColor(.red)
            }

            Button("返回账号信息") {
                bindMode = nil
                codeSent = false
                code = ""
                identifier = ""
                errorMessage = nil
                infoMessage = nil
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5))
            .foregroundColor(.secondary)
        }
    }

    // MARK: 已登录账号管理卡片

    private var accountCardView: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(auth.displayName)
                    .font(.system(size: 20, weight: .bold))
                Text("已与简光导航网站（lumofyi.com）同步账号")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: sync.isSyncing ? "arrow.triangle.2.circlepath" : (sync.errorMessage == nil ? "checkmark.icloud.fill" : "exclamationmark.icloud.fill"))
                        .foregroundColor(sync.errorMessage == nil ? .green : .orange)
                    Text(sync.isSyncing ? "正在同步…" : (sync.statusText.isEmpty ? "等待同步" : sync.statusText))
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Button("立即同步") {
                        CloudSyncManager.shared.syncNow(reason: .manual)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(sync.isSyncing)
                }
                if let err = sync.errorMessage {
                    Text(err).font(.system(size: 11)).foregroundColor(.red)
                }
            }
            .padding(12)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))

            VStack(alignment: .leading, spacing: 8) {
                Text("已关联登录方式")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(.secondary)
                identityRow(title: "微信", value: auth.hasWechat ? "已关联" : "未关联", bindAction: nil)
                identityRow(
                    title: "邮箱",
                    value: auth.hasEmail ? auth.boundMail : "未绑定",
                    bindAction: auth.hasEmail ? nil : { startBind(.email) }
                )
                identityRow(
                    title: "手机",
                    value: auth.hasPhone ? auth.boundPhone : "未绑定",
                    bindAction: (auth.hasPhone || !auth.phoneEnabled) ? nil : { startBind(.phone) }
                )
            }

            Divider()

            HStack {
                if logoutArmed {
                    Text("退出后本机便签会完整保留")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("取消") { logoutArmed = false }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                    Button("确认退出", role: .destructive) {
                        logoutArmed = false
                        auth.logout()
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.small)
                } else {
                    Spacer()
                    Button("退出登录", role: .destructive) { logoutArmed = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
        }
    }

    private func identityRow(title: String, value: String, bindAction: (() -> Void)?) -> some View {
        HStack {
            Text(title).font(.system(size: 12.5)).foregroundColor(.secondary).frame(width: 40, alignment: .leading)
            Text(value).font(.system(size: 12.5)).foregroundColor(.primary)
            Spacer()
            if let bindAction {
                Button("去绑定", action: bindAction)
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Self.brandBlue)
            }
        }
    }

    // MARK: 动作

    private func switchWay(to way: AuthStore.LoginWay) {
        guard way != selectedWay else { return }
        selectedWay = way
        identifier = ""
        code = ""
        codeSent = false
        errorMessage = nil
        infoMessage = nil
        if way == .wechat {
            qr.start(manual: true)
        } else {
            qr.stop()
        }
    }

    private func startBind(_ way: AuthStore.LoginWay) {
        bindMode = way
        identifier = ""
        code = ""
        codeSent = false
        errorMessage = nil
        infoMessage = nil
    }

    private func sendCode(way: AuthStore.LoginWay) {
        errorMessage = nil
        infoMessage = nil
        isBusy = true
        auth.sendCode(way: way, identifier: identifier) { result in
            isBusy = false
            switch result {
            case .success:
                codeSent = true
                resendCountdown = 60
                infoMessage = way == .phone ? "验证码已发送到手机，10 分钟内有效" : "验证码已发送到邮箱，10 分钟内有效（没收到请查垃圾邮件）"
            case .failure(let err):
                errorMessage = err.message
            }
        }
    }

    private func submitCode(way: AuthStore.LoginWay, isBinding: Bool) {
        errorMessage = nil
        infoMessage = nil
        isBusy = true
        let completion: (Result<Void, AuthAPIError>) -> Void = { result in
            isBusy = false
            switch result {
            case .success:
                codeSent = false
                code = ""
                if isBinding {
                    bindMode = nil
                    infoMessage = "绑定成功，正在合并同步便签…"
                } else {
                    infoMessage = "登录成功，正在同步便签…"
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { onClose?() }
                }
            case .failure(let err):
                errorMessage = err.message
            }
        }
        if isBinding {
            auth.bind(way: way, identifier: identifier, code: code, completion: completion)
        } else {
            auth.login(way: way, identifier: identifier, code: code, completion: completion)
        }
    }
}

final class LoginWindowController: NSWindowController, NSWindowDelegate {
    private let qrController = WechatQRController()

    /// 显式提供无参构造器，避免无参调用 LoginWindowController() 命中父类 NSWindowController.init() 导致 window == nil
    convenience init() {
        self.init(bindWay: nil)
    }

    convenience init(bindWay: AuthStore.LoginWay?) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 480),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = bindWay == nil ? "简光账号与云同步" : "绑定登录方式"
        window.center()
        window.isReleasedWhenClosed = false
        self.init(window: window)
        window.delegate = self
        window.contentView = NSHostingView(rootView: LoginView(qr: qrController, initialBindWay: bindWay, onClose: { [weak self] in
            self?.close()
        }))
    }

    deinit {
        qrController.stop()
    }

    func windowWillClose(_ notification: Notification) {
        qrController.stop()
    }
}
