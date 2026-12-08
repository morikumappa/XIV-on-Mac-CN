//
//  SdoPushSheet.swift
//  XIV on Mac
//
//  CN：国服推送确认登录（§6.4，SlideLoginChannel）。输入账号 → 盛趣 App 弹出确认 → 序列号核对。
//

import SwiftUI

struct SdoPushSheet: View {
    @ObservedObject var model: LauncherModel
    @State private var account = ""
    @State private var serialNum: String?
    @State private var running = false
    @State private var errorText: String?
    @State private var handle: Int?
    @State private var pollTask: Task<Void, Never>?
    @State private var prefilled = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("国服推送登录").font(.headline)
                    Text("盛趣通行证 App 弹窗确认，无需输入密码")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let endpoint = model.sdoEndpoint {
                    Text("\(endpoint.AreaName) · \(endpoint.LobbyHost)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            if serialNum == nil {
                VStack(alignment: .leading, spacing: 7) {
                    Text("盛趣通行证账号").font(.caption).foregroundStyle(.secondary)
                    TextField("盛趣通行证账号", text: $account)
                        .textContentType(.username)
                        .onSubmit { start() }
                        .textFieldStyle(.plain).padding(11)
                        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                }

                Button {
                    start()
                } label: {
                    HStack {
                        Spacer()
                        if running {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("发送推送确认").fontWeight(.semibold)
                        }
                        Spacer()
                    }.padding(.vertical, 8)
                }
                .xomPrimaryButton().controlSize(.large)
                .disabled(running || account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large)
                    Text("请在手机上确认推送").font(.callout)
                    Text("核对序列号：\(serialNum ?? "")")
                        .font(.title3).fontWeight(.semibold)
                        .textSelection(.enabled)
                    Text("推送 30 秒内有效，超时后可重新发送")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
            }

            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            }

            Text("确认成功后会话（sndaId/tgt）存入 Keychain（cas.sdo.com）；游戏启动链路（P4）尚未接入。")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(width: 380)
        .onAppear {
            guard !prefilled else { return }
            prefilled = true
            account = SdoCredentials.loadSavedAccount()?.account ?? ""
        }
        .onDisappear {
            pollTask?.cancel()
            if let handle { SdoBridge.pushLoginCancel(handle: handle) }
        }
    }

    private func start() {
        guard !running else { return }
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        errorText = nil
        serialNum = nil
        running = true
        pollTask?.cancel()
        pollTask = Task { await run(account: trimmed) }
    }

    private func run(account: String) async {
        do {
            let start = try await backgroundWork { try SdoBridge.pushLoginStart(account: account) }
            if Task.isCancelled { return }
            handle = start.Handle
            serialNum = start.SerialNum
            try await pollLoop(handle: start.Handle)
        } catch {
            if !Task.isCancelled {
                errorText = error.localizedDescription
                running = false
            }
        }
    }

    private func pollLoop(handle: Int) async throws {
        while !Task.isCancelled {
            let result = try await backgroundWork { try SdoBridge.pushLoginPoll(handle: handle) }
            if Task.isCancelled { return }
            switch result.State {
            case "ok":
                if let outcome = result.asLoginOutcome {
                    model.sdoSessionSuccess(outcome)
                } else {
                    errorText = "返回数据异常（ok 但缺登录字段）"
                }
                running = false
                return
            case "expired":
                errorText = "推送已超时，请重新发送"
                serialNum = nil
                running = false
                return
            default: // waiting
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
