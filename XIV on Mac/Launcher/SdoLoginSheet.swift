//
//  SdoLoginSheet.swift
//  XIV on Mac
//
//  CN：国服登录面板（开发计划 §6）。账密 + 动态码（可选）；不做大区选择 UI（合服后端点自动解析，§6.2）。
//

import SwiftUI

struct SdoLoginSheet: View {
    @ObservedObject var model: LauncherModel
    @State private var account = ""
    @State private var password = ""
    @State private var otp = ""
    @State private var prefilled = false
    @FocusState private var focused: Field?

    private enum Field {
        case account, password, otp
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
                Text("密码").font(.caption).foregroundStyle(.secondary)
                SecureField("密码", text: $password)
                    .textContentType(.password).focused($focused, equals: .password)
                    .onSubmit { submit() }
                    .textFieldStyle(.plain).padding(11)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
            }

            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("动态码（OTP）")
                    Spacer()
                    Text("可选").foregroundStyle(.tertiary)
                }.font(.caption).foregroundStyle(.secondary)
                TextField("动态码（OTP）", text: $otp)
                    .textContentType(.oneTimeCode).focused($focused, equals: .otp)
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
        model.sdoLogin(account: account, password: password, otp: otp)
    }
}
