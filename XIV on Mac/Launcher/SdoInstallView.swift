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
    /// 预检任务句柄（复查第4轮 #4）：checking 阶段取消时终止 Task，
    /// 防止后台预检返回后仍切目录并交接下载
    @State private var checkTask: Task<Void, Never>?
    @State private var planText: String?
    @State private var errorText: String?
    /// 文件来源：全量下载（默认）或复制已有安装（对齐上游 InstallerView 的 Copy existing
    /// install；复制后仍走清单校验，只补缺失/不一致文件）
    @State private var sourceMode: SourceMode = .download
    @State private var copySource: URL?
    @State private var selectingCopySource = false
    @State private var copying = false
    /// 复制模式是否连带 game/My Games（角色配置：cfg/键位/宏/形象/截图），默认勾选
    @State private var copyMyGames = true
    /// 复制取消旗标（复查 P2-10）：mergeCopy 在后台线程跑，sheet 关闭（onDisappear）时置位。
    /// @State 装引用类型可跨视图刷新保持同一实例
    @State private var copyCancelFlag = CopyCancelFlag()

    private enum SourceMode { case download, copy }

    /// 复制取消旗标盒子（复查 P2-10）：后台复制线程轮询，主线程置位。
    /// 复查第4轮 #5：后台读/主线程写存在数据竞争，NSLock 加锁；@State 装引用类型
    /// 可跨视图刷新保持同一实例
    private final class CopyCancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var cancelled: Bool {
            get { lock.lock(); defer { lock.unlock() }; return value }
            set { lock.lock(); value = newValue; lock.unlock() }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            ToolHeader(
                title: "欢迎使用 XIV on Mac CN",
                subtitle: "检测到尚未安装游戏。一点设置，即可进入艾欧泽亚。",
                symbol: "sparkles")
            // 两步指示器：连接线适中宽度 + 整体居中（上游三步是全宽拉开的；两步
            // 全宽会把标签顶到两端，过窄又挤，120pt 左右与两侧空白最均衡）
            HStack(spacing: 14) {
                stepLabel("体验", number: 0)
                Rectangle().fill(.primary.opacity(0.12)).frame(width: 120, height: 1)
                stepLabel("游戏文件", number: 1)
            }
            .frame(maxWidth: .infinity)
            Group {
                switch step {
                case 0: experience
                default: files
                }
            }.frame(maxWidth: .infinity, minHeight: 285, alignment: .topLeading)
            Divider()
            HStack {
                Button("取消", role: .cancel) {
                    // 复查第4轮 #4：预检中取消要终止后台 Task（预检返回后不再切目录/开下载）
                    checkTask?.cancel()
                    copyCancelFlag.cancelled = true
                    model.sheet = nil
                }
                .disabled(copying)
                Spacer()
                if step > 0 {
                    Button("上一步") { step -= 1 }.disabled(checking || copying)
                }
                Button(
                    step < 1 ? "下一步"
                        : (sourceMode == .copy ? "复制并开始校验" : "开始下载")
                ) {
                    if step < 1 {
                        step = 1
                    } else if sourceMode == .copy {
                        startCopy()
                    } else {
                        startInstall()
                    }
                }
                .xomPrimaryButton()
                .keyboardShortcut(.defaultAction)
                .disabled(checking || copying)
            }
        }
        .padding(32).frame(width: 620)
        // 仅复制进行中禁止交互关闭 sheet（校验阶段底部「取消」按钮本就可用，口径对齐——
        // 复查第3轮 P0-3）；复制中的退出入口是「取消复制」按钮，关窗兜底见 onDisappear
        .interactiveDismissDisabled(copying)
        .onDisappear {
            // P2-10：兜底——sheet 因任何原因关闭而复制仍在跑时置取消旗标，复制尽快停止；
            // 已复制文件保留（幂等，重开向导再复制会跳过已有文件从断点继续）
            // 复查第4轮 #4：预检 Task 一并取消
            checkTask?.cancel()
            copyCancelFlag.cancelled = true
        }
        .fileImporter(isPresented: $selectingDir, allowedContentTypes: [.folder]) {
            result in
            if case .success(let url) = result { targetDir = url }
            planText = nil
        }
        .fileImporter(
            isPresented: $selectingCopySource, allowedContentTypes: [.folder]
        ) { result in
            if case .success(let url) = result { copySource = url }
            errorText = nil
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

    /// 第 2 步「游戏文件」：文件来源（下载/复制已有安装）+ 安装位置 + 清单预检；下载在主面板进行
    private var files: some View {
        VStack(alignment: .leading, spacing: 14) {
            // 来源分段选择（原生分段控件，对齐 CN 登录面板的三模式选择）
            Picker("", selection: $sourceMode) {
                Text("下载").tag(SourceMode.download)
                Text("复制已有安装").tag(SourceMode.copy)
            }
            .pickerStyle(.segmented).labelsHidden()
            .disabled(checking || copying)

            switch sourceMode {
            case .download:
                Text(
                    "将按盛趣官方文件清单全量下载约 110 GB 游戏文件。点击「开始下载」后本窗口关闭，下载进度显示在启动器主面板——期间可正常浏览新闻与公告，取消按钮在面板下缘。中断退出可随时重新开始，已下载的文件会自动跳过。"
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                targetDirRow
            case .copy:
                Text(
                    "选择一个已有的国服游戏目录（含 game/ffxiv_dx11.exe），其中的文件会复制到安装位置；复制完成后按官方清单校验，只补齐缺失或不一致的文件，其余照常下载。"
                )
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

                VStack(alignment: .leading, spacing: 7) {
                    Text("已有游戏文件位置").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        Text(
                            copySource?.path
                                ?? "尚未选择（需含 game/ffxiv_dx11.exe）"
                        )
                        .font(.caption)
                        .foregroundStyle(copySource == nil ? .secondary : .primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        Spacer(minLength: 0)
                        Button("选择…") { selectingCopySource = true }
                            .disabled(checking || copying)
                    }
                }
                .padding(10)
                .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))

                targetDirRow

                Toggle(isOn: $copyMyGames) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("同时复制角色配置文件（game/My Games）")
                        Text(
                            "包含系统设置、键位、宏、角色形象与截图等。取消勾选则目标目录保持全新配置，首次启动会预置国服化默认设置。"
                        )
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
                .disabled(checking || copying)
            }

            if copying {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在复制游戏文件，视数据量可能需要较长时间…")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    // 复查第3轮 P0-3：复制中必须有可见的取消入口（interactiveDismissDisabled
                    // 挡住了关窗逃逸路径，只有旗标按钮能让后台 mergeCopy 停止）
                    Button("取消复制", role: .cancel) {
                        copyCancelFlag.cancelled = true
                    }
                }
            }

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

    /// 安装位置（两种来源模式共用，位于勾选框上方）
    private var targetDirRow: some View {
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
                    .disabled(checking || copying)
            }
        }
        .padding(10)
        .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 10))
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

    /// 目标目录所在卷的可用字节数。volumeAvailableCapacityForImportantUsage 在部分外置卷
    /// （exFAT 移动硬盘、磁盘映像）上返回 0——issue #2：886 GB 的外置盘上该 key 为 0，
    /// volumeAvailableCapacity 返回正确值——因此取两个 key 的 max：正常 APFS 卷上前者 ≥
    /// 后者，max 不改变行为；异常卷上自动落到真实余量。两个 key 都拿不到返回 nil，
    /// 调用方放行（预检只是友好提示，实际写入报错兜底）。
    private static func freeDiskBytes(at url: URL) -> Int64? {
        guard
            let values = try? url.resourceValues(
                forKeys: [
                    .volumeAvailableCapacityForImportantUsageKey,
                    .volumeAvailableCapacityKey,
                ])
        else { return nil }
        // 注意两个 key 类型不同：ForImportantUsage 是 Int64?，volumeAvailableCapacity 是 Int?
        return max(
            values.volumeAvailableCapacityForImportantUsage ?? 0,
            Int64(values.volumeAvailableCapacity ?? 0))
    }

    /// 预检 + 交接：清单比对给出待下载量、磁盘空间预检，全过才切全局目录并关闭本窗口，
    /// 下载交给主面板 sdoRepairGame(asInstall: true)——错误都留在本面板展示，交接后不再回头。
    /// Task 存进 checkTask（复查第4轮 #4）：取消后在每个有副作用的步骤前截断——
    /// 预检本身是阻塞 P/Invoke 取消不会中断，但返回后不再切目录、不再交接下载
    private func startInstall() {
        errorText = nil
        planText = nil
        checking = true
        Settings.dalamudEnabled = dalamud
        checkTask?.cancel()
        checkTask = Task {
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
                guard !Task.isCancelled else { return }
                // P1-6：extra（清单外文件）不计入待下载——修复只重下清单覆盖的 missing/size-mismatch
                let problems = (plan.Problems ?? []).filter { $0.Kind != "extra" }
                let bytes = problems.reduce(Int64(0)) {
                    $0 + max($1.ExpectedSize - $1.ActualSize, 0)
                }
                if problems.isEmpty {
                    await MainActor.run {
                        // 复查第4轮 #1：与下方 :346 下载路径口径一致——目录已可用就先把全局
                        // 游戏目录切过去再关窗。漏了这步的话 sdoStartGame 仍用旧目录判
                        // cnGameInstalled=false，导引反复弹出（复制最新客户端必现死循环）。
                        // 注意不要把这行上移到磁盘预检之前：空间不足报错时不能丢用户旧目录
                        Settings.gamePath = targetDir
                        model.sheet = nil
                        model.status = "游戏文件已就绪"
                        model.notice = AppNotice(
                            "无需下载",
                            "检测到游戏文件与官方清单一致，可直接点击「启动游戏」进入游戏。")
                    }
                    return
                }
                await MainActor.run {
                    // P2-9（复查）：预检是 size-only 快速估算，交接后修复预检是全量 MD5，
                    // 实际待下载数可能略多——文案如实说明，避免「预告 3 个、实际 17 个」被当成出错
                    planText =
                        "预计下载 \(problems.count) 个文件（\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))；按大小快速估算，实际以完整性校验为准，可能略多）"
                }

                // 磁盘空间预检：不够就立刻明说，别让用户下了半小时才发现
                // （余量按清单总字节 + 1GB slack；实际还会多占 tmp/替换间隙，但预检只是友好提示）
                if let free = Self.freeDiskBytes(at: targetDir),
                    free < bytes + 1_000_000_000
                {
                    await MainActor.run {
                        errorText =
                            "目标磁盘剩余空间不足：需约 \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))，仅剩 \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))。请清理空间或更换安装位置。"
                    }
                    return
                }

                guard !Task.isCancelled else { return }
                // 预检通过才切换全局游戏目录：空间不足报错时不能丢掉用户原来的目录
                Settings.gamePath = targetDir

                // 交接主面板：sheet 关闭，phase = .repairing 显示校验/下载槽位条与取消按钮
                await MainActor.run {
                    guard !Task.isCancelled else { return }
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

    /// 复制已有安装 → 清单校验交接。源目录需含 game/ffxiv_dx11.exe（目录本身是
    /// 安装根）或直接含 ffxiv_dx11.exe（目录本身是 game/）；两种布局都接受。
    /// 递归合并复制进安装位置：已存在的文件跳过（不覆盖部分下载成果），复制完成后
    /// 仍走 startInstall 清单校验，缺失/不一致文件照常下载。
    private func startCopy() {
        errorText = nil
        planText = nil
        guard let source = copySource else {
            errorText = "请先选择已有游戏文件的位置。"
            return
        }
        // 解析源 game/ 目录：两种布局（安装根 / game 目录本身）
        let fm = FileManager.default
        let directGame = source.appendingPathComponent("game/ffxiv_dx11.exe")
        let innerGame = source.appendingPathComponent("ffxiv_dx11.exe")
        let sourceGameDir: URL
        if fm.fileExists(atPath: directGame.path) {
            sourceGameDir = source.appendingPathComponent("game", isDirectory: true)
        } else if fm.fileExists(atPath: innerGame.path) {
            sourceGameDir = source
        } else {
            errorText =
                "所选目录不是国服游戏目录（未找到 ffxiv_dx11.exe）。请选择包含 game/ffxiv_dx11.exe 的安装根目录，或直接包含 ffxiv_dx11.exe 的 game 目录。"
            return
        }

        // 复查第4轮 #2：目标等于或位于源目录内部时，mergeCopy 会对同一目录自递归
        // 直到栈溢出。入口拦截（含符号链接解析后的真实路径），比崩溃后兜底更友好
        let srcPath = sourceGameDir.standardizedFileURL.resolvingSymlinksInPath().path
        let dstGame = targetDir.appendingPathComponent("game", isDirectory: true)
        let dstPath = dstGame.standardizedFileURL.resolvingSymlinksInPath().path
        let srcPrefix = srcPath.hasSuffix("/") ? srcPath : srcPath + "/"
        if dstPath == srcPath || dstPath.hasPrefix(srcPrefix) {
            errorText = "安装位置不能与已有游戏目录相同，也不能位于其内部，请另选一个安装位置。"
            return
        }

        // 复查第4轮 #5：允许同向导内取消后重试——清掉上一次的取消旗标，
        // 否则重试时 mergeCopy 第一个条目就抛 CancellationError 秒取消
        copyCancelFlag.cancelled = false
        copying = true
        Settings.dalamudEnabled = dalamud
        let destGame = targetDir.appendingPathComponent("game", isDirectory: true)
        Task {
            defer { copying = false }
            do {
                // 空间预检：源目录总字节数 + 1GB slack，不够就先说明，别复制到一半磁盘满
                // （不复制 My Games 时不把它计入空间需求，避免高估——复查 P2-10）
                // C1（复查第5轮）：递归枚举 110GB 源目录可能耗时数秒到数十秒，挪后台避免卡 UI
                let neededBytes = try await backgroundWork {
                    Self.directoryBytes(sourceGameDir, skippingMyGames: !copyMyGames)
                }
                if let free = Self.freeDiskBytes(at: targetDir),
                    free < neededBytes + 1_000_000_000
                {
                    await MainActor.run {
                        errorText =
                            "目标磁盘剩余空间不足：复制需约 \(ByteCountFormatter.string(fromByteCount: neededBytes, countStyle: .file))，仅剩 \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))。请清理空间或更换安装位置。"
                    }
                    return
                }
                try await backgroundWork {
                    try Self.mergeCopy(
                        from: sourceGameDir, to: destGame,
                        includeMyGames: copyMyGames,
                        shouldCancel: { copyCancelFlag.cancelled })
                }
                await MainActor.run { startInstall() }
            } catch is CancellationError {
                await MainActor.run {
                    errorText = "复制已取消。已复制的文件保留，重新打开向导再复制会跳过这些文件从断点继续。"
                }
            } catch {
                await MainActor.run {
                    errorText = "复制游戏文件失败：\(error.localizedDescription)"
                }
            }
        }
    }

    /// 递归统计目录内普通文件总字节数（磁盘预检用）。
    /// skippingMyGames=true 时跳过顶层 My Games 子树（复查 P2-10：不复制它就别计入空间需求）
    private static func directoryBytes(_ dir: URL, skippingMyGames: Bool = false) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
        else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if skippingMyGames
                && url.lastPathComponent == "My Games"
                && url.path.hasSuffix("/My Games") {
                enumerator.skipDescendants()
                continue
            }
            guard
                let values = try? url.resourceValues(
                    forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true
            else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    /// 递归合并复制：目标已存在的同名文件跳过（保留用户已有/部分下载的文件，
    /// 由后续清单 MD5 校验裁决），仅补目标缺失的文件与目录。
    /// includeMyGames=false 时跳过顶层的 My Games（角色配置目录，用户可选择不带）。
    /// shouldCancel 每个条目前轮询（复查 P2-10）：取消抛 CancellationError，
    /// 已复制文件保留——幂等，重跑从断点继续
    private static func mergeCopy(
        from: URL, to: URL, includeMyGames: Bool = true,
        shouldCancel: () -> Bool = { false }
    ) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: to, withIntermediateDirectories: true)
        let items = try fm.contentsOfDirectory(
            at: from, includingPropertiesForKeys: [.isDirectoryKey])
        for item in items {
            if shouldCancel() { throw CancellationError() }
            if item.lastPathComponent == ".DS_Store" { continue }
            if !includeMyGames
                && item.lastPathComponent == "My Games" { continue }
            let dest = to.appendingPathComponent(item.lastPathComponent)
            // 复查第4轮 #2 兜底：目标与源同一路径直接跳过（入口拦截漏网时防自递归）
            if dest.standardizedFileURL.resolvingSymlinksInPath().path
                == item.standardizedFileURL.resolvingSymlinksInPath().path { continue }

            let values = try? item.resourceValues(
                forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values?.isSymbolicLink == true {
                // 符号链接按文件处理：复制链接本身不递归，防链接环死循环
                if !fm.fileExists(atPath: dest.path) {
                    try fm.copyItem(at: item, to: dest)
                }
            } else if values?.isDirectory == true {
                // 顶层 My Games 已被上方 continue 过滤，递归内不再过滤
                try mergeCopy(
                    from: item, to: dest, includeMyGames: true,
                    shouldCancel: shouldCancel)
            } else if !fm.fileExists(atPath: dest.path) {
                try fm.copyItem(at: item, to: dest)
            }
        }
    }
}
