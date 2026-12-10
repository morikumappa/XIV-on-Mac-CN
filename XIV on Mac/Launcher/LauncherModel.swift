//
//  LauncherModel.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 29.09.26.
//

import AppKit
import Combine
import SwiftUI

@MainActor
final class LauncherModel: ObservableObject {
    enum Phase { case preparing, ready, login, patching, repairing, playing }
    enum Sheet: String, Identifiable {
        case installer, otp, rosetta, sdoLogin, sdoQr, sdoPush
        var id: String { rawValue }
    }

    @Published var username = "" {
        didSet {
            if username != oldValue { oneTimePassword = "" }
        }
    }
    @Published var password = ""
    @Published var oneTimePassword = "" {
        didSet {
            let digits = OneTimeCode.sanitize(oneTimePassword)
            if oneTimePassword != digits { oneTimePassword = digits }
        }
    }
    @Published var autoLogin = Settings.autoLogin {
        didSet { Settings.autoLogin = autoLogin }
    }
    @Published var automaticOTP = Settings.usesOneTimePassword
    @Published var accounts: [LoginCredentials] = []
    @Published var phase: Phase = .preparing
    @Published var status = String(localized: "Preparing launcher…")
    @Published var news: [Frontier.Info.News] = []
    @Published var topics: [Frontier.Info.News] = []
    @Published var banners: [Frontier.LoadedBanner] = []
    @Published var loadingBanners = true
    @Published var loadingNews = true
    @Published var newsUnavailable = false
    @Published var notice: AppNotice?
    @Published var sheet: Sheet?
    // CN：国服登录（§6）。端点自动解析（不做大区 UI，§6.2）
    @Published var sdoEndpoint: SdoEndpoint?
    @Published var sdoLoginRunning = false
    @Published var sdoGameRunning = false
    @Published var sdoCheckingIntegrity = false
    @Published var sdoRepairing = false
    @Published var sdoRepairProgressText: String?
    @Published var sdoV3Checking = false
    @Published var sdoV3Updating = false
    @Published var sdoV3ProgressText: String?
    @Published var selectingGamePath = false
    @Published var unvalidatedGamePath: URL?
    @Published var needsFirstAid = false
    @Published private(set) var runningGames = 0
    let patcher = PatchController()
    let repairer = RepairController()
    private var otp: OTP?
    private var otpUsername: String?
    private var observers = Set<AnyCancellable>()
    private var started = false
    private var migrated = false
    private var refreshingNews = false
    private var launcherUpdatePending = true
    private var pendingAutoLogin = false
    private var autoLoginSuppressed = false
    private let bannerImages = MemoryPrefetchCache<NSImage> { url in
        try? await backgroundWork { Frontier.fetchImage(url: url) }
    }

    var isBusy: Bool { phase != .ready && phase != .playing }
    var canLogin: Bool {
        (phase == .ready || phase == .playing)
            && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !password.isEmpty
            && OneTimeCode.isValid(oneTimePassword)
    }

    init() {
        NotificationCenter.default.publisher(for: .loginInfo)
            .receive(on: DispatchQueue.main).sink { [weak self] notification in
                if let info = notification.userInfo?[Notification.status.info]
                    as? String
                {
                    self?.status = info
                }
            }.store(in: &observers)
        NotificationCenter.default.publisher(for: .otpPush)
            .receive(on: DispatchQueue.main).sink { [weak self] notification in
                guard let self, let source = notification.object as? OTP,
                    source === self.otp, self.automaticOTP,
                    self.otpUsername == self.username
                else { return }
                if let info = notification.userInfo?[Notification.status.info]
                    as? String
                {
                    self.oneTimePassword = info
                }
            }.store(in: &observers)
    }

    func start(migrated: Bool) async {
        guard !started else { return }
        started = true
        self.migrated = migrated
        Task { await refreshNews() }
        fetchSdoEndpoint()
        status = String(localized: "Loading saved accounts…")
        let saved = try? await backgroundWork {
            (Settings.credentials, LoginCredentials.accounts)
        }
        username = saved?.0?.username ?? ""
        password = saved?.0?.password ?? ""
        accounts = saved?.1 ?? []
        configureOTP()
        if Util.getXOMRuntimeEnvironment() == .appleSiliconNative
            && !Util.rosettaIsInstalled()
        {
            sheet = .rosetta
        } else {
            await prepareRuntime()
        }
    }

    func installRosetta() {
        sheet = nil
        Task {
            status = String(localized: "Installing Rosetta…")
            _ = try? await backgroundWork {
                Util.launch(
                    exec: URL(fileURLWithPath: "/usr/sbin/softwareupdate"),
                    args: ["--install-rosetta", "--agree-to-license"],
                    blocking: true)
            }
            guard Util.rosettaIsInstalled() else {
                sheet = .rosetta
                return
            }
            await prepareRuntime()
        }
    }

    private func prepareRuntime() async {
        status = String(localized: "Preparing game runtime…")
        if !Util.supportedGPU() {
            notice = AppNotice("UNSUPPORTED_GPU", "UNSUPPORTED_GPU_INFORMATIVE")
        }
        let needsMigration = migrated
        _ = try? await backgroundWork {
            Wine.boot()
            if needsMigration { PrefixMigrator.migrateWineRegistrySettings() }
        }
        await checkBoot()
    }

    private func checkBoot(thenLogin: Bool = false) async {
        // CN（v3.13 事故教训）：上游 boot 检查走国际服端点（patch-bootver.ffxiv.com），
        // 对国服游戏会返回国际服 boot 补丁并被自动安装，已实际污染国服 boot 目录。
        // 国服 boot 更新改走 SdoGameUpdateServices（P5，tryGameCheckUpdate），CN 版在此禁用上游链。
        phase = .ready
        status = String(localized: "Ready to play")
        let bypass = NSEvent.modifierFlags.contains(.shift)
        if thenLogin {
            login()
        } else {
            pendingAutoLogin = autoLogin && !bypass
            attemptAutoLogin()
        }
    }

    func launcherUpdateCheckStarted() {
        launcherUpdatePending = true
    }

    func launcherUpdateCheckFinished() {
        launcherUpdatePending = false
        attemptAutoLogin()
    }

    func suppressAutoLoginForSession() {
        autoLoginSuppressed = true
        pendingAutoLogin = false
    }

    private func attemptAutoLogin() {
        guard pendingAutoLogin, !launcherUpdatePending else { return }
        pendingAutoLogin = false
        guard autoLogin, !autoLoginSuppressed, phase == .ready,
            runningGames == 0, !NSEvent.modifierFlags.contains(.shift)
        else { return }
        login()
    }

    func refreshNews() async {
        guard !refreshingNews else { return }
        refreshingNews = true
        loadingNews = true
        loadingBanners = true
        defer {
            refreshingNews = false
            loadingNews = false
            loadingBanners = false
        }
        async let bannerResult = prefetchBanners()
        let info = try? await backgroundWork { Frontier.info }
        if let info {
            news = info.pinned + info.news
            topics = info.topics
        }
        newsUnavailable = info == nil
        loadingNews = false
        if let fetched = await bannerResult { banners = fetched }
    }

    private func prefetchBanners() async -> [Frontier.LoadedBanner]? {
        guard let metadata = try? await backgroundWork({ Frontier.banners })
        else {
            return nil
        }
        let urls = metadata.compactMap { URL(string: $0.lsbBanner) }
        let images = await bannerImages.prefetch(urls)
        let loaded = metadata.compactMap { banner -> Frontier.LoadedBanner? in
            guard let url = URL(string: banner.lsbBanner),
                let image = images[url],
                let destination = URL(string: banner.link)
            else { return nil }
            return Frontier.LoadedBanner(
                id: banner.lsbBanner, destination: destination, image: image)
        }
        return loaded.isEmpty && !metadata.isEmpty ? nil : loaded
    }

    func selectAccount(_ account: LoginCredentials) {
        username = account.username
        password = account.password
        oneTimePassword = ""
        configureOTP(force: true)
    }

    func configureOTP(force: Bool = false) {
        let account = automaticOTP && !username.isEmpty ? username : nil
        guard force || account != otpUsername else { return }
        otp?.stop()
        otp = nil
        otpUsername = account
        oneTimePassword = ""
        if let account { otp = OTP(username: account) }
    }

    func toggleAutomaticOTP(_ enabled: Bool) {
        automaticOTP = enabled
        Settings.usesOneTimePassword = enabled
        if enabled && !OTP.secretStored(username: username) { sheet = .otp }
        configureOTP()
    }

    func saveOTP(secret: String) {
        OTP.store(username: username, secret: secret)
        configureOTP(force: true)
        sheet = nil
    }

    func finishInstallation() {
        sheet = nil
        Task { await checkBoot(thenLogin: true) }
    }

    func chooseGamePath(_ url: URL) {
        if InstallerView.isValidGameDirectory(gamePath: url.path) {
            Settings.gamePath = url
        } else {
            unvalidatedGamePath = url
        }
    }

    func login(repair: Bool = false) {
        guard canLogin else { return }
        pendingAutoLogin = false
        if FirstAidModel().cfgCheckSevereProblems() {
            needsFirstAid = true
            return
        }
        Settings.credentials = LoginCredentials(
            username: username, password: password,
            oneTimePassword: oneTimePassword.isEmpty ? nil : oneTimePassword)
        phase = .login
        status = NSLocalizedString("LOGGING_IN", comment: "")
        Task {
            do {
                guard FFXIVApp().installed else {
                    throw FFXIVLoginError.noInstall
                }
                let result = try await backgroundWork {
                    GraphicsInstaller.ensureBackend()
                    if Frontier.loginMaintenance {
                        throw FFXIVLoginError.maintenance
                    }
                    return try LoginResult(repair)
                }
                guard result.state != .NoService else {
                    throw FFXIVLoginError.notPlayable
                }
                if result.state == .NoTerms {
                    Wine.launch(command: "\"\(FFXIVApp().bootExe64URL.path)\"")
                    throw FFXIVLoginError.noTerms
                }
                if repair {
                    phase = .repairing
                    let message = await repairer.repair(result)
                    restoreIdle()
                    notice = AppNotice("REPAIR_RESULT", message)
                    return
                }
                if let patches = result.pendingPatches, !patches.isEmpty {
                    phase = .patching
                    try await patcher.install(patches)
                }
                phase = .login
                status = String(localized: "Updating Dalamud")
                let dalamud = try await backgroundWork {
                    if Frontier.gameMaintenance {
                        throw FFXIVLoginError.maintenance
                    }
                    return result.dalamudInstallState
                }
                if Settings.dalamudEnabled && dalamud == .failed {
                    notice = AppNotice(
                        "DALAMUD_START_FAILURE",
                        "DALAMUD_START_FAILURE_INFORMATIONAL")
                }
                status = String(localized: "Starting Game")
                let process = try await backgroundWork {
                    try result.startGame(dalamud == .ok)
                }
                phase = .playing
                status = String(localized: "Game running")
                runningGames += 1
                NSApp.hide(nil)
                AddOn.launchNotify()
                Task { await monitor(process) }
                if let saved = try? await backgroundWork({
                    LoginCredentials.accounts
                }) {
                    accounts = saved
                }
            } catch FFXIVLoginError.noInstall {
                restoreIdle()
                sheet = .installer
            } catch {
                restoreIdle()
                oneTimePassword = ""
                let title: String
                switch error {
                case XLError.loginError: title = "LOGIN_ERROR"
                case XLError.startError: title = "START_ERROR"
                default:
                    title = (error as? LocalizedError)?.failureReason ?? "Error"
                }
                notice = AppNotice(title, error.localizedDescription)
            }
        }
    }

    private func monitor(_ process: ProcessInformation) async {
        let exitCode = (try? await backgroundWork { process.exitCode }) ?? -1
        Log.information("Game exited with exit code \(exitCode)")
        runningGames = max(0, runningGames - 1)
        if !isBusy {
            restoreIdle()
        }
        if exitCode != 0 && Settings.nonZeroExitError {
            NSApp.unhide(nil)
            notice = AppNotice(
                "GAME_START_FAILURE", "GAME_START_FAILURE_INFORMATIONAL")
        } else if Settings.exitWithGame && runningGames == 0 && !isBusy {
            Util.quit()
        }
    }

    private func restoreIdle() {
        phase = runningGames > 0 ? .playing : .ready
        status =
            runningGames > 0
            ? String(localized: "Game running")
            : String(localized: "Ready to play")
    }

    // MARK: - CN 国服登录（§6）

    /// 端点自动解析；失败不致命（sheet 内显示"未获取"，登录时后端会重新解析）
    func fetchSdoEndpoint() {
        Task {
            sdoEndpoint = try? await backgroundWork { try SdoBridge.getEndpoint() }
        }
    }

    /// 三条登录路径（账密/扫码/推送）统一成功处理：凭据+会话进 Keychain、关 sheet、notice
    func sdoSessionSuccess(_ outcome: SdoLoginOutcome, savedPassword: String = "") {
        let account = outcome.InputUserId.isEmpty ? outcome.SndaId : outcome.InputUserId
        SdoCredentials.save(account: account, password: savedPassword)
        SdoCredentials.saveSession(
            SdoLoginSession(
                username: account, sndaId: outcome.SndaId, tgt: outcome.Tgt,
                quickLoginSecret: outcome.QuickLoginSecret, guid: outcome.Guid))
        status = "国服登录成功"
        CNLog.sdo.notice("login 成功：State=\(outcome.State, privacy: .public) sndaId=\(outcome.SndaId, privacy: .public)")
        sheet = nil
        notice = AppNotice(
            "国服登录成功",
            "账号：\(account)\n"
                + "sndaId：\(outcome.SndaId.isEmpty ? "（空）" : outcome.SndaId)\n"
                + "tgt：\(outcome.Tgt.isEmpty ? "（空）" : String(outcome.Tgt.prefix(16)) + "…")\n"
                + "会话已存入 Keychain（cas.sdo.com）。游戏启动链路（P4）尚未接入。")
    }

    /// 账密登录：成功则会话进 Keychain（cas.sdo.com），错误走中文 notice。
    /// 游戏启动链路（P4）尚未接入，本阶段只到"拿到 LoginResult"（§6 验收）。
    func sdoLogin(account: String, password: String, otp: String?) {
        guard !sdoLoginRunning else { return }
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty else { return }
        sdoLoginRunning = true
        status = "正在登录盛趣通行证…"
        Task {
            defer { sdoLoginRunning = false }
            do {
                let outcome = try await backgroundWork {
                    try SdoBridge.login(
                        account: trimmed, password: password,
                        otp: (otp?.isEmpty ?? true) ? nil : otp)
                }
                sdoSessionSuccess(outcome, savedPassword: password)
            } catch let error as SdoError {
                CNLog.sdo.error("login 失败（SdoError）：\(error.message, privacy: .public)")
                notice = AppNotice("国服登录失败", error.message)
            } catch {
                CNLog.sdo.error("login 失败（\(String(describing: type(of: error)), privacy: .public)）：\(error.localizedDescription, privacy: .public)")
                notice = AppNotice("国服登录失败", error.localizedDescription)
            }
        }
    }

    /// P5 修复工具第一步（§9.2）：V3 官方清单逐文件校验。fast=size 秒级；deep=全量 MD5（外置盘耗时）
    func sdoIntegrityCheck(deep: Bool) {
        guard !sdoCheckingIntegrity else { return }
        sdoCheckingIntegrity = true
        status = deep ? "正在全量校验游戏文件（MD5）…" : "正在快速校验游戏文件…"
        Task {
            defer { sdoCheckingIntegrity = false }
            do {
                let result = try await backgroundWork { try SdoBridge.integrityCheck(deep: deep) }
                let problems = result.Problems ?? []
                if result.State == "ok" {
                    status = "游戏文件完整（\(result.Ok)/\(result.TotalListed)）"
                    notice = AppNotice(
                        "完整性校验通过",
                        "清单文件 \(result.TotalListed) 个全部匹配，游戏文件健康。")
                } else {
                    let missing = problems.filter { $0.Kind == "missing" }.count
                    let sizeBad = problems.filter { $0.Kind == "size-mismatch" }.count
                    let md5Bad  = problems.filter { $0.Kind == "md5-mismatch" }.count
                    let extra   = problems.filter { $0.Kind == "extra" }.count
                    status = "发现 \(problems.count) 个文件异常"
                    var detail = "清单 \(result.TotalListed) 个，正常 \(result.Ok) 个。\n"
                    if missing > 0 { detail += "缺失 \(missing) 个\n" }
                    if sizeBad > 0 { detail += "大小不符 \(sizeBad) 个\n" }
                    if md5Bad > 0 { detail += "内容不符 \(md5Bad) 个\n" }
                    if extra > 0 { detail += "清单外多出 \(extra) 个（可能正常）" }
                    notice = AppNotice("发现文件异常", detail + "\n修复（按清单重下损坏文件）将在下一阶段接入。")
                }
            } catch let error as SdoError {
                CNLog.sdo.error("integrityCheck 失败：\(error.message, privacy: .public)")
                notice = AppNotice("完整性校验失败", error.message)
                status = "校验失败"
            } catch {
                notice = AppNotice("完整性校验失败", error.localizedDescription)
                status = "校验失败"
            }
        }
    }

    /// P5 修复工具（V3 按清单修复）：校验 → mismatch 文件签名下载 → MD5 校验 → 原子替换。
    /// 耗时 = 待修文件总字节数 / CDN 速度；进度由 Timer 轮询 tryGameRepairProgress 更新到状态栏。
    func sdoRepairGame() {
        guard !sdoRepairing, !sdoCheckingIntegrity else { return }
        sdoRepairing = true
        status = "正在修复游戏文件…"
        sdoRepairProgressText = nil
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.sdoRepairing else { return }
            DispatchQueue.main.async {
                if let p = SdoBridge.repairProgress(), p.Total > 0 {
                    let pct = Int(Double(p.Done) / Double(p.Total) * 100)
                    self.sdoRepairProgressText = "\(pct)%（\(ByteCountFormatter.string(fromByteCount: p.Done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file))）"
                    self.status = "正在修复游戏文件 \(self.sdoRepairProgressText ?? "")"
                }
            }
        }
        Task {
            defer {
                timer.invalidate()
                sdoRepairing = false
                sdoRepairProgressText = nil
            }
            do {
                let result = try await backgroundWork { try SdoBridge.repairFiles() }
                switch result.State {
                case "ok":
                    status = "修复完成（\(result.Repaired) 个文件）"
                    notice = AppNotice(
                        "修复完成",
                        "已按官方清单重下并替换 \(result.Repaired) 个文件（\(ByteCountFormatter.string(fromByteCount: result.TotalBytes, countStyle: .file))）。\n建议再次运行「完整性校验」确认。")
                case "partial":
                    status = "部分修复（\(result.Repaired) 成功 / \(result.Failed) 失败）"
                    notice = AppNotice(
                        "部分文件修复失败",
                        "\(result.Repaired) 个文件已修复，\(result.Failed) 个失败。\n失败文件清单见日志，可重试（修复是幂等的）。")
                default:
                    status = "修复失败"
                    notice = AppNotice("修复失败", "所有文件下载或校验失败，详见日志。可稍后重试。")
                }
            } catch let error as SdoError {
                CNLog.sdo.error("repair 失败：\(error.message, privacy: .public)")
                notice = AppNotice("修复失败", error.message)
                status = "修复失败"
            } catch {
                notice = AppNotice("修复失败", error.localizedDescription)
                status = "修复失败"
            }
        }
    }

    /// P5 V3 增量更新（AtmoOmen 架构）：版本图检查 → 增量 zip 下载 → vcdiff 应用。
    /// 阻塞式执行；进度 Timer 轮询 tryGameV3UpdateProgress。
    func sdoV3CheckUpdate() {
        guard !sdoV3Checking, !sdoV3Updating else { return }
        sdoV3Checking = true
        status = "正在检查游戏更新（V3）…"
        Task {
            defer { sdoV3Checking = false }
            do {
                let result = try await backgroundWork { try SdoBridge.v3CheckUpdate() }
                switch result.State {
                case "up-to-date":
                    status = "游戏已是最新（\(result.CurrentVersion)）"
                    notice = AppNotice("已是最新版本", "当前游戏版本：\(result.CurrentVersion)")
                case "needs-update":
                    let names = (result.Packages ?? []).map { "\($0.From) → \($0.To)" }.joined(separator: "\n")
                    status = "有 \(result.Packages?.count ?? 0) 个增量包待安装"
                    notice = AppNotice(
                        "发现游戏更新",
                        "当前版本：\(result.CurrentVersion)\n目标版本：\(result.TargetVersion)\n增量包：\n\(names)")
                default:
                    status = "未知更新状态：\(result.State)"
                }
            } catch let error as SdoError {
                CNLog.sdo.error("v3CheckUpdate 失败：\(error.message, privacy: .public)")
                notice = AppNotice("检查更新失败", error.message)
                status = "检查更新失败"
            } catch {
                notice = AppNotice("检查更新失败", error.localizedDescription)
                status = "检查更新失败"
            }
        }
    }

    func sdoV3Update() {
        guard !sdoV3Updating, !sdoV3Checking else { return }
        sdoV3Updating = true
        status = "正在增量更新游戏…"
        sdoV3ProgressText = nil
        let timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.sdoV3Updating else { return }
            DispatchQueue.main.async {
                if let p = SdoBridge.v3UpdateProgress(), p.Total > 0 {
                    let pct = Int(Double(p.Progress) / Double(p.Total) * 100)
                    let speedMB = Double(p.Speed) / 1024 / 1024
                    self.sdoV3ProgressText = "\(pct)% \(Int(speedMB))MB/s \(p.File)"
                    self.status = "正在增量更新 \(pct)%（\(p.Phase)）"
                }
            }
        }
        Task {
            defer {
                timer.invalidate()
                sdoV3Updating = false
                sdoV3ProgressText = nil
            }
            do {
                let result = try await backgroundWork { try SdoBridge.v3Update() }
                switch result.State {
                case "ok":
                    status = "增量更新完成（\(result.PackagesApplied) 个包）"
                    notice = AppNotice(
                        "更新完成",
                        "V3 增量更新已应用 \(result.PackagesApplied) 个包。\n建议运行「完整性校验」确认。")
                case "up-to-date":
                    status = "游戏已是最新"
                case "shim-missing":
                    status = "缺少 vcdiff 组件"
                    notice = AppNotice(
                        "缺少 vcdiff 组件",
                        "增量更新需要 libxivlauncher_xdelta_shim.dylib（AppSupport/XIV on Mac/lib/）。\n可改用「修复游戏文件」走全量重下。")
                default:
                    status = "更新失败：\(result.State)"
                }
            } catch let error as SdoError {
                CNLog.sdo.error("v3Update 失败：\(error.message, privacy: .public)")
                notice = AppNotice("增量更新失败", error.message)
                status = "增量更新失败"
            } catch {
                notice = AppNotice("增量更新失败", error.localizedDescription)
                status = "增量更新失败"
            }
        }
    }

    /// P4 启动游戏：用 Keychain 里的国服会话（sndaId/tgt/guid）走 TGT 实时换 ticket → wine 启动链
    /// 只读 session-current 一条 Keychain 条目，避免多条目多次授权弹窗
    func sdoStartGame() {
        guard !sdoGameRunning else { return }
        guard let session = SdoCredentials.currentSession() else {
            CNLog.sdo.error("startGame 跳过：无已保存会话")
            notice = AppNotice("无法启动游戏", "尚未登录国服或会话缺失，请先完成登录")
            return
        }
        let outcome = SdoLoginOutcome(
            State: "Ok", SndaId: session.sndaId, SessionId: "",
            QuickLoginSecret: session.quickLoginSecret, Tgt: session.tgt,
            Guid: session.guid, InputUserId: session.username)
        sdoGameRunning = true
        status = "正在启动游戏…"
        Task {
            defer { sdoGameRunning = false }
            do {
                let result = try await backgroundWork { try SdoBridge.startGame(from: outcome) }
                status = result.Pid > 0 ? "游戏运行中（PID \(result.Pid)）" : "游戏已启动"
                notice = AppNotice("游戏已启动", "进程 PID：\(result.Pid)\n如游戏窗口未出现，请查看日志排查图形栈。")
            } catch let error as SdoError {
                CNLog.sdo.error("startGame 失败（SdoError）：\(error.message, privacy: .public)")
                notice = AppNotice("启动失败", error.message)
                status = "启动失败"
            } catch {
                CNLog.sdo.error("startGame 失败：\(error.localizedDescription, privacy: .public)")
                notice = AppNotice("启动失败", error.localizedDescription)
                status = "启动失败"
            }
        }
    }

}
