//
//  SdoPushSheet.swift
//  XIV on Mac
//
//  CN：国服一键登录（§6.4，P8-B 内嵌主面板）。输入账号 → 盛趣 App 弹出确认 → 序列号核对。
//

import SwiftUI

struct SdoPushLoginView: View {
    @ObservedObject var model: LauncherModel
    @State private var account = ""
    @State private var serialNum: String?
    @State private var running = false
    @State private var errorText: String?
    @State private var handle: Int?
    @State private var pollTask: Task<Void, Never>?
    @State private var prefilled = false
    /// 「删除用户名…」弹窗
    @State private var showRememberedPicker = false
    @State private var rememberedSelection: Set<String> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if serialNum == nil {
                VStack(alignment: .leading, spacing: 7) {
                    Text("盛趣通行证账号").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        TextField("盛趣通行证账号", text: $account)
                            .textContentType(.username)
                            .textFieldStyle(.plain)
                            .disabled(true)
                        if model.sdoAccounts.count > 1 {
                            Menu {
                                ForEach(model.sdoAccounts, id: \.self) { name in
                                    Button(name) { account = name }
                                }
                                Divider()
                                Button(role: .destructive) {
                                    rememberedSelection = []
                                    showRememberedPicker = true
                                } label: {
                                    Label("删除用户名…", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .accessibilityLabel("选择已保存的账号")
                        }
                    }
                    .padding(10)
                    .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
                }

                Spacer(minLength: 0)

                Toggle("保存登录状态", isOn: $model.sdoKeepLogin)
                    .toggleStyle(.checkbox).font(.caption)

                Button {
                    start()
                } label: {
                    HStack {
                        Spacer()
                        Text("一键登录").fontWeight(.semibold)
                        Image(systemName: "arrow.right")
                        Spacer()
                    }.padding(.vertical, 8)
                }
                .xomPrimaryButton().controlSize(.large)
                .disabled(running || account.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } else {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.large)
                    Text("请在手机上确认登录").font(.callout)
                    Text("核对序列号：\(serialNum ?? "")")
                        .font(.title3).fontWeight(.semibold)
                        .textSelection(.enabled)
                    Text("确认请求 30 秒内有效，超时后可重新发送")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.vertical, 8)
            }

            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            } else if running, serialNum == nil {
                HStack {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Text("正在发送登录请求…").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .frame(height: SdoPanelMetrics.modeContentHeight, alignment: .top)
        .sheet(isPresented: $showRememberedPicker) {
            VStack(alignment: .leading, spacing: 14) {
                Text("删除用户名").font(.headline)
                Text("勾选要删除的账号，不影响已保存的登录状态。")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.sdoAccounts, id: \.self) { name in
                        Toggle(
                            name,
                            isOn: Binding(
                                get: { rememberedSelection.contains(name) },
                                set: {
                                    if $0 {
                                        rememberedSelection.insert(name)
                                    } else {
                                        rememberedSelection.remove(name)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.checkbox)
                    }
                }
                HStack {
                    Spacer()
                    Button("取消") { showRememberedPicker = false }
                        .keyboardShortcut(.cancelAction)
                    Button("删除", role: .destructive) {
                        let targets = rememberedSelection
                        for name in targets {
                            model.sdoDeleteRememberedAccount(name)
                        }
                        rememberedSelection = []
                        showRememberedPicker = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(rememberedSelection.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
        .onAppear {
            guard !prefilled else { return }
            prefilled = true
            account = model.sdoAccount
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
        // 上一笔失败/超时的推送会话要显式撤掉，否则会在后端挂到 30s 超时
        if let handle { SdoBridge.pushLoginCancel(handle: handle) }
        handle = nil
        pollTask = Task { await run(account: trimmed) }
    }

    private func run(account: String) async {
        do {
            let start = try await backgroundWork { try SdoBridge.pushLoginStart(account: account) }
            if Task.isCancelled {
                // 面板已关闭/已重发：刚建的后端会话没人接管，立刻撤掉
                SdoBridge.pushLoginCancel(handle: start.Handle)
                return
            }
            handle = start.Handle
            serialNum = start.SerialNum
            try await pollLoop(handle: start.Handle)
        } catch {
            if !Task.isCancelled {
                errorText = error.localizedDescription
                // 回到输入态：serialNum 非 nil 时面板只有「等待确认」那套排版，没有可点的按钮
                serialNum = nil
                running = false
            }
        }
    }

    private func pollLoop(handle: Int) async throws {
        // 复查第4轮 L8：瞬时网络错误不终止轮询——连续失败 3 次才放弃，间隔 1.5s，
        // 成功后计数清零。取消（Task.isCancelled）仍立即退出
        var failures = 0
        while !Task.isCancelled {
            let result: SdoPollOutcome
            do {
                result = try await backgroundWork { try SdoBridge.pushLoginPoll(handle: handle) }
                failures = 0
            } catch {
                if Task.isCancelled { throw CancellationError() }
                failures += 1
                if failures >= 3 { throw error }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                continue
            }
            if Task.isCancelled { return }
            switch result.State {
            case "ok":
                if let outcome = result.asLoginOutcome {
                    model.sdoSessionSuccess(outcome)
                } else {
                    errorText = "返回数据异常（ok 但缺登录字段）"
                    serialNum = nil
                }
                running = false
                return
            case "expired":
                errorText = "登录请求已超时，请重新发送"
                serialNum = nil
                running = false
                return
            default: // waiting
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
