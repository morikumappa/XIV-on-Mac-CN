//
//  SdoInstallView.swift
//  XIV on Mac
//
//  CN：全新安装导引。检测到游戏目录无 ffxiv_dx11.exe 时弹出（sdoStartGame 检查，
//  对齐上游 login() 的 FFXIVLoginError.noInstall → InstallerView 行为）。
//  UI 对齐上游 InstallerView 向导设计（ToolHeader + 步骤指示器 + 玻璃选项卡 + 底部
//  取消/上一步/主按钮），去掉上游第 1 步 License（国服无平台/试用选择），
//  保留 体验（卫月/原版）→ 游戏文件 两步。
//  下载复用 V3 按清单修复通道（SdoSignedDownloader：签名 URL + MD5 校验 + 原子替换，
//  幂等可中断重跑，中断后已下载文件自动跳过）；上游 InstallerView 的联网下载源是
//  国际服 Square Enix CDN，对国服不可用，故不照搬。
//

import SwiftUI

struct SdoInstallView: View {
    @ObservedObject var model: LauncherModel
    /// 初始取当前 gamePath 而非固定默认值：取消/中断后重开导引能保留上次选择
    /// （能弹出本导引说明 gamePath 下未装游戏，用它做初值是安全的）
    @State private var targetDir: URL = Settings.gamePath
    @State private var selectingDir = false
    @State private var step = 0
    @State private var dalamud = Settings.dalamudEnabled
    @State private var planText: String?
    @State private var running = false
    @State private var fraction: Double = 0
    @State private var progressText: String?
    @State private var done = false
    @State private var errorText: String?
    @State private var pollTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ToolHeader(
                title: "欢迎使用 XIV on Mac",
                subtitle: "检测到尚未安装游戏。一点设置，即可进入艾欧泽亚。",
                symbol: "sparkles")
            HStack(spacing: 8) {
                stepLabel("体验", number: 0)
                Rectangle().fill(.primary.opacity(0.12)).frame(height: 1)
                stepLabel("游戏文件", number: 1)
            }
            Group {
                switch step {
                case 0: experience
                default: files
                }
            }.frame(maxWidth: .infinity, minHeight: 285, alignment: .topLeading)
            Divider()
            HStack {
                if running {
                    // 下载以小时计，执行中必须保留取消入口（占上游 Cancel 的位置）
                    Button("取消下载") { cancelInstall() }
                } else if !done {
                    Button("取消", role: .cancel) { model.sheet = nil }
                }
                Spacer()
                if done {
                    Button("启动游戏") {
                        model.sheet = nil
                        model.sdoStartGame()
                    }
                    .xomPrimaryButton()
                    .keyboardShortcut(.defaultAction)
                } else {
                    if step > 0 {
                        Button("上一步") { step -= 1 }.disabled(running)
                    }
                    Button(step < 1 ? "下一步" : "开始下载") {
                        if step < 1 {
                            step = 1
                        } else {
                            startInstall()
                        }
                    }
                    .xomPrimaryButton()
                    .keyboardShortcut(.defaultAction)
                    .disabled(running)
                }
            }
        }
        .padding(32).frame(width: 620)
        .interactiveDismissDisabled(running)
        .fileImporter(isPresented: $selectingDir, allowedContentTypes: [.folder]) {
            result in
            if case .success(let url) = result { targetDir = url }
            planText = nil
        }
        .onDisappear {
            // 导引被关掉时不能让 110GB 下载变成没有取消入口的孤儿任务
            pollTask?.cancel()
            if running { try? SdoBridge.repairCancel() }
        }
    }

    /// 步骤指示器（对齐上游 InstallerView.stepLabel）：编号圆点 + 连接线
    private func stepLabel(_ title: LocalizedStringKey, number: Int)
        -> some View
    {
        HStack(spacing: 8) {
            Text("\(number + 1)").font(.caption.bold()).frame(
                width: 25, height: 25
            )
            .background(
                number <= step ? XOMStyle.accent : .secondary.opacity(0.15),
                in: Circle()
            )
            .foregroundStyle(number <= step ? .white : .secondary)
            Text(title).font(.caption.weight(step == number ? .bold : .regular))
        }.fixedSize()
    }

    /// 第 1 步「体验」：卫月/原版选择（对齐上游 Experience 步的玻璃选项卡）
    private var experience: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("选择你的冒险方式。").font(.title2.bold())
            option(
                "启动卫月插件支持",
                subtitle: "可随时在设置中关闭卫月",
                symbol: "puzzlepiece.extension", selected: dalamud
            ) { dalamud = true }
            option(
                "启动原版游戏",
                subtitle: "以后可以再启用卫月",
                symbol: "gamecontroller", selected: !dalamud
            ) { dalamud = false }
            Text("卫月（Dalamud）提供插件加载能力，选择会在开始下载时保存。")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    /// 第 2 步「游戏文件」：安装位置 + 下载进度（下载走盛趣 CDN 全量清单）
    private var files: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("下载游戏文件").font(.title2.bold())
            Text(
                "将按盛趣官方文件清单全量下载约 110 GB 游戏文件（下载时间取决于网络速度）。中途退出可随时重新开始，已下载的文件会自动跳过。"
            )
            .font(.callout).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            // 目标目录
            VStack(alignment: .leading, spacing: 7) {
                Text("安装位置").font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Text(targetDir.path)
                        .font(.caption)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                    Button("选择…") { selectingDir = true }
                        .disabled(running)
                }
            }
            .padding(10)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))

            if let planText {
                Text(planText).font(.caption).foregroundStyle(.secondary)
            }

            if running {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: fraction)
                    if let progressText {
                        Text(progressText).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if done {
                Text("安装完成！").font(.callout).foregroundStyle(.green)
            }
        }
    }

    /// 玻璃选项卡（对齐上游 InstallerView.option）
    private func option(
        _ title: LocalizedStringKey, subtitle: LocalizedStringKey,
        symbol: String, selected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 15) {
                Image(systemName: symbol).font(.title2).frame(width: 30)
                    .foregroundStyle(XOMStyle.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).fontWeight(.semibold)
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(
                        selected ? XOMStyle.accent : .secondary)
            }.padding(18).contentShape(Rectangle())
        }.buttonStyle(.plain).xomGlass(radius: 16, interactive: true)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func cancelInstall() {
        // repairFiles 会以 State="cancelled" 快速返回，UI 状态在结果分支里归位
        try? SdoBridge.repairCancel()
    }

    private func startInstall() {
        errorText = nil
        planText = nil
        running = true
        fraction = 0
        progressText = "准备中…"
        Settings.dalamudEnabled = dalamud
        Task {
            defer {
                running = false
                pollTask?.cancel()
            }
            do {
                // V3 修复导出要求目录存在；清单路径 game\ 前缀对应本地 <gamePath>/game/
                try FileManager.default.createDirectory(
                    atPath: targetDir.path, withIntermediateDirectories: true)

                // 快速校验（只比 size）给出待下载量；显式传 targetDir 而不依赖全局
                // gamePath——目录切换延后到磁盘预检通过之后
                let plan = try await backgroundWork {
                    try SdoBridge.integrityCheck(deep: false, path: targetDir)
                }
                // P1-6：extra（清单外文件）不计入待下载——修复只重下清单覆盖的 missing/size-mismatch
                let problems = (plan.Problems ?? []).filter { $0.Kind != "extra" }
                let bytes = problems.reduce(Int64(0)) {
                    $0 + max($1.ExpectedSize - $1.ActualSize, 0)
                }
                if problems.isEmpty {
                    await MainActor.run {
                        done = true
                        fraction = 1
                    }
                    return
                }
                await MainActor.run {
                    planText =
                        "待下载 \(problems.count) 个文件（\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))）"
                }

                // 磁盘空间预检：不够就立刻明说，别让用户下了半小时才发现
                // （余量按清单总字节 + 1GB slack；实际还会多占 tmp/替换间隙，但预检只是友好提示）
                if let values = try? targetDir.resourceValues(
                    forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
                    let free = values.volumeAvailableCapacityForImportantUsage,
                    free < bytes + 1_000_000_000
                {
                    await MainActor.run {
                        model.status = "磁盘空间不足"
                        errorText =
                            "目标磁盘剩余空间不足：需约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))，仅剩 \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))。请清理空间或更换安装位置。"
                    }
                    return
                }

                // 预检通过才切换全局游戏目录：空间不足报错时不能丢掉用户原来的目录
                Settings.gamePath = targetDir

                pollTask = Task {
                    // 速度采样：每 tick 算瞬时速率，EMA（α=0.25）平滑，时间常数约 1s——
                    // 比固定窗口差分平稳；改限速后新速率也 ~1s 内跟上
                    var lastSample: (bytes: Int64, time: Date)?
                    var emaSpeed: Double = 0
                    var speedPerSec: Int64 = 0
                    while !Task.isCancelled {
                        // 每个轮询周期同步一次限速设置（下载中改设置约 250ms 内生效）
                        SdoBridge.setDownloadSpeedLimit()
                        if let p = SdoBridge.repairProgress(), p.Total > 0 {
                            let f = min(1, max(0, Double(p.Done) / Double(p.Total)))
                            // Phase=verify（全新安装覆盖已有目录时的预检 MD5）与 download 共用同一进度管道
                            var text =
                                p.Phase == "verify"
                                ? "正在校验游戏文件完整性 \(Int(f * 100))%（\(ByteCountFormatter.string(fromByteCount: p.Done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file))）"
                                : "正在下载 \(ByteCountFormatter.string(fromByteCount: p.Done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file))"
                            let now = Date()
                            if let s = lastSample {
                                let dt = now.timeIntervalSince(s.time)
                                if dt > 0.1 {
                                    let instant = Double(p.Done - s.bytes) / dt
                                    emaSpeed =
                                        emaSpeed <= 0
                                        ? instant : emaSpeed * 0.75 + instant * 0.25
                                    speedPerSec = max(0, Int64(emaSpeed))
                                    lastSample = (p.Done, now)
                                }
                            } else {
                                lastSample = (p.Done, now)
                            }
                            if speedPerSec > 0 {
                                text +=
                                    "，\(ByteCountFormatter.string(fromByteCount: speedPerSec, countStyle: .file))/秒"
                                // ETA 按分钟粒度四舍五入：秒级数字每秒跳动视觉太噪，分钟级基本稳定
                                let remaining = max(0, p.Total - p.Done)
                                let secs = Int64(Double(remaining) / Double(speedPerSec))
                                let minutes = Int((Double(secs) / 60).rounded())
                                let eta: String
                                if minutes >= 60 {
                                    let h = minutes / 60, m = minutes % 60
                                    eta = m > 0 ? "约 \(h) 小时 \(m) 分钟" : "约 \(h) 小时"
                                } else if minutes >= 1 {
                                    eta = "约 \(minutes) 分钟"
                                } else {
                                    eta = "不足 1 分钟"
                                }
                                text += "，预计下载时间：\(eta)"
                            }
                            await MainActor.run {
                                // 取消后丢弃在途轮询帧，避免旧进度文本覆盖结果状态
                                guard !Task.isCancelled else { return }
                                fraction = f
                                progressText = text
                                model.status = text
                            }
                        }
                        try? await Task.sleep(nanoseconds: 250_000_000)
                    }
                }

                // 阻塞式全量下载（签名 URL + MD5 校验 + 原子替换，幂等）
                let result = try await backgroundWork { try SdoBridge.repairFiles() }
                await MainActor.run {
                    switch result.State {
                    case "ok":
                        done = true
                        fraction = 1
                        progressText = nil
                        model.status = "游戏安装完成"
                    case "cancelled":
                        progressText = nil
                        fraction = 0
                        model.status = "已取消下载"
                        errorText =
                            "已中断下载（\(result.Repaired) 个文件已保留）。可随时点击「开始下载」继续，已下载文件会自动跳过。"
                        model.phase = .ready
                    case "partial":
                        model.status = "部分文件下载失败"
                        errorText =
                            "\(result.Repaired) 个文件已下载，\(result.Failed) 个失败。可点击「开始下载」重试（已下载文件自动跳过）。"
                        model.phase = .ready
                    default:
                        model.status = "下载失败"
                        errorText = "下载失败，请检查网络后重试（已下载文件会自动跳过）。"
                        model.phase = .ready
                    }
                }
            } catch let error as SdoError {
                await MainActor.run {
                    model.status = "下载失败"
                    errorText = error.message
                    model.phase = .ready
                }
            } catch {
                await MainActor.run {
                    model.status = "下载失败"
                    errorText = error.localizedDescription
                    model.phase = .ready
                }
            }
        }
    }
}
