import AppKit
import Combine
import SwiftUI

struct LoginView: View {
    @ObservedObject private var auth = AuthStore.shared

    @State private var phone = ""
    @State private var code = ""
    @State private var codeSent = false
    @State private var isBusy = false
    @State private var errorMessage: String?
    @State private var devCodeHint: String?
    @State private var resendCountdown = 0
    private let resendTimer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.crop.circle")
                .font(.system(size: 48))
                .foregroundColor(.secondary)

            if auth.isLoggedIn {
                VStack(spacing: 6) {
                    Text("已登录：\(auth.phone)")
                        .font(.headline)
                    Text("你的便签会自动同步到这个账号")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Button("退出登录", role: .destructive) { auth.logout() }
            } else {
                Text("用手机号登录，便签可以在多台设备间同步")
                    .font(.subheadline)
                    .foregroundColor(.secondary)

                VStack(alignment: .leading, spacing: 10) {
                    TextField("手机号", text: $phone)
                        .textFieldStyle(.roundedBorder)
                        .disabled(codeSent)

                    if codeSent {
                        HStack(spacing: 8) {
                            TextField("验证码", text: $code)
                                .textFieldStyle(.roundedBorder)
                            Button(resendCountdown > 0 ? "\(resendCountdown)s" : "重新发送") {
                                sendCode()
                            }
                            .disabled(resendCountdown > 0 || isBusy)
                        }
                        if let devCodeHint {
                            Text("开发模式验证码：\(devCodeHint)（真实短信上线后不会显示）")
                                .font(.caption)
                                .foregroundColor(.orange)
                        }
                    }
                }

                if codeSent {
                    Button(isBusy ? "登录中…" : "登录") { verify() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isBusy || code.isEmpty)
                } else {
                    Button(isBusy ? "发送中…" : "获取验证码") { sendCode() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(isBusy || phone.count != 11)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                        .multilineTextAlignment(.center)
                }
            }
        }
        .padding(28)
        .frame(width: 320, height: codeSent ? 320 : 280)
        .onReceive(resendTimer) { _ in
            if resendCountdown > 0 { resendCountdown -= 1 }
        }
    }

    private func sendCode() {
        errorMessage = nil
        isBusy = true
        AuthStore.shared.requestCode(phone: phone) { devCode in
            isBusy = false
            codeSent = true
            devCodeHint = devCode
            resendCountdown = 60
        } onFailure: { message in
            isBusy = false
            errorMessage = message
        }
    }

    private func verify() {
        errorMessage = nil
        isBusy = true
        AuthStore.shared.verifyCode(phone: phone, code: code) {
            isBusy = false
        } onFailure: { message in
            isBusy = false
            errorMessage = message
        }
    }
}

final class LoginWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 320),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "账号登录"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: LoginView())
        self.init(window: window)
    }
}
