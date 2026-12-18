//
//  SdoInstallView.swift
//  XIV on Mac
//
//  CN：全新安装导引。检测到游戏目录无 ffxiv_dx11.exe 时弹出（sdoStartGame 检查，
//  对齐上游 login() 的 FFXIVLoginError.noInstall → InstallerView 行为）。
//  UI 对齐上游 InstallerView 向导设计（ToolHeader + 步骤指示器 + 玻璃选项卡 + 底部
//  取消/上一步/主按钮），去掉上游第 1 步 License（国服无平台/试用选择），
//  保留 体验（卫月/原版）→ 游戏文件 两步。
//  交互也对齐上游「sheet 只收集、进度在主面板」：本面板只做目录选择、清单预检与
//  磁盘预检，开始下载即交接给主面板（sdoRepairGame(asInstall: true)，同一 V3 修复
//  通道：签名 URL + MD5 校验 + 原子替换，幂等可中断重跑）——下载期间用户可浏览
//  新闻/横幅，取消按钮在面板下缘。上游的联网下载源是国际服 Square Enix CDN，
//  对国服不可用，故下载通道不照搬。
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
    @State private var checking = false
    @State private var planText: String?
    @State private var errorText: String?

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
                Button("取消", role: .cancel) { model.sheet = nil }
                Spacer()
                if step > 0 {
                    Button("上一步") { step -= 1 }.disabled(checking)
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
                .disabled(checking)
            }
        }
        .padding(32).frame(width: 620)
        .fileImporter(isPresented: $selectingDir, allowedContentTypes: [.folder]) {
            result in
            if case .success(let url) = result { targetDir = url }
            planText = nil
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

    /// 第 2 步「游戏文件」：安装位置选择 + 清单预检；下载在主面板进行
    private var files: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("下载游戏文件").font(.title2.bold())
            Text(
                "将按盛趣官方文件清单全量下载约 110 GB 游戏文件。点击「开始下载」后本窗口关闭，下载进度显示在启动器主面板——期间可正常浏览新闻与公告，取消按钮在面板下缘。中断退出可随时重新开始，已下载的文件会自动跳过。"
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
                        .disabled(checking)
                }
            }
            .padding(10)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))

            if checking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在检查游戏文件…").font(.caption).foregroundStyle(.secondary)
                }
            }

            if let planText {
                Text(planText).font(.caption).foregroundStyle(.secondary)
            }

            if let errorText {
                Text(errorText)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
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

    /// 预检 + 交接：清单比对给出待下载量、磁盘空间预检，全过才切全局目录并关闭本窗口，
    /// 下载交给主面板 sdoRepairGame(asInstall: true)——错误都留在本面板展示，交接后不再回头
    private func startInstall() {
        errorText = nil
        planText = nil
        checking = true
        Settings.dalamudEnabled = dalamud
        Task {
            defer { checking = false }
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
                        model.sheet = nil
                        model.status = "游戏文件已就绪"
                        model.notice = AppNotice(
                            "无需下载",
                            "检测到游戏文件与官方清单一致，可直接点击「启动游戏」进入游戏。")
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
                        errorText =
                            "目标磁盘剩余空间不足：需约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))，仅剩 \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))。请清理空间或更换安装位置。"
                    }
                    return
                }

                // 预检通过才切换全局游戏目录：空间不足报错时不能丢掉用户原来的目录
                Settings.gamePath = targetDir

                // 交接主面板：sheet 关闭，phase = .repairing 显示校验/下载槽位条与取消按钮
                await MainActor.run {
                    model.sheet = nil
                    model.sdoRepairGame(asInstall: true)
                }
            } catch let error as SdoError {
                await MainActor.run { errorText = error.message }
            } catch {
                await MainActor.run { errorText = error.localizedDescription }
            }
        }
    }
}
