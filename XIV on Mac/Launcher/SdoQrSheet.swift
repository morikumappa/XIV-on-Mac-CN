//
//  SdoQrSheet.swift
//  XIV on Mac
//
//  CN：国服扫码登录（§6.4，P8-B 内嵌主面板）。二维码 + 状态轮询（waiting/expired/ok），
//  离开视图时通知后端清会话。手机端：叨鱼 / 盛趣通行证 App 扫码确认。
//

import SwiftUI
import AppKit

struct SdoQrLoginView: View {
    @ObservedObject var model: LauncherModel
    @State private var qrImage: NSImage?
    @State private var phase: Phase = .loading
    @State private var errorText: String?
    @State private var handle: Int?
    @State private var pollTask: Task<Void, Never>?

    enum Phase { case loading, showing, expired }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Group {
                switch phase {
                case .loading:
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.large)
                        Text("正在获取二维码…").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 150)
                case .showing:
                    if let qrImage {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable().scaledToFit()
                            .frame(width: 150, height: 150)
                            .frame(maxWidth: .infinity)
                            .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    }
                case .expired:
                    VStack(spacing: 10) {
                        Text("二维码已过期").font(.callout).foregroundStyle(.secondary)
                        Button("刷新二维码") { restart() }
                            .xomPrimaryButton()
                    }
                    .frame(maxWidth: .infinity, minHeight: 150)
                }
            }
            .frame(maxWidth: .infinity)

            HStack {
                Spacer()
                if let errorText {
                    Text(errorText).font(.caption).foregroundStyle(.red)
                } else if phase == .showing {
                    Text("请用叨鱼 / 盛趣通行证 App 扫码确认").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            Spacer(minLength: 0)

            HStack {
                Toggle("保存登录状态", isOn: $model.sdoKeepLogin)
                    .toggleStyle(.checkbox).font(.caption)
                Spacer()
                Button("刷新二维码") { restart() }
                    .buttonStyle(.link)
                    .font(.caption)
                    // 出错时也留入口：取二维码失败会停在 .loading，只有转圈没有任何可点的按钮
                    .opacity(phase == .showing || errorText != nil ? 1 : 0)
            }
        }
        .frame(height: SdoPanelMetrics.modeContentHeight, alignment: .top)
        .onAppear { restart() }
        .onDisappear {
            pollTask?.cancel()
            if let handle { SdoBridge.qrLoginCancel(handle: handle) }
        }
    }

    private func restart() {
        errorText = nil
        phase = .loading
        pollTask?.cancel()
        // 旧二维码会话要显式通知后端清掉：只取消轮询任务的话后端会话会挂到 300s 超时
        if let handle { SdoBridge.qrLoginCancel(handle: handle) }
        handle = nil
        pollTask = Task { await run() }
    }

    private func run() async {
        do {
            let start = try await backgroundWork { try SdoBridge.qrLoginStart() }
            if Task.isCancelled {
                // 面板已关闭/已刷新：刚建的后端会话没人接管，立刻撤掉
                SdoBridge.qrLoginCancel(handle: start.Handle)
                return
            }
            handle = start.Handle
            if let image = NSImage(data: Data(base64Encoded: start.QrPngBase64) ?? Data()) {
                qrImage = image
            } else {
                errorText = "二维码图片解码失败"
            }
            phase = .showing
            try await pollLoop(handle: start.Handle)
        } catch {
            if !Task.isCancelled { errorText = error.localizedDescription }
        }
    }

    private func pollLoop(handle: Int) async throws {
        // 复查第4轮 L8：瞬时网络错误不终止轮询——连续失败 3 次才放弃，间隔 1.5s，
        // 成功后计数清零。取消（Task.isCancelled）仍立即退出
        var failures = 0
        while !Task.isCancelled {
            let result: SdoPollOutcome
            do {
                result = try await backgroundWork { try SdoBridge.qrLoginPoll(handle: handle) }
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
                    // 复查第4轮 L8：ok 但缺登录字段时给出刷新出口，不再停在 showing
                    errorText = "返回数据异常（ok 但缺登录字段）"
                    phase = .expired
                }
                return
            case "expired":
                phase = .expired
                return
            default: // waiting
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }
}
