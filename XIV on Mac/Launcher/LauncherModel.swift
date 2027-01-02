//
//  LauncherModel.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 29.09.26.
//

import AppKit
import Combine
import SwiftUI
import XIVLauncher

@MainActor
final class LauncherModel: ObservableObject {
    enum Phase { case preparing, ready, login, patching, repairing, playing }
    enum Sheet: String, Identifiable {
        case installer, otp, rosetta, sdoInstall
        var id: String { rawValue }
    }

    /// CN 未安装判定：game/ffxiv_dx11.exe 与 ffxivgame.ver 任一缺失即视为未安装。
    /// 后者防灰区——全量下载中断在 dx11 已下、ver 未下的时刻，只查 dx11 会误判「已安装」，
    /// 然后 V3 读不到 ver 直接报错；判未安装走安装导引，修复通道幂等，好文件自动跳过。
    /// 完整性（损坏文件）是另一层：integrityCheck/V3 修复，入口在菜单，不在启动链路。
    static func cnGameInstalled(at root: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: root.appendingPathComponent("game/ffxiv_dx11.exe").path)
            && FileManager.default.fileExists(
                atPath: root.appendingPathComponent("game/ffxivgame.ver").path)
    }

    /// CN 安装中断续跑判定：game/ 目录已有下载内容。V3 下载把完成文件原子落进 game/
    /// （取消/中断只清 tmp，完成文件保留），所以目录非空即说明安装已开始。
    /// 对齐上游「向导只出现一次」的体验：boot 补丁先落地让上游 installed 翻真，
    /// 国服 dx11/ver 落地太靠后，用本判定让中断后的重进直接续跑下载通道，不再跳向导。
    static func cnGameDirHasContent(at root: URL) -> Bool {
        let gameDir = root.appendingPathComponent("game", isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: gameDir, includingPropertiesForKeys: [.isRegularFileKey])
        else { return false }
        for case let url as URL in enumerator {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]))?
                .isRegularFile == true
            {
                return true
            }
        }
        return false
    }

    /// 国服专用：补装 SDO 登录 SDK。V3 清单只覆盖 game\，sdo/ 是官方启动器 boot 阶段
    /// 铺设的，缺了它登录直接失败（2026-12-12 全新安装实测）。经 atime+PE 导入表+
    /// 真机二分定稿：游戏只需 2 个自包含入口 DLL（仅依赖系统库），SDO 登录器 GUI 全家桶
    /// （皮肤/Duilib/网页资源等 700+ 文件）游戏根本不碰。
    /// 内容来自 CNAssets/sdo-cn.zip（官方 sdo 目录原样提取，剔除运行日志与 .DS_Store）。
    /// 幂等：入口 DLL 存在即跳过，不覆盖用户/游戏更新的文件。
    static func provisionSdoDirIfMissing() {
        let sdoDir = Settings.gamePath.appendingPathComponent("sdo")
        let marker = sdoDir.appendingPathComponent("sdologin/sdologinentry64.dll")
        if FileManager.default.fileExists(atPath: marker.path) { return }
        guard let zipURL = Bundle.main.url(
            forResource: "sdo-cn", withExtension: "zip", subdirectory: "CNAssets")
        else {
            CNLog.sdo.error("sdo 预置：bundle 里找不到 CNAssets/sdo-cn.zip")
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: Settings.gamePath, withIntermediateDirectories: true)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zipURL.path, Settings.gamePath.path]
            try p.run()
            p.waitUntilExit()
            if p.terminationStatus == 0 {
                CNLog.sdo.notice("sdo 预置：已解压 SDO 登录 SDK → \(sdoDir.path)")
            } else {
                CNLog.sdo.error("sdo 预置：ditto 解压失败 exit=\(p.terminationStatus)")
            }
        } catch {
            CNLog.sdo.error("sdo 预置失败: \(error.localizedDescription)")
        }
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
    // CN：国服登录（§6 + P8-B）。端点自动解析（不做大区 UI，§6.2）
    @Published var sdoEndpoint: SdoEndpoint?
    @Published var sdoLoginRunning = false
    @Published var sdoGameRunning = false
    @Published var sdoRepairing = false
    /// 当前修复通道是否为安装语境（SdoInstallView 交接的下载）：决定「修复/下载」文案
    @Published var sdoRepairAsInstall = false
    @Published var sdoV3Checking = false
    @Published var sdoV3Updating = false
    // P8-B：「保存登录状态」勾选；关闭时会话只留内存（本次可启动，重启后回未登录态）
    @Published var sdoKeepLogin = true
    @Published var sdoActiveSession: SdoLoginSession?
    // P8-B：登录面板国服化——会话状态与账密表单
    @Published var sdoSessionUsername: String?
    @Published var sdoAccount = ""
    @Published var sdoPassword = ""
    @Published var sdoSwitchingAccount = false
    @Published var sdoAccounts: [String] = []
    /// 已登录面板 person.2：仍持有本地会话的账号（与用户名记忆列表独立管理）
    @Published var sdoSessionAccounts: [String] = []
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
    /// 「保存登录状态」关闭时挂起的旧会话删除任务；启动按钮路径先等它完成再读钥匙串，
    /// 避免读到没删掉的旧账号（见 sdoSessionSuccess else 分支）
    private var sdoPendingSessionDelete: Task<Void, Never>?
    /// 「未注入卫月」弹窗被用户点掉后要隐藏主界面（§sdoStartGame：弹窗先行、确认后收起）
    private var hideWhenNoticeDismissedFor: UUID?
    /// 当前真实呈现在屏上的弹窗 id（SwiftUI alert 对呈现期间换内容不可靠，用 id 核对「点掉的是哪条」）
    private var presentedNoticeID: UUID?
    /// 已有弹窗在屏时跳过卫月提示先排队，等屏上的被点掉再弹
    private var pendingSkipNotice: AppNotice?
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
        // 「未注入卫月」弹窗的确认动作绑隐藏：SwiftUI alert 关闭时 binding 归 nil，在此收起主界面。
        // 三层防线（审查建议 5/6）：
        // 1) id 核对——点掉的必须是绑定隐藏的那条，无关弹窗（如「更新完成」）的关闭不消费隐藏
        // 2) 状态守卫——只有游戏确实在跑（playing 态 + 有进程监控）才隐藏；兜底失败或游戏已
        //    提前退出时点掉弹窗，藏起的会是一个没有游戏的空启动器，此时只清标记不隐藏
        // 3) 排队——屏上已有弹窗时新弹窗可能被 SwiftUI 吞掉，排队等屏上的点掉后再弹
        $notice
            .receive(on: DispatchQueue.main).sink { [weak self] value in
                guard let self else { return }
                if let notice = value {
                    self.presentedNoticeID = notice.id
                    return
                }
                let dismissed = self.presentedNoticeID
                self.presentedNoticeID = nil
                if let pending = self.pendingSkipNotice, pending.id != dismissed {
                    self.pendingSkipNotice = nil
                    self.hideWhenNoticeDismissedFor = pending.id
                    self.notice = pending
                    return
                }
                defer { self.hideWhenNoticeDismissedFor = nil }
                guard dismissed == self.hideWhenNoticeDismissedFor,
                    self.phase == .playing, self.runningGames > 0
                else { return }
                NSApp.hide(nil)
            }.store(in: &observers)
    }

    func start(migrated: Bool) async {
        guard !started else { return }
        started = true
        self.migrated = migrated
        Task { await refreshNews() }
        fetchSdoEndpoint()
        status = String(localized: "Loading saved accounts…")
        // CN：启动不再读 SE 国际服钥匙串（Settings.credentials / LoginCredentials.accounts），
        // 消除 Debug 重签名后的钥匙串授权弹窗；国际服登录 UI 已移除，这些值不再被消费
        let saved = try? await backgroundWork {
            (SdoCredentials.currentSession()?.username,
             SdoCredentials.rememberedAccount())
        }
        username = ""
        password = ""
        accounts = []
        sdoSessionUsername = saved?.0
        sdoAccount = saved?.1 ?? ""
        sdoPassword = ""
        sdoAccounts = (try? await backgroundWork { SdoCredentials.knownAccounts() }) ?? []
        sdoSessionAccounts =
            (try? await backgroundWork { SdoCredentials.sessionAccounts() }) ?? []
        // 复查第4轮 L6：删除生产启动链上的 purgeDemoSessions 演示清理与重复读取——
        // -demoMultiAccount 是开发期演示入口，正式包不存在注入源，无需每次启动扫描清理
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
        // CN：国际服自动登录已禁用——AutoLogin 残留值不再触发 SE 登录链（国服走 sdoLogin）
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

    func configureOTP(force: Bool = false) {
        let account = automaticOTP && !username.isEmpty ? username : nil
        guard force || account != otpUsername else { return }
        otp?.stop()
        otp = nil
        otpUsername = account
        oneTimePassword = ""
        if let account { otp = OTP(username: account) }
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
        // 国服口径优先：含 game/ 子目录即有效（国服没有 boot/，国际服判定会对国服目录误报）；
        // 国际服判定保留兜底（用户确有国际服安装时也静默通过）；两个都不满足才弹确认框
        if InstallerView.isValidCnGameDirectory(gamePath: url.path)
            || InstallerView.isValidGameDirectory(gamePath: url.path) {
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

    /// CN：卫月中文字体资产自愈。dalamudAssets/local/ 存放 MissingFontTips/NotoSansScMedium
    /// （国服汉化字体，P3），曾被 AssetManager.CleanUpOld 误清（已在 C# 侧豁免 local），
    /// 这里在启动游戏前兜底：缺失就从 bundle 内置副本（CNAssets）或版本资产目录补回
    static func healDalamudFontAssets() {
        let fm = FileManager.default
        let assetsDir = Util.applicationSupport.appendingPathComponent(
            "dalamudAssets", isDirectory: true)
        let localDir = assetsDir.appendingPathComponent("local", isDirectory: true)
        do {
            try fm.createDirectory(at: localDir, withIntermediateDirectories: true)
        } catch {
            CNLog.sdo.error("dalamudAssets/local 创建失败：\(error.localizedDescription, privacy: .public)")
            return
        }
        var sources: [URL] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent(
            "CNAssets", isDirectory: true),
            fm.fileExists(atPath: bundled.path)
        {
            sources.append(bundled)
        }
        // 版本资产目录（如 452）里通常有完好副本，作兜底源
        if let entries = try? fm.contentsOfDirectory(atPath: assetsDir.path) {
            sources += entries
                .filter { $0 != "local" && $0 != "dev" }
                .map { assetsDir.appendingPathComponent($0, isDirectory: true) }
        }
        for name in ["MissingFontTips", "NotoSansScMedium"] {
            let dst = localDir.appendingPathComponent(name)
            guard !fm.fileExists(atPath: dst.path) else { continue }
            for src in sources
            where fm.fileExists(atPath: src.appendingPathComponent(name).path) {
                do {
                    try fm.copyItem(at: src.appendingPathComponent(name), to: dst)
                    CNLog.sdo.notice("dalamudAssets/local 缺失已自愈：\(name, privacy: .public)")
                } catch {
                    CNLog.sdo.error(
                        "字体资产自愈失败 \(name, privacy: .public)：\(error.localizedDescription, privacy: .public)")
                }
                break
            }
        }
    }

    /// 三条登录路径（账密/扫码/一键登录）统一成功处理：账号名进 UserDefaults、会话进 Keychain、关 sheet、notice
    /// 「保存登录状态」关闭时只留内存会话（本次可启动游戏，重启后回未登录态）
    func sdoSessionSuccess(_ outcome: SdoLoginOutcome) {
        // 后端非成功态（NoService/NoTerms/NoLogin/NeedsPatch*）时 OAuthLogin 为 null，
        // 所有字段是空串但 JSON 形状合法，不校验就会把空会话当登录成功写进钥匙串
        guard outcome.State.caseInsensitiveCompare("Ok") == .orderedSame,
            !outcome.SndaId.isEmpty, !outcome.Tgt.isEmpty
        else {
            CNLog.sdo.error(
                "login 结果不可用：State=\(outcome.State, privacy: .public)")
            notice = AppNotice(
                "国服登录失败", "登录未完成（状态：\(outcome.State)），请重试")
            status = "国服登录失败"
            return
        }
        let account = outcome.InputUserId.isEmpty ? outcome.SndaId : outcome.InputUserId
        let session = SdoLoginSession(
            username: account, sndaId: outcome.SndaId, tgt: outcome.Tgt,
            quickLoginSecret: outcome.QuickLoginSecret, guid: outcome.Guid)
        // 内存会话兜底：无论「保存登录状态」开与关都更新。写盘失败或后续启动链授权被拒时，
        // 按钮启动回落到它，而不是残留的更早账号
        sdoActiveSession = session
        if sdoKeepLogin {
            // 账号名/会话写盘挪出主线程（授权弹窗挂在后台事务里时不冻结 UI）；
            // 写盘失败要让用户知道：勾了「保存登录状态」却没存上，重启后需重新登录。
            // 保存与列表刷新放在同一事务之后：sessionAccounts 才能看到刚保存的账号
            Task { @MainActor in
                let result = try? await backgroundWork {
                    SdoCredentials.save(account: account)
                    let saved = SdoCredentials.saveSession(session)
                    SdoCredentials.recordAccount(account)
                    return (saved, SdoCredentials.knownAccounts(), SdoCredentials.sessionAccounts())
                }
                guard let (saved, accounts, sessionAccounts) = result else {
                    notice = AppNotice(
                        "会话保存失败",
                        "登录状态未能写入钥匙串（可能被锁或授权被拒），本次仍可启动游戏，重启后需重新登录")
                    return
                }
                sdoAccounts = accounts
                sdoSessionAccounts = sessionAccounts
                if !saved {
                    notice = AppNotice(
                        "会话保存失败",
                        "登录状态未能写入钥匙串（可能被锁或授权被拒），本次仍可启动游戏，重启后需重新登录")
                }
            }
        } else {
            // 钥匙串里可能还留着上次保存的会话；不清掉的话重启后会回到旧账号。
            // 删除任务挂到 sdoPendingSessionDelete，启动按钮路径会先等它完成再读钥匙串；
            // 本次启动用 prefetchedSession（内存里刚拿到的会话），与这次后台删除无顺序依赖
            sdoPendingSessionDelete = Task { @MainActor in
                let cleared =
                    (try? await backgroundWork { SdoCredentials.deleteCurrentSession() }) ?? false
                if !cleared {
                    // 用户明确关了「保存登录状态」，清不掉等于没兑现，必须让他知道
                    notice = AppNotice(
                        "旧登录状态清除失败",
                        "已保存的旧会话未能从钥匙串清除（可能被锁或授权被拒），重启后仍会保持上次登录")
                    CNLog.sdo.error("deleteCurrentSession 失败：旧会话未清掉，重启后会回到旧账号")
                }
            }
        }
        status = "国服登录成功"
        CNLog.sdo.notice(
            "login 成功：State=\(outcome.State, privacy: .public) sndaId=\(outcome.SndaId, privacy: .public) keepLogin=\(self.sdoKeepLogin)")
        sheet = nil
        sdoSessionUsername = account
        sdoAccount = account
        sdoSwitchingAccount = false
        // 游戏运行中重新登录（面板仍可达）不能把 .playing 打回 .ready：
        // 否则启动按钮恢复可用，会二次拉起游戏实例
        phase = runningGames > 0 ? .playing : .ready
        // 登录成功不弹通知，直接走「启动游戏」一条链（查增量 → 更新 → 启动）
        sdoStartGame(prefetchedSession: session)
    }

    /// CN：删除登录状态（sdo-session 内该账号的会话，用户名记忆保留）；删的是当前登录账号时，
    /// 还有其他会话账号就自动切过去（留在登录态），一个都不剩才退回未登录态
    func sdoDeleteAccountSession(_ username: String) {
        Task { @MainActor in
            // 钥匙串读写挪出主线程（授权弹窗期间不冻结 UI）
            let result =
                (try? await backgroundWork { SdoCredentials.removeSession(username: username) })
                ?? (wasCurrent: false, saved: false)
            if !result.saved {
                // 读/写失败时不再刷新列表：sessionAccounts 读失败会返回空，别把面板清掉
                status = "删除登录状态失败（钥匙串被锁或授权被拒），请重试"
                CNLog.sdo.error("removeSession 失败：\(username, privacy: .public)")
                return
            }
            sdoSessionAccounts =
                (try? await backgroundWork { SdoCredentials.sessionAccounts() }) ?? []
            // 钥匙串 current 不是它（keepLogin=false 或保存失败等场景），但内存/展示是它：
            // 同样要清掉，否则「已删除」的账号还能从内存兜底启动、面板也还显示已登录
            let memoryOrDisplayHit =
                result.wasCurrent
                || sdoActiveSession?.username == username
                || sdoSessionUsername == username
            if memoryOrDisplayHit {
                // 先清掉内存会话与展示名（用户名记忆保留），面板回未登录态：
                // 激活失败时若保留已删除账号的展示名，会形成「显示已登录却启动不了」的死路
                sdoSessionUsername = nil
                sdoActiveSession = nil
                // 只有钥匙串里删的确实是当前账号（wasCurrent）且还有其它会话才自动切换；
                // 内存/展示命中但钥匙串删的不是当前（keepLogin=false 等）不代切，重新登录即可
                if result.wasCurrent, let next = sdoSessionAccounts.first {
                    let session =
                        (try? await backgroundWork {
                            SdoCredentials.activateSession(username: next)
                        }) ?? nil
                    if let session {
                        sdoSessionUsername = session.username
                        sdoAccount = session.username
                        sdoActiveSession = session
                        status = "已删除 \(username) 的登录状态，已切换到 \(session.username)"
                    } else {
                        status =
                            "已删除 \(username) 的登录状态；自动切换到 \(next) 失败（钥匙串被锁或授权被拒），重新登录即可恢复"
                    }
                } else {
                    status = "已删除 \(username) 的登录状态"
                }
            } else {
                status = "已删除账号 \(username) 的登录状态"
            }
            CNLog.sdo.notice(
                "deleteSession：\(username, privacy: .public) current=\(result.wasCurrent)")
        }
    }

    /// CN：删除用户名记忆（记名，不存密码），不影响登录会话；
    /// 删的是输入框当前记忆账号时回落到缺省（空），不留已删除的名字
    func sdoDeleteRememberedAccount(_ username: String) {
        Task { @MainActor in
            try? await backgroundWork { SdoCredentials.removeRememberedAccount(username) }
            sdoAccounts = (try? await backgroundWork { SdoCredentials.knownAccounts() }) ?? []
            if username == sdoAccount {
                sdoAccount = ""
            }
            status = "已删除用户名：\(username)"
            CNLog.sdo.notice(
                "deleteRememberedAccount：\(username, privacy: .public)")
        }
    }

    /// P8-B：激活另一已登录账号（把该账号会话写回 current）
    func sdoActivateAccount(_ username: String) {
        Task {
            let session =
                (try? await backgroundWork {
                    SdoCredentials.activateSession(username: username)
                }) ?? nil
            guard let session else {
                // 读/写失败不能静默：用户点了切换却毫无反应会当成 bug
                status = "切换账号失败（钥匙串被锁或授权被拒），请重试"
                CNLog.sdo.error("activateSession 失败：\(username, privacy: .public)")
                return
            }
            sdoSessionUsername = session.username
            sdoAccount = session.username
            // 内存兜底同步：否则切换后钥匙串读失败时回落到切换前的旧账号
            sdoActiveSession = session
            status = "已切换账号：\(session.username)"
        }
    }

    /// P8-B：登录面板「登录」主按钮的可用性
    var sdoCanLoginFromPanel: Bool {
        !sdoLoginRunning
            && !sdoAccount.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !sdoPassword.isEmpty
    }

    /// P8-B：登录面板「登录」主按钮动作（国服账密，无独立 OTP 栏，动态因子按需弹出）
    func sdoLoginFromPanel() {
        sdoLogin(account: sdoAccount, password: sdoPassword)
    }

    /// 账密登录：成功则会话进 Keychain（自家 service 的 sdo-session 条目），错误走中文 notice。
    /// 登录期间 phase = .login（与 xom 国际服主按钮一致：面板出转圈，成功/失败回 ready）。
    /// 复查第4轮 L4：otp 参数删除——全仓唯一调用点传 nil，动态密码走密码框；
    /// 后端 SdoExports 的 otp 形参保留占位（ABI 不动），见其注释
    func sdoLogin(account: String, password: String) {
        guard !sdoLoginRunning else { return }
        let trimmed = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !password.isEmpty else { return }
        sdoLoginRunning = true
        phase = .login
        status = "正在登录盛趣通行证…"
        Task {
            defer {
                sdoLoginRunning = false
                // 复查第4轮 L3：登录成功会同步进入 sdoStartGame（sdoGameRunning=true、
                // phase=.login），那是启动链自己的相位，不能在这里复位——否则更新检查的
                // 数秒内面板闪回「已登录 + 启动按钮禁用」。只有登录失败（仍是登录相位、
                // 未进启动链）才复位
                if phase == .login && !sdoGameRunning { phase = .ready }
            }
            do {
                let outcome = try await backgroundWork {
                    try SdoBridge.login(account: trimmed, password: password)
                }
                sdoSessionSuccess(outcome)
            } catch let error as SdoError {
                CNLog.sdo.error("login 失败（SdoError）：\(error.message, privacy: .public)")
                notice = AppNotice("国服登录失败", error.message)
                status = "国服登录失败"
            } catch {
                CNLog.sdo.error("login 失败（\(String(describing: type(of: error)), privacy: .public))：\(error.localizedDescription, privacy: .public)")
                notice = AppNotice("国服登录失败", error.localizedDescription)
                status = "国服登录失败"
            }
        }
    }

    /// P2-9：取消菜单「修复游戏文件」（repairFiles 会以 State="cancelled" 快速返回，已下载的 tmp 被清理）
    func cancelSdoRepair() {
        guard sdoRepairing else { return }
        CNLog.sdo.notice("用户取消修复游戏文件")
        status = sdoRepairAsInstall ? "正在取消下载…" : "正在取消修复…"
        try? SdoBridge.repairCancel()
    }

    /// P5 修复工具（V3 按清单修复）：校验 → mismatch 文件签名下载 → MD5 校验 → 原子替换。
    /// 触发位置与 xom 原版一致：菜单栏「修复游戏文件」（校验+重下一体，原版无独立完整性校验入口）。
    /// 修复期间 phase = .repairing，进度轮询（250ms，同上游模式）灌入原版 RepairProgressView。
    /// asInstall：全新安装导引交接来的下载（SdoInstallView 只做预检+收集，下载在主面板进行，
    /// 下载期间用户可浏览新闻/横幅——对齐上游「sheet 收集、进度在主面板」的交互），
    /// 状态/通知文案换成安装语境，通道本身与修复完全一致（幂等可续跑）。
    func sdoRepairGame(asInstall: Bool = false) {
        // sdoCheckingIntegrity 已删（复查第4轮 L7）：全仓无写入点恒 false 的死状态。
        // 游戏运行中/有运行中的实例时拒绝：修复会重下并替换正在被游戏读取的 game/ 文件
        guard !sdoRepairing, runningGames == 0, phase != .playing else { return }
        sdoRepairing = true
        sdoRepairAsInstall = asInstall
        phase = .repairing
        status = "正在校验游戏文件完整性…"
        let polling = Task { [weak self] in
            // 速度采样：同 SdoInstallView 下载区——瞬时速率 EMA（α=0.25）平滑，时间常数约 1s，
            // 改限速后新速率也 ~1s 内跟上；ETA 分钟粒度防跳动
            var lastSample: (bytes: Int64, time: Date)?
            var emaSpeed: Double = 0
            var speedPerSec: Int64 = 0
            while !Task.isCancelled {
                guard let self else { break }
                // 每个轮询周期同步一次限速设置（修复中改设置约 250ms 内生效）
                SdoBridge.setDownloadSpeedLimit()
                if let p = SdoBridge.repairProgress(), p.Total > 0 {
                    let fraction = min(1, max(0, Double(p.Done) / Double(p.Total)))
                    // 2026-12-19：修复预检改为全量 MD5（完整性优先），校验阶段单独成相位显示，
                    // 否则分钟到几十分钟的静默期会让用户以为卡死
                    let verifying = p.Phase == "verify"
                    let downloadVerb = asInstall ? "正在下载游戏文件" : "正在修复游戏文件"
                    var text =
                        verifying
                        ? "正在校验游戏文件完整性 \(Int(fraction * 100))%（\(ByteCountFormatter.string(fromByteCount: p.Done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file))）"
                        : "\(downloadVerb) \(Int(fraction * 100))%（\(ByteCountFormatter.string(fromByteCount: p.Done, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file))）"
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
                        text += "，\(ByteCountFormatter.string(fromByteCount: speedPerSec, countStyle: .file))/秒"
                        let remaining = max(0, p.Total - p.Done)
                        let minutes = Int((Double(remaining) / Double(speedPerSec) / 60).rounded())
                        if minutes >= 60 {
                            let h = minutes / 60, m = minutes % 60
                            text += m > 0 ? "，约 \(h) 小时 \(m) 分钟" : "，约 \(h) 小时"
                        } else if minutes >= 1 {
                            text += "，约 \(minutes) 分钟"
                        } else {
                            text += "，不足 1 分钟"
                        }
                    }
                    await MainActor.run {
                        // Slots 两阶段同构：校验（≤4 槽）与下载（8-16 槽）都带每文件字节进度；
                        // 只显示活跃中的（Done<Total），完成的由下一个文件立即接管
                        let slotItems = (p.Slots ?? []).enumerated()
                            .filter { $1.Total > 0 && $1.Done < $1.Total }
                            .map { idx, s in
                                RepairSlot(
                                    id: idx, name: s.File,
                                    fraction: min(1, max(0, Double(s.Done) / Double(s.Total))))
                            }
                        self.repairer.cnSet(status: text, file: "", progress: fraction, slots: slotItems)
                        self.status = text
                    }
                }
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { break }
            }
        }
        Task {
            defer {
                polling.cancel()
                sdoRepairing = false
                phase = .ready
            }
            do {
                let result = try await backgroundWork { try SdoBridge.repairFiles() }
                switch result.State {
                case "ok":
                    status = asInstall
                        ? "游戏安装完成（下载 \(result.Repaired) 个文件）"
                        : "修复完成（\(result.Repaired) 个文件）"
                    notice = AppNotice(
                        asInstall ? "安装完成" : "修复完成",
                        asInstall
                            ? "已按官方清单下载 \(result.Repaired) 个文件（\(ByteCountFormatter.string(fromByteCount: result.TotalBytes, countStyle: .file))），可点击「启动游戏」进入游戏。"
                            : "已按官方清单重下并替换 \(result.Repaired) 个文件（\(ByteCountFormatter.string(fromByteCount: result.TotalBytes, countStyle: .file))）。")
                case "partial":
                    status = asInstall
                        ? "部分文件下载失败（\(result.Repaired) 成功 / \(result.Failed) 失败）"
                        : "部分修复（\(result.Repaired) 成功 / \(result.Failed) 失败）"
                    notice = AppNotice(
                        asInstall ? "部分文件下载失败" : "部分文件修复失败",
                        asInstall
                            ? "\(result.Repaired) 个文件已下载，\(result.Failed) 个失败。重新点击「启动游戏」打开安装导引可继续（已下载文件自动跳过）。"
                            : "\(result.Repaired) 个文件已修复，\(result.Failed) 个失败。\n失败文件清单见日志，可重试（修复是幂等的）。")
                case "cancelled":
                    // P2-9：用户取消；已完成的替换保留，修复幂等可重跑
                    status = asInstall ? "安装已取消" : "修复已取消"
                    if asInstall {
                        notice = AppNotice(
                            "安装已取消",
                            "\(result.Repaired) 个文件已保留。重新点击「启动游戏」打开安装导引即可继续下载（已下载文件自动跳过）。")
                    }
                case "disk-full":
                    status = "磁盘空间不足"
                    notice = AppNotice(
                        "磁盘空间不足",
                        "\(asInstall ? "安装" : "修复")需要约 \(ByteCountFormatter.string(fromByteCount: result.TotalBytes, countStyle: .file)) 加 1 GB 余量，请清理空间后重试。")
                default:
                    status = asInstall ? "安装失败" : "修复失败"
                    notice = AppNotice(
                        asInstall ? "安装失败" : "修复失败",
                        "所有文件下载或校验失败，详见日志。\(asInstall ? "重新点击「启动游戏」可重试。" : "可稍后重试。")")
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

    /// V3 增量更新核心（阻塞式）：返回结果状态（ok / up-to-date / shim-missing / 其他 / error）。
    /// 错误内部消化为 notice + "error"，供启动链判断是否继续启动。
    /// 进度轮询（250ms，同上游 RepairController 模式）灌入原版 PatchProgressView。
    /// P0-2：取消增量更新（UI 入口）。粒度=停止派发新任务并中断下载，当前合并中的文件完成后停
    /// （shim 无取消接口）；已完成的包保留在 patchstore，重新点击更新可续跑。
    func cancelSdoV3Update() {
        guard sdoV3Updating else { return }
        CNLog.sdo.notice("用户取消 V3 增量更新")
        status = "正在取消更新…"
        try? SdoBridge.v3UpdateCancel()
    }

    private func sdoV3UpdateRun() async -> String {
        sdoV3Updating = true
        status = "正在更新游戏…"
        let polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { break }
                // 每个轮询周期同步一次限速设置（更新中改设置约 250ms 内生效），与修复路径一致
                SdoBridge.setDownloadSpeedLimit()
                if let p = SdoBridge.v3UpdateProgress(), p.Total > 0 {
                    if p.IsByteProgress ?? true {
                        // 下载阶段：字节进度驱动 Downloading 区（速度为后端窗口瞬时速度）
                        let fraction = min(1, max(0, Double(p.Progress) / Double(p.Total)))
                        let transfer =
                            "\(ByteCountFormatter.string(fromByteCount: p.Progress, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: p.Total, countStyle: .file)) · \(ByteCountFormatter.string(fromByteCount: p.Speed, countStyle: .file))/s"
                        await MainActor.run {
                            self.patcher.cnSet(
                                file: p.File, fraction: fraction, transfer: transfer,
                                installName: "")
                            self.status = "\(p.Phase) \(Int(fraction * 100))%"
                        }
                    } else {
                        // 应用阶段：差分文件数驱动 Installing 区，下载区保留完成态
                        let applied = min(Int(p.Progress), Int(p.Total))
                        await MainActor.run {
                            self.patcher.cnApply(
                                applied: applied, total: Int(p.Total), file: p.File)
                            self.status = "正在安装更新文件 \(applied) / \(Int(p.Total))"
                        }
                    }
                }
                do { try await Task.sleep(nanoseconds: 250_000_000) } catch { break }
            }
        }
        defer {
            polling.cancel()
            sdoV3Updating = false
        }
        do {
            let result = try await backgroundWork { try SdoBridge.v3Update() }
            switch result.State {
            case "ok":
                await MainActor.run { patcher.cnFinish() }
                status = "增量更新完成（\(result.PackagesApplied) 个包）"
                notice = AppNotice(
                    "更新完成",
                    "V3 增量更新已应用 \(result.PackagesApplied) 个包。")
            case "cancelled":
                // P0-2：用户取消。已完成的包保留在 patchstore（.done 标记），重跑不重下不重复合并
                await MainActor.run { patcher.cnFinish() }
                status = "更新已中断，可重新点击更新继续"
            case "incomplete":
                // 复查 P0-1 / 第3轮 P1-4：后端版本未推进到目标（文件可能是混合版本），不报成功。
                // patchstore 保留（含 .done 标记），重新更新可续跑补齐
                await MainActor.run { patcher.cnFinish() }
                status = "更新未完成，可重新点击更新继续"
                notice = AppNotice(
                    "更新未完成",
                    "部分更新包没有应用完成，游戏文件可能不是完整的新版本。已下载的更新包已保留，重新点击更新会从断点继续。")
            case "disk-full":
                status = "磁盘空间不足"
                notice = AppNotice(
                    "磁盘空间不足",
                    "增量更新需要至少约 10 GB 可用空间（含兜底全量下载余量），请清理后重试。")
            case "up-to-date":
                status = "游戏已是最新"
            case "shim-missing":
                status = "缺少 vcdiff 组件"
                notice = AppNotice(
                    "缺少 vcdiff 组件",
                    "增量更新组件 libxivlauncher_xdelta_shim.dylib 缺失（正常随 app 包自带，也可手动放到 AppSupport/XIV on Mac CN/lib/）。\n可改用菜单栏「修复游戏文件」走全量重下。")
            default:
                status = "更新失败：\(result.State)"
            }
            return result.State
        } catch let error as SdoError {
            CNLog.sdo.error("v3Update 失败：\(error.message, privacy: .public)")
            notice = AppNotice("增量更新失败", error.message)
            status = "增量更新失败"
            return "error"
        } catch {
            notice = AppNotice("增量更新失败", error.localizedDescription)
            status = "增量更新失败"
            return "error"
        }
    }

    /// P4 启动游戏：用 Keychain 里的国服会话（sndaId/tgt/guid）走 TGT 实时换 ticket → wine 启动链
    /// 只读 Keychain 里唯一的 sdo-session 条目（全部账号会话合并在一条里），更新后授权弹窗恒定一次
    /// 更新触发与 xom 原版 login() 一致：主按钮一条链——先查增量（对应原版 pendingPatches 检查），
    /// 有更新先装（phase=.login 忙碌页 + 状态栏进度），装完/最新才启动；检查或更新失败中止启动。
    func sdoStartGame(prefetchedSession: SdoLoginSession? = nil) {
        guard !sdoGameRunning, !sdoV3Checking, !sdoV3Updating, !sdoRepairing,
            runningGames == 0, phase != .playing
        else { return }
        // 同步占位防双击：钥匙串读取挪到后台后，读取期间主线程不再天然互斥
        sdoGameRunning = true
        Task { @MainActor in
            var launched = false
            defer {
                sdoGameRunning = false
                // 启动成功后保持 .playing（手柄图标），由 sdoMonitor 在游戏退出后回 .ready；
                // 修复进行中（含续跑分支交接给修复链）相位归修复链收尾，这里不动
                if !launched && !sdoRepairing { phase = .ready }
            }
            // 先占忙碌态：钥匙串授权弹窗挂在后台事务里时，主界面不能停留在可交互的已登录视图
            // （否则窗口期内还能点「登录其他账号/删除登录状态」，与挂起的启动链竞态）
            phase = .login
            status = "正在读取登录状态…"
            // 「保存登录状态」关闭时的旧会话删除可能还没跑完，先等它再读钥匙串
            if prefetchedSession == nil {
                await sdoPendingSessionDelete?.value
                sdoPendingSessionDelete = nil
            }
            // 钥匙串读取挪出主线程（授权弹窗挂在后台事务里时不冻结 UI）；
            // 有 prefetchedSession（登录链刚拿到的会话）就不必再排队读一次
            let stored: SdoLoginSession? =
                prefetchedSession == nil
                ? (try? await backgroundWork { SdoCredentials.currentSession() }) ?? nil
                : nil
            // 最长的等待（授权弹窗）在上面两段：等待期间用户可能从菜单发起「修复游戏文件」，
            // 与启动并发写同一 game/ 目录会互相踩；修复已在跑就让启动让路
            //（此时 phase 已是 .repairing，defer 不回 ready，相位归修复链收尾）
            guard !sdoRepairing else {
                status = "游戏文件修复中，请稍后再启动"
                return
            }
            // 会话优先级：登录链刚拿到的 > 其余按「保存登录状态」分——
            // 开：钥匙串 current > 内存兜底；关：内存会话（本次登录，即用户意图）>
            // 钥匙串 current（清除失败时可能还是旧账号）
            let session =
                prefetchedSession
                ?? (sdoKeepLogin ? (stored ?? sdoActiveSession) : (sdoActiveSession ?? stored))
            guard let session else {
                CNLog.sdo.error("startGame 跳过：无已保存会话")
                notice = AppNotice(
                    "无法启动游戏",
                    "尚未登录国服或会话缺失（钥匙串被锁或授权被拒时也会这样），请先完成登录")
                status = "尚未登录国服"
                return
            }
            let outcome = SdoLoginOutcome(
                State: "Ok", SndaId: session.sndaId, SessionId: "",
                QuickLoginSecret: session.quickLoginSecret, Tgt: session.tgt,
                Guid: session.guid, InputUserId: session.username)
            // 全新安装导引：判定为未安装时弹国服安装向导（SdoInstallView，
            // V3 全量下载），对齐上游 login() 的 FFXIVLoginError.noInstall → InstallerView。
            // 但 game/ 目录已有下载内容（安装中断/取消过）时跳过向导直接续跑下载通道——
            // 对齐上游「向导只出现一次」：中断恢复走修复通道（幂等，已下好文件自动跳过），
            // 只有真正空目录才需要向导收集卫月选择与目标位置
            if !Self.cnGameInstalled(at: Settings.gamePath) {
                if Self.cnGameDirHasContent(at: Settings.gamePath) {
                    CNLog.sdo.notice(
                        "startGame → 未安装但 game/ 已有下载内容，跳过安装导引直接续跑下载")
                    sheet = nil
                    sdoRepairGame(asInstall: true)
                    return
                }
                CNLog.sdo.notice("startGame → 未安装游戏，弹出全新安装导引")
                status = "待完成国服客户端安装"
                sheet = .sdoInstall
                return
            }
            // 国服专用：SDO 登录 SDK（sdo/，缺失登录直接失败）与 FFXIV.cfg（全新安装
            // 首启无 cfg 会卡死在角色加载前）都在启动前幂等预置
            Self.provisionSdoDirIfMissing()
            FFXIVApp.provisionCnCfgIfMissing()
            phase = .login
            status = "正在检查游戏更新…"
            do {
                // 注入卫月前兜底恢复中文字体资产（CleanUpOld 已在 C# 侧豁免 local，双保险）
                Self.healDalamudFontAssets()
                let check = try await backgroundWork { try SdoBridge.v3CheckUpdate() }
                if check.State == "needs-update" {
                    // 有增量 → 原版 patching 视图（PatchProgressView），装完才启动
                    await MainActor.run {
                        patcher.cnBegin(packageCount: check.Packages?.count ?? 0)
                    }
                    phase = .patching
                    let state = await sdoV3UpdateRun()
                    guard state == "ok" || state == "up-to-date" else { return }
                }
                phase = .login
                status = "正在启动游戏…"
                // trySdoStartGame 阻塞期间轮询启动进度透传到状态栏（卫月更新重试等阶段原先只进日志，
                // 2026-12-27 卡「正在启动游戏」2 分半用户无感知）。轮询导出只读 volatile 快照，开销可忽略；
                // startGame 返回（含抛错离开 do 块）即经 defer 取消
                let progressTask = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        guard let p = try? SdoBridge.launchProgress() else { continue }
                        // 取消复检：defer 的 cancel 是异步的，取消瞬间可能已拿到旧快照——
                        // 不复检会把迟到文案盖到 catch 的「启动失败」或成功态之上
                        if !Task.isCancelled, let text = Self.launchStatusText(p) { status = text }
                    }
                }
                defer { progressTask.cancel() }
                let result = try await backgroundWork { try SdoBridge.startGame(from: outcome) }
                // 卫月被跳过（超时/更新失败回退直启）时给确定性提示：C# 置完 SkipReason 立刻改
                // Phase，0.5s 轮询基本撞不上，不能只靠轮询文案
                let dalamudSkipped: Bool
                let skipBody: String?
                if let skip = (try? SdoBridge.launchProgress())?.SkipReason, !skip.isEmpty {
                    dalamudSkipped = true
                    switch skip {
                    case "timeout":
                        skipBody = "卫月更新超时，本次已直接启动游戏。"
                    case "outdated":
                        // 版本未适配：明确告知且无需手动关卫月，适配后自动恢复
                        skipBody = "卫月暂不支持当前游戏版本，本次已直接启动游戏；卫月适配后将自动恢复注入。"
                    case "inject-failed":
                        skipBody = "卫月注入失败，本次已直接启动游戏。"
                    default:
                        skipBody = "卫月更新失败，本次已直接启动游戏。"
                    }
                } else {
                    dalamudSkipped = false
                    skipBody = nil
                }
                // 跳过卫月先弹窗（游戏此时已在后台运行）：主界面不立即隐藏，用户点掉弹窗后由
                // hideWhenNoticeDismissedFor 观察者收起（§init）。不能用 NSAlert.runModal 阻塞
                // （用户不要模态），SwiftUI alert 直接赋值即可；屏上已有弹窗时排队不覆盖
                if let skipBody {
                    let skipNotice = AppNotice("未注入卫月", skipBody)
                    if notice == nil {
                        hideWhenNoticeDismissedFor = skipNotice.id
                        notice = skipNotice
                    } else {
                        pendingSkipNotice = skipNotice
                    }
                }
                // 启动成功只更新状态栏（用户反馈：成功弹窗多余）；异常路径才弹通知
                // C# 侧等不到游戏窗口时返回 0：进程可能还在起。原先这里直接 return，状态栏写
                // 「游戏已启动」却不计数不监控——游戏真在跑时两个退出相关设置和状态栏都会失灵
                let launchedPid = result.Pid > 0 ? Int32(clamping: result.Pid) : nil
                let fallbackPids = launchedPid == nil ? await waitForGamePids() : []
                guard launchedPid != nil || !fallbackPids.isEmpty else {
                    status = "游戏已启动"
                    return
                }
                // 与上游对齐：进入 playing 态（标题行手柄图标），并监听游戏进程退出
                launched = true
                status = dalamudSkipped ? "游戏运行中（未注入卫月）" : "游戏运行中"
                phase = .playing
                // 与上游 LauncherModel 启动路径对齐：游戏拉起成功后隐藏启动器
                // （退出侧 gameExited 的 NSApp.unhide 依赖这一半，之前只对齐了一半）。
                // 跳过卫月路径不在此隐藏——等用户点掉「未注入卫月」弹窗再收起
                if !dalamudSkipped { NSApp.hide(nil) }
                if let launchedPid {
                    runningGames += 1
                    // 记录启动时刻：正常关闭在 wine 下也常返回非零退出码（上游 xom 同款现象），
                    // 「启动失败」弹窗只对短暂会话有意义，长会话非零退出不该打扰用户
                    let launchedAt = Date()
                    Task { await sdoMonitor(pid: launchedPid, waitsForExitCode: true, launchedAt: launchedAt) }
                }
                for pid in fallbackPids {
                    runningGames += 1
                    Task { await sdoMonitor(pid: pid, waitsForExitCode: false, launchedAt: Date()) }
                }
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

    /// trySdoLaunchProgress 快照 → 状态栏文案；nil = 不变更（保持上一条）
    private static func launchStatusText(_ p: SdoLaunchProgressOutcome) -> String? {
        // 跳过卫月（超时/更新失败）时 C# 置完 SkipReason 立刻把 Phase 改成 launch-plain，
        // 判断必须放在阶段分支之前；Phase=done（startGame 返回前已置位）之后返回 nil，
        // 避免取消竞态把旧文案写到最终状态之后
        if let skip = p.SkipReason, !skip.isEmpty, p.Phase != "done" {
            switch skip {
            case "timeout":
                return "卫月更新超时，本次不注入卫月"
            case "outdated":
                return "卫月暂不支持当前游戏版本，本次不注入卫月"
            case "inject-failed":
                return "卫月注入失败，本次不注入卫月"
            default:
                return "卫月更新失败，本次不注入卫月"
            }
        }
        switch p.Phase {
        case "session", "endpoint":
            return "正在连接国服服务器…"
        case "dalamud-wait":
            if p.Retry > 0 { return "正在更新卫月（重试 \(p.Retry)/\(p.MaxTries)）…" }
            return "正在准备卫月…"
        case "inject":
            return "正在注入卫月…"
        case "launch-plain":
            return "正在启动游戏…"
        default:
            return nil
        }
    }

    /// C# 侧没拿到 PID 时的兜底：按进程名找 ffxiv_dx11.exe
    /// Wine.pidsOf 给的是 Wine 内部 PID，必须换算成 Unix PID 才能 kill（换算失败返回 0，滤掉）
    private func waitForGamePids(timeout: TimeInterval = 30) async -> [Int32] {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let winePids =
                try? await backgroundWork { Wine.pidsOf(processName: "ffxiv_dx11.exe") }
            let pids = (winePids ?? []).map { Wine.convertToUnixPidFrom(winePid: $0) }
                .filter { $0 > 0 }
            if !pids.isEmpty { return pids }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        return []
    }

    /// CN：等游戏进程退出（对应上游 monitor(process)）
    /// 注意铁律①：wine 主进程存活不代表游戏活着，这里只负责收状态，不判崩溃
    private func sdoMonitor(pid: Int32, waitsForExitCode: Bool, launchedAt: Date) async {
        var exitCode: Int32?
        if waitsForExitCode {
            // getExitCode 内部是 Process.WaitForExit：阻塞到进程退出并回收子进程，所以必须趁进程还在时调用
            // （进程没了再调只会拿到 -42069/-69 哨兵值）。它同时解决了 kill(pid,0) 轮询的盲区：
            // 没人 waitpid 的子进程退出后仍是僵尸，kill 一直返回 0，轮询永远等不到退出
            exitCode = try? await backgroundWork { getExitCode(pid) }
        }
        while !Task.isCancelled {
            if kill(pid, 0) != 0 { break }
            try? await Task.sleep(nanoseconds: 2_000_000_000)
        }
        gameExited(exitCode: exitCode, launchedAt: launchedAt)
    }

    /// 游戏退出后的收尾：计数、恢复状态、两个设置开关（原先国服路径上完全没生效）
    private func gameExited(exitCode: Int32?, launchedAt: Date) {
        runningGames = max(0, runningGames - 1)
        if !isBusy { restoreIdle() }
        let sessionSeconds = Int(Date().timeIntervalSince(launchedAt))
        Log.information(
            "CN game exited after \(sessionSeconds)s with exit code \(exitCode.map(String.init) ?? "unknown")")
        // C# 侧出异常时返回 -42069/-69 哨兵值，负数一律当「拿不到退出码」，不误报启动失败
        // 「启动失败」弹窗只针对短暂会话：FFXIV 在 wine 下正常关闭也常返回非零退出码
        // （上游 xom 同款现象），跑了几十分钟再退出显然不是「启动失败」，不再打扰
        if let exitCode, exitCode > 0, sessionSeconds < 60, Settings.nonZeroExitError {
            NSApp.unhide(nil)
            notice = AppNotice("GAME_START_FAILURE", "GAME_START_FAILURE_INFORMATIONAL")
        } else if Settings.exitWithGame && runningGames == 0 && !isBusy {
            Util.quit()
        }
    }

}
