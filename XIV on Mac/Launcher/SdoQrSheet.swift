//
//  SdoQrSheet.swift
//  XIV on Mac
//
//  CN：国服扫码登录（§6.4）。二维码 + 状态轮询（waiting/expired/ok），取消时通知后端清会话。
//  手机端：叨鱼/盛趣通行证 App 扫码确认。
//

import SwiftUI
import AppKit

struct SdoQrSheet: View {
    @ObservedObject var model: LauncherModel
    @State private var qrImage: NSImage?
    @State private var phase: Phase = .loading
    @State private var errorText: String?
    @State private var handle: Int?
    @State private var pollTask: Task<Void, Never>?

    enum Phase { case loading, showing, expired }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("国服扫码登录").font(.headline)
                    Text("用叨鱼 / 盛趣通行证 App 扫码确认，无需输入密码")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if let endpoint = model.sdoEndpoint {
                    Text("\(endpoint.AreaName) · \(endpoint.LobbyHost)")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }

            Group {
                switch phase {
                case .loading:
                    VStack(spacing: 8) {
                        ProgressView().controlSize(.large)
                        Text("正在获取二维码…").font(.caption).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                case .showing:
                    if let qrImage {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable().scaledToFit()
                            .frame(width: 220, height: 220)
                            .background(.white, in: RoundedRectangle(cornerRadius: 8))
                    }
                case .expired:
                    VStack(spacing: 10) {
                        Text("二维码已过期").font(.callout).foregroundStyle(.secondary)
                        Button("刷新二维码") { restart() }
                            .xomPrimaryButton()
                    }
                    .frame(maxWidth: .infinity, minHeight: 220)
                }
            }
            .frame(maxWidth: .infinity)

            if let errorText {
                Text(errorText).font(.caption).foregroundStyle(.red)
            } else if phase == .showing {
                Text("等待手机确认中…").font(.caption).foregroundStyle(.secondary)
            }

            Text("扫码成功后会话（sndaId/tgt）存入 Keychain（cas.sdo.com）；游戏启动链路（P4）尚未接入。")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(24)
        .frame(width: 380)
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
        pollTask = Task { await run() }
    }

    private func run() async {
        do {
            let start = try await backgroundWork { try SdoBridge.qrLoginStart() }
            if Task.isCancelled { return }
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
        while !Task.isCancelled {
            let result = try await backgroundWork { try SdoBridge.qrLoginPoll(handle: handle) }
            if Task.isCancelled { return }
            switch result.State {
            case "ok":
                if let outcome = result.asLoginOutcome {
                    model.sdoSessionSuccess(outcome)
                } else {
                    errorText = "返回数据异常（ok 但缺登录字段）"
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
