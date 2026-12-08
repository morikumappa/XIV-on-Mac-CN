//
//  SdoLoginSheet.swift
//  XIV on Mac
//
//  CN：国服登录面板（开发计划 §6）。账密登录：密码栏填静态密码或叨鱼动态密码（静密锁账号，v3.13 实测）；
//  国服 cas 协议只有账号+密码两个常驻因子，无独立 OTP 栏（动态元素均按需弹出：验证码/扫码/推送）。不做大区选择 UI（§6.2）。
//

import SwiftUI

struct SdoLoginSheet: View {
    @ObservedObject var model: LauncherModel
    @State private var account = ""
    @State private var password = ""
    @State private var prefilled = false
    @FocusState private var focused: Field?

    private enum Field {
        case account, password
    }

    private var canSubmit: Bool {
        !model.sdoLoginRunning && !account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("国服登录").font(.headline)
                    Text("盛趣通行证 · 合服后自动解析端点，无需选择大区")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let endpoint = model.sdoEndpoint {
                    Text("\(endpoint.AreaName) · \(endpoint.LobbyHost)")
                        .font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("端点未获取").font(.caption2).foregroundStyle(.tertiary)
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text("盛趣通行证账号").font(.caption).foregroundStyle(.secondary)
                TextField("盛趣通行证账号", text: $account)
                    .textContentType(.username).focused($focused, equals: .account)
                    .onSubmit { focused = .password }
                    .textFieldStyle(.plain).padding(11)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("密码")
                    Spacer()
                    Text("静态密码或叨鱼动态密码（静密锁账号）").foregroundStyle(.tertiary)
                }.font(.caption).foregroundStyle(.secondary)
                SecureField("密码", text: $password)
                    .textContentType(.password).focused($focused, equals: .password)
                    .onSubmit { submit() }
                    .textFieldStyle(.plain).padding(11)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }

            Button {
                submit()
            } label: {
                HStack {
                    Spacer()
                    if model.sdoLoginRunning {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("登录").fontWeight(.semibold)
                    }
                    Spacer()
                }.padding(.vertical, 8)
            }
            .xomPrimaryButton().controlSize(.large)
            .keyboardShortcut(.defaultAction).disabled(!canSubmit)

            Text("登录后会话（sndaId/tgt/sessionKey）存入 Keychain（cas.sdo.com）；游戏启动链路尚未接入（P4）。")
                .font(.caption2).foregroundStyle(.tertiary)

            HStack(spacing: 16) {
                Spacer()
                Button("二维码登录") { model.sheet = .sdoQr }
                    .buttonStyle(.link).font(.caption)
                Button("推送确认登录") { model.sheet = .sdoPush }
                    .buttonStyle(.link).font(.caption)
                Spacer()
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear {
            guard !prefilled else { return }
            prefilled = true
            if let saved = SdoCredentials.loadSavedAccount() {
                account = saved.account
                password = saved.password
            }
            focused = account.isEmpty ? .account : .password
        }
    }

    private func submit() {
        guard canSubmit else { return }
        // 国服协议无独立 OTP（v3.13），otp 固定 nil；SdoBridge.login 保留参数以对齐上游导出签名
        model.sdoLogin(account: account, password: password, otp: nil)
    }
}
