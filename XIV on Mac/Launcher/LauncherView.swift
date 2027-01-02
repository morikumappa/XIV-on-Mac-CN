//
//  LauncherView.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 29.09.26.
//

import Combine
import SwiftUI
import UniformTypeIdentifiers

private enum LoginField { case account, password }

/// CN P8-B：登录面板三种模式（账密/扫码/一键登录）共用内容区高度，底部动作行对齐
enum SdoPanelMetrics { static let modeContentHeight: CGFloat = 224 }

struct LauncherView: View {
    @ObservedObject var model: LauncherModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var confirmAutoLogin = false
    @FocusState private var focusedField: LoginField?

    var body: some View {
        VStack(spacing: 16) {
            GlassGroup {
                HStack(alignment: .top, spacing: 24) {
                    VStack(spacing: 16) {
                        BannerCarousel(
                            banners: model.banners,
                            isLoading: model.loadingBanners)
                        HStack(spacing: 16) {
                            newsPanel(title: "News", items: model.news)
                            newsPanel(title: "Topics", items: model.topics)
                        }
                    }
                    .frame(width: 640)
                    accountPanel.frame(width: 304)
                }
            }
            footer
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .padding(.top, 12)
        .frame(width: 1016, height: 624)
        .overlay { snowflakeOverlay }
        .modifier(AppWindowBackground())
        .tint(XOMStyle.accent)
        .notice($model.notice)
        .sheet(item: $model.sheet) { sheet in
            switch sheet {
            case .installer: InstallerView(onComplete: model.finishInstallation)
            case .sdoInstall: SdoInstallView(model: model)
            case .otp:
                OTPSetupView(username: model.username, save: model.saveOTP)
            case .rosetta: rosettaSheet
            }
        }
        .fileImporter(
            isPresented: $model.selectingGamePath,
            allowedContentTypes: [.folder]
        ) { result in
            switch result {
            case .success(let url): model.chooseGamePath(url)
            case .failure(let error):
                model.notice = AppNotice(
                    "SELECT_GAME_PATH_ERROR_MESSAGE", error.localizedDescription
                )
            }
        }
        .confirmationDialog(
            "SELECT_GAME_PATH_ERROR_MESSAGE",
            isPresented: Binding(
                get: { model.unvalidatedGamePath != nil },
                set: { if !$0 { model.unvalidatedGamePath = nil } }),
            titleVisibility: .visible
        ) {
            Button("BUTTON_YES") {
                if let url = model.unvalidatedGamePath {
                    Settings.gamePath = url
                }
                model.unvalidatedGamePath = nil
            }
            Button("BUTTON_NO", role: .cancel) {
                model.unvalidatedGamePath = nil
            }
        } message: {
            Text("SELECT_GAME_PATH_ERROR_INFORMATIVE")
        }
        .onChange(of: model.needsFirstAid) { needed in
            if needed {
                openWindow(id: "first-aid")
                model.needsFirstAid = false
            }
        }
        .task(id: model.username) {
            guard !Util.isPreview else { return }
            do { try await Task.sleep(nanoseconds: 400_000_000) } catch {
                return
            }
            model.configureOTP()
        }
        .alert("AUTOLOGIN_MESSAGE", isPresented: $confirmAutoLogin) {
            Button("BUTTON_OK", role: .cancel) {}
        } message: {
            Text("AUTOLOGIN_INFORMATIVE")
        }
    }

    private var snowflakeOverlay: some View {
        Group {
            if reduceMotion {
                snowflakes()
            } else {
                let interval: TimeInterval = 1.15
                TimelineView(.periodic(from: .now, by: interval)) { timeline in
                    let phase = Int(timeline.date.timeIntervalSinceReferenceDate / interval) % 3
                    snowflakes(twinkle: phase)
                        .animation(.easeInOut(duration: 0.72), value: phase)
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func snowflakes(twinkle: Int? = nil) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height

            snowflake("WinterSnowflakeDendrite", size: 25, angle: -10, lit: twinkle == 1)
                .position(x: width * 0.316, y: height * 0.037)
            snowflake("WinterSnowflakeCrystal", size: 16, angle: 13)
                .position(x: width * 0.505, y: height * 0.049)
            snowflake("WinterSnowflakeDendrite", size: 24, angle: 18, lit: twinkle == 2)
                .position(x: width * 0.739, y: height * 0.041)
            snowflake("WinterSnowflakeCrystal", size: 33, angle: -15, lit: twinkle == 0)
                .position(x: width * 0.951, y: height * 0.034)

            snowflake("WinterSnowflakeCrystal", size: 15, angle: 19)
                .position(x: width * 0.012, y: height * 0.264)
            snowflake("WinterSnowflakeDendrite", size: 17, angle: -17, lit: twinkle == 0)
                .position(x: width * 0.012, y: height * 0.653)
            snowflake("WinterSnowflakeCrystal", size: 16, angle: 9, lit: twinkle == 2)
                .position(x: width * 0.986, y: height * 0.397)
            snowflake("WinterSnowflakeDendrite", size: 15, angle: -8)
                .position(x: width * 0.987, y: height * 0.791)

            snowflake("WinterSnowflakeDendrite", size: 18, angle: -10)
                .position(x: width * 0.666, y: height * 0.228)
            snowflake("WinterSnowflakeCrystal", size: 17, angle: 22, lit: twinkle == 1)
                .position(x: width * 0.666, y: height * 0.586)
            snowflake("WinterSnowflakeDendrite", size: 14, angle: -21)
                .position(x: width * 0.338, y: height * 0.745)
            snowflake("WinterSnowflakeCrystal", size: 30, angle: 16, lit: twinkle == 2)
                .position(x: width * 0.562, y: height * 0.954)
        }
    }

    // Snowflake 7 and Snowflake 9 by Arvin61r58, Openclipart (CC0).
    // https://openclipart.org/detail/189586/snowflake-7
    // https://openclipart.org/detail/189610/snowflake-9
    private func snowflake(
        _ asset: String, size: CGFloat, angle: Double, lit: Bool = false
    ) -> some View {
        Image(decorative: asset)
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            .colorMultiply(
                colorScheme == .light
                    ? Color(red: 0.39, green: 0.54, blue: 0.71)
                    : Color(red: 0.82, green: 0.91, blue: 1))
            .scaleEffect(lit ? 1.15 : 1)
            .rotationEffect(.degrees(angle + (lit ? 6 : 0)))
            .shadow(color: .cyan.opacity(lit ? 0.4 : 0), radius: 4)
            .opacity(lit ? 0.92 : 0.31)
    }

    private func newsPanel(
        title: LocalizedStringKey, items: [Frontier.Info.News]
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
            }
            if !items.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.offset) {
                            _, item in
                            NewsRow(item: item)
                            Divider().opacity(0.5)
                        }
                    }
                }
                .mask {
                    LinearGradient(
                        stops: [
                            .init(color: .clear, location: 0),
                            .init(color: .black, location: 0.05),
                            .init(color: .black, location: 0.9),
                            .init(color: .clear, location: 1),
                        ], startPoint: .top, endPoint: .bottom)
                }
            } else if model.loadingNews {
                ProgressView().controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityLabel("Fetching the latest news…")
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "newspaper").font(.title2)
                        .foregroundStyle(.secondary)
                    Text(
                        model.newsUnavailable
                            ? "News is temporarily unavailable"
                            : "No news to show yet"
                    )
                    .font(.callout).multilineTextAlignment(.center)
                    Link(
                        "Visit the Lodestone",
                        destination: Frontier.lodestoneURL
                    )
                    .font(.caption)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(18)
        .frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading
        )
        .xomGlass()
    }

    private var accountPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Image(systemName: "person.crop.circle")
                    .font(.title3).foregroundStyle(XOMStyle.accent)
                Text("Account").font(.headline)
                Spacer()
                // 服务器名（只显示大区名，右对齐在标题行）
                if let endpoint = model.sdoEndpoint {
                    HStack(spacing: 4) {
                        Image(systemName: "server.rack")
                            .font(.caption)
                        Text(endpoint.AreaName)
                            .font(.caption)
                    }
                    .foregroundStyle(.secondary)
                }
                if model.phase == .playing {
                    Image(systemName: "gamecontroller.fill")
                        .foregroundStyle(.secondary).help("Game running")
                }
            }
            if model.isBusy {
                operation
            } else {
                sdoAccountContent
            }
            Spacer(minLength: 0)
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "lock.shield").foregroundStyle(.secondary)
                Text("Your password is stored securely in Keychain.")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .xomGlass()
        .alert(
            "删除登录状态",
            isPresented: Binding(
                get: { sdoPendingDelete != nil },
                set: { if !$0 { sdoPendingDelete = nil } }
            ),
            presenting: sdoPendingDelete
        ) { name in
            Button("删除", role: .destructive) {
                model.sdoDeleteAccountSession(name)
                sdoPendingDelete = nil
            }
            Button("取消", role: .cancel) { sdoPendingDelete = nil }
        } message: { name in
            Text("将删除「\(name)」的登录状态（本地会话），下次进入游戏需重新登录。用户名记忆保留。")
        }
        .sheet(isPresented: $sdoShowRememberedPicker) {
            VStack(alignment: .leading, spacing: 14) {
                Text("删除用户名").font(.headline)
                Text("勾选要删除的账号，不影响已保存的登录状态。")
                    .font(.caption).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(model.sdoAccounts, id: \.self) { name in
                        Toggle(
                            name,
                            isOn: Binding(
                                get: { sdoRememberedSelection.contains(name) },
                                set: {
                                    if $0 {
                                        sdoRememberedSelection.insert(name)
                                    } else {
                                        sdoRememberedSelection.remove(name)
                                    }
                                }
                            )
                        )
                        .toggleStyle(.checkbox)
                    }
                }
                HStack {
                    Spacer()
                    Button("取消") { sdoShowRememberedPicker = false }
                        .keyboardShortcut(.cancelAction)
                    Button("删除", role: .destructive) {
                        let targets = sdoRememberedSelection
                        for name in targets {
                            model.sdoDeleteRememberedAccount(name)
                        }
                        sdoRememberedSelection = []
                        sdoShowRememberedPicker = false
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(sdoRememberedSelection.isEmpty)
                }
            }
            .padding(20)
            .frame(width: 340)
        }
    }

    /// P8-B：国服登录面板（未登录=账密/扫码/推送三模式；已登录=多账号切换 + 启动游戏）
    @State private var sdoLoginMode: SdoLoginMode = .password
    /// 待确认删除登录状态的账号名（非 nil 时弹确认框）
    @State private var sdoPendingDelete: String?
    /// 未登录态「删除用户名…」：弹窗内多选账号
    @State private var sdoShowRememberedPicker = false
    @State private var sdoRememberedSelection: Set<String> = []
    enum SdoLoginMode { case password, qr, push }

    @ViewBuilder private var sdoAccountContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let sessionUser = model.sdoSessionUsername,
                !model.sdoSwitchingAccount
            {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Text(sessionUser).font(.headline)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer()
                        // 多账号切换：历史会话仍有效的账号（删除登录状态走「删除登录状态」按钮）。
                        // 仅多个账号才显示：单账号菜单里只有当前账号一项，无切换意义
                        if model.sdoSessionAccounts.count > 1 {
                            Menu {
                                ForEach(model.sdoSessionAccounts, id: \.self) { name in
                                    Button {
                                        model.sdoActivateAccount(name)
                                    } label: {
                                        if name == sessionUser {
                                            Label(name, systemImage: "checkmark")
                                        } else {
                                            Text(name)
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "person.2")
                            }
                            .menuStyle(.borderlessButton).fixedSize()
                            .help("切换已登录账号")
                            .accessibilityLabel("切换已登录账号")
                        }
                    }
                    Text("登录会话已保存").font(.caption).foregroundStyle(
                        .secondary)
                    HStack(spacing: 10) {
                        Button {
                            model.sdoSwitchingAccount = true
                        } label: {
                            Text("登录其他账号").frame(maxWidth: .infinity)
                        }
                        .xomOutlinedSecondaryButton()
                        .controlSize(.large)
                        Button {
                            sdoPendingDelete = sessionUser
                        } label: {
                            Text("删除登录状态").frame(maxWidth: .infinity)
                        }
                        .xomOutlinedSecondaryButton()
                        .controlSize(.large)
                    }
                    .padding(.vertical, 12)
                    Button {
                        model.sdoStartGame(preferredSession: nil)
                    } label: {
                        HStack {
                            Spacer()
                            Text("启动游戏").fontWeight(.semibold)
                            Image(systemName: "arrow.right")
                            Spacer()
                        }.padding(.vertical, 8)
                    }
                    .xomPrimaryButton().controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.sdoGameRunning || model.phase == .playing)
                }
            } else {
                // 分段选择：原生系统分段控件（macOS 26 自带液态玻璃渲染），居中
                Picker("", selection: $sdoLoginMode) {
                    Text("账号密码").tag(SdoLoginMode.password)
                    Text("扫码登录").tag(SdoLoginMode.qr)
                    Text("一键登录").tag(SdoLoginMode.push)
                }
                .pickerStyle(.segmented).labelsHidden()
                .frame(maxWidth: .infinity)

                switch sdoLoginMode {
                case .password: sdoPasswordForm
                case .qr: SdoQrLoginView(model: model)
                case .push: SdoPushLoginView(model: model)
                }

                    if model.sdoSessionUsername != nil {
                        // 切换账号中：原会话仍保留，可一键切回
                        Button {
                            model.sdoSwitchingAccount = false
                        } label: {
                            Text("选择已保存登录账号")
                                .frame(maxWidth: .infinity)
                        }
                        .xomOutlinedSecondaryButton()
                        .controlSize(.large)
                        .padding(.top, 2)
                    }
            }
        }
    }

    private var sdoPasswordForm: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("盛趣通行证账号").font(.caption).foregroundStyle(
                        .secondary)
                    HStack(spacing: 8) {
                        TextField("盛趣通行证账号", text: $model.sdoAccount)
                            .textContentType(.username).focused(
                                $focusedField, equals: .account
                            )
                            .onSubmit { focusedField = .password }
                            .textFieldStyle(.plain)
                        if !model.sdoAccounts.isEmpty {
                        Menu {
                            ForEach(model.sdoAccounts, id: \.self) { name in
                                Button(name) { model.sdoAccount = name }
                            }
                            Divider()
                            Button(role: .destructive) {
                                sdoRememberedSelection = []
                                sdoShowRememberedPicker = true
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
                    .background(
                        .primary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("密码").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        Text("静态密码或叨鱼动态密码")
                            .font(.caption2).foregroundStyle(.tertiary)
                    }
                    SecureField("密码", text: $model.sdoPassword)
                        .textContentType(.password).focused(
                            $focusedField, equals: .password
                        )
                        .onSubmit { model.sdoLoginFromPanel() }
                        .textFieldStyle(.plain).padding(10)
                        .background(
                            .primary.opacity(0.045),
                            in: RoundedRectangle(cornerRadius: 10))
                }
            }
            Spacer(minLength: 0)
            Toggle("保存登录状态", isOn: $model.sdoKeepLogin)
                .toggleStyle(.checkbox).font(.caption)
            Button {
                model.sdoLoginFromPanel()
            } label: {
                HStack {
                    Spacer()
                    Text("登录").fontWeight(.semibold)
                    Image(systemName: "arrow.right")
                    Spacer()
                }.padding(.vertical, 8)
            }
            .xomPrimaryButton().controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .disabled(!model.sdoCanLoginFromPanel)
        }
        .frame(height: SdoPanelMetrics.modeContentHeight, alignment: .top)
    }

    @ViewBuilder private var operation: some View {
        if model.phase == .login {
            VStack(spacing: 26) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .controlSize(.large)
                    .frame(width: 64, height: 64)
                    .accessibilityHidden(true)
                Text(model.status)
                    .font(
                        .system(size: 18, weight: .semibold, design: .rounded)
                    )
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.vertical, 32)
        } else {
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text(
                        model.phase == .patching
                            ? String(localized: "Updating your game")
                            // CN：修复通道大标题按语境固定（下载/修复），百分比细节只在
                            // RepairProgressView 小字状态行——两处都显示 model.status 会重复
                            : model.phase == .repairing
                                ? (model.sdoRepairAsInstall
                                    ? "正在下载游戏文件" : "正在修复游戏文件")
                                : model.status
                    )
                    .font(.headline).fixedSize(
                        horizontal: false, vertical: true)
                }
                if model.phase == .patching {
                    // CN 增量更新进度；取消入口在面板下缘（下方按钮）
                    PatchProgressView(model: model.patcher)
                }
                if model.phase == .repairing {
                    // 菜单修复进度（校验+下载槽位条）；取消入口在面板下缘（下方按钮）
                    RepairProgressView(model: model.repairer)
                }
                Spacer(minLength: 0)
                // 取消入口：对齐「选择已保存登录账号」按钮设计（玻璃次级 + large + 全宽），
                // 固定在面板下缘，修复/更新两态同一位置
                if model.phase == .patching && model.sdoV3Updating {
                    // CN 增量更新（P0-2）提供取消入口；国际服补丁链路不显示
                    Button { model.cancelSdoV3Update() } label: {
                        Text("取消更新").frame(maxWidth: .infinity)
                    }
                    .xomOutlinedSecondaryButton()
                    .controlSize(.large)
                }
                if model.phase == .repairing {
                    Button { model.cancelSdoRepair() } label: {
                        // 安装语境（安装向导交接的下载）显示"取消下载"，菜单修复仍为"取消修复"
                        Text(model.sdoRepairAsInstall ? "取消下载" : "取消修复")
                            .frame(maxWidth: .infinity)
                    }
                    .xomOutlinedSecondaryButton()
                    .controlSize(.large)
                }
            }
            .padding(.vertical, 14)
        }
    }

    private var footer: some View {
        HStack {
            Circle().fill(
                model.phase == .ready || model.phase == .playing
                    ? Color.green : XOMStyle.accent
            )
            .frame(width: 6, height: 6).accessibilityHidden(true)
            Text(model.status).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            Link(
                "Help & community",
                destination: URL(
                    string: "https://www.xivmac.com/xiv-mac-application-help")!
            )
            .font(.caption).foregroundStyle(.secondary)
            Text("XIV ON MAC").font(.system(size: 9, weight: .bold)).tracking(2)
                .foregroundStyle(
                    .tertiary)
        }
    }

    private var rosettaSheet: some View {
        VStack(alignment: .leading, spacing: 22) {
            ToolHeader(
                title: "ROSETTA_REQUIRED",
                subtitle: "ROSETTA_REQUIRED_INFORMATIVE", symbol: "cpu")
            HStack {
                Button("ROSETTA_REQUIRED_CANCEL_BUTTON", role: .cancel) {
                    Util.quit()
                }
                Spacer()
                Button("ROSETTA_REQUIRED_INSTALL_BUTTON") {
                    model.installRosetta()
                }
                .xomPrimaryButton().keyboardShortcut(.defaultAction)
            }
        }.padding(32).frame(width: 540)
            .interactiveDismissDisabled()
    }
}

#if DEBUG
    #Preview("Launcher") {
        LauncherView(model: PreviewContent.launcher())
    }

    #Preview("Starting game") {
        LauncherView(model: PreviewContent.launcher(startingGame: true))
    }

    #Preview("Featured banners") {
        BannerCarousel(banners: PreviewContent.banners, isLoading: false)
    }

    #Preview("Auto-OTP setup") {
        OTPSetupView(username: "WarriorOfLight", save: { _ in })
    }
#endif

private struct NewsRow: View {
    let item: Frontier.Info.News
    @State private var hovered = false
    var body: some View {
        Group {
            if let url = item.destination(languageCode: Settings.language.code)
            {
                Link(destination: url) { content }.buttonStyle(.plain)
            } else {
                content
            }
        }.onHover { hovered = $0 }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                if let date = item.publishedAt {
                    Text(
                        date, format: .dateTime.month(.abbreviated).day().year()
                    )
                    .font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11).padding(.horizontal, 4)
        .background(
            hovered ? Color.primary.opacity(0.04) : .clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        .contentShape(Rectangle())
    }
}

private struct BannerCarousel: View {
    let banners: [Frontier.LoadedBanner]
    let isLoading: Bool
    @State private var position = 0
    @State private var hovered = false
    @StateObject private var scrollMonitor = BannerScrollMonitor()
    @FocusState private var focusedBanner: Int?
    @FocusState private var focusedControl: Int?
    @AccessibilityFocusState private var accessibleBanner: Int?
    @AccessibilityFocusState private var accessibleControl: Int?
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private
        var reduceTransparency
    private let timer = Timer.publish(every: 8, on: .main, in: .common)
        .autoconnect()

    private var index: Int { bannerIndex(at: position) }

    /// 按图片原始比例自适应高度（宽度固定 640），无图时保持原 250 兜底
    private var bannerHeight: CGFloat {
        guard let first = banners.first else { return 250 }
        let size = first.image.size
        guard size.width > 0 else { return 250 }
        return 640 * size.height / size.width
    }

    private var isInteracting: Bool {
        hovered || focusedBanner != nil || focusedControl != nil
            || accessibleBanner != nil || accessibleControl != nil
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.primary.opacity(0.035))
            if !banners.isEmpty {
                // Adjacent cycles fill the edges during spring overshoot.
                ForEach(
                    (position - banners.count)...(position + banners.count),
                    id: \.self
                ) { slot in
                    let banner = banners[bannerIndex(at: slot)]
                    Link(destination: banner.destination) {
                        Image(nsImage: banner.image).resizable()
                            .scaledToFit()
                    }
                    .buttonStyle(.plain)
                    .frame(width: 640, height: bannerHeight)
                    .offset(x: CGFloat(slot - position) * 640)
                    .transition(.identity)
                    .allowsHitTesting(slot == position)
                    .disabled(slot != position)
                    .accessibilityHidden(slot != position)
                    .accessibilityLabel("Open featured news")
                    .focused($focusedBanner, equals: slot)
                    .accessibilityFocused($accessibleBanner, equals: slot)
                    .accessibilityAction(named: Text("Previous banner")) {
                        advance(-1)
                    }
                    .accessibilityAction(named: Text("Next banner")) {
                        advance(1)
                    }
                    .onMoveCommand { direction in
                        switch direction {
                        case .left: advance(-1)
                        case .right: advance(1)
                        default: break
                        }
                    }
                }
            } else if isLoading {
                ProgressView().controlSize(.small)
                    .accessibilityLabel("Loading featured news…")
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 36, weight: .ultraLight))
                    .foregroundStyle(.tertiary).accessibilityHidden(true)
            }
        }
        .frame(width: 640, height: bannerHeight)
        .animation(.easeInOut(duration: 0.25), value: bannerHeight)
        .overlay {
            if banners.count > 1 {
                GlassGroup {
                    controls
                        .allowsHitTesting(hovered)
                        .accessibilityHidden(!hovered)
                }
                .animation(
                    reduceMotion
                        ? nil : .spring(response: 0.4, dampingFraction: 0.86),
                    value: hovered)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay {
            RoundedRectangle(cornerRadius: 22)
                .strokeBorder(.white.opacity(0.12))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 22))
        .onHover { inside in
            hovered = inside
            updateScrollMonitoring()
        }
        .onChange(of: activeState) { _ in updateScrollMonitoring() }
        .onDisappear {
            scrollMonitor.stop()
            hovered = false
        }
        .onChange(of: banners.map(\.id)) { _ in
            position = 0
            updateScrollMonitoring()
        }
        .onReceive(timer) { _ in
            if !isInteracting && !reduceMotion && activeState != .inactive {
                advance(1)
            }
        }
    }

    private var controls: some View {
        ZStack(alignment: .bottom) {
            HStack {
                if hovered {
                    arrow("chevron.left", label: "Previous banner", step: -1)
                }
                Spacer()
                if hovered {
                    arrow("chevron.right", label: "Next banner", step: 1)
                }
            }
            .frame(maxHeight: .infinity)
            if hovered {
                pagination
                    .frame(height: 32)
                    .zIndex(1)
                    .transition(
                        reduceMotion
                            ? .identity
                            : .asymmetric(
                                insertion: .offset(y: 56).combined(
                                    with: .opacity),
                                removal: .opacity))
            }
        }
        .buttonStyle(.plain)
        .padding(12)
    }

    private var pageButtons: some View {
        HStack(spacing: 0) {
            ForEach(banners.indices, id: \.self) { page in
                Button {
                    change(to: page)
                } label: {
                    Capsule().fill(
                        (reduceTransparency ? Color.primary : .white)
                            .opacity(page == index ? 1 : 0.45)
                    )
                    .frame(width: page == index ? 18 : 5, height: 5)
                    .frame(width: 28, height: 32)
                    .contentShape(Rectangle())
                }.accessibilityLabel("Banner \(page + 1)")
                    .accessibilityAddTraits(page == index ? .isSelected : [])
                    .focused($focusedControl, equals: page)
                    .accessibilityFocused($accessibleControl, equals: page)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder private var pagination: some View {
        if reduceTransparency {
            pageButtons.background(
                Color(nsColor: .controlBackgroundColor), in: Capsule())
        } else if #available(macOS 26.0, *) {
            pageButtons
                .background(.black.opacity(0.3), in: Capsule())
                .glassEffect(.regular.interactive(), in: Capsule())
                .glassEffectTransition(.materialize)
        } else {
            pageButtons.background(.regularMaterial, in: Capsule())
        }
    }

    private func arrow(
        _ symbol: String, label: LocalizedStringKey, step: Int
    ) -> some View {
        Button {
            advance(step)
        } label: {
            arrowImage(symbol)
        }
        .accessibilityLabel(label)
        .focused($focusedControl, equals: step < 0 ? -1 : banners.count)
        .accessibilityFocused(
            $accessibleControl, equals: step < 0 ? -1 : banners.count
        )
        .transition(
            reduceMotion
                ? .identity
                : .asymmetric(
                    insertion: .offset(x: CGFloat(step) * 68).combined(
                        with: .opacity),
                    removal: .opacity))
    }

    @ViewBuilder private func arrowImage(_ symbol: String) -> some View {
        let image = Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 44, height: 44)
            .background(.black.opacity(0.3), in: Circle())
            .xomGlass(radius: 22, interactive: true)
            .contentShape(Circle())
        if #available(macOS 26.0, *) {
            image.glassEffectTransition(.materialize)
        } else {
            image
        }
    }

    private func updateScrollMonitoring() {
        scrollMonitor.stop()
        guard hovered, banners.count > 1 else {
            return
        }
        scrollMonitor.start { advance($0) }
    }

    private func advance(_ step: Int) {
        guard banners.count > 1 else { return }
        withAnimation(
            reduceMotion
                ? nil
                : .spring(response: 0.65, dampingFraction: 0.74)
        ) {
            position += step
        }
    }

    private func change(to page: Int) {
        guard banners.indices.contains(page), page != index else { return }
        let forward = (page - index + banners.count) % banners.count
        let backward = forward - banners.count
        advance(forward <= -backward ? forward : backward)
    }

    private func bannerIndex(at slot: Int) -> Int {
        guard !banners.isEmpty else { return 0 }
        return (slot % banners.count + banners.count) % banners.count
    }
}

@MainActor
private final class BannerScrollMonitor: ObservableObject {
    private var monitor: Any?
    private var accumulatedDelta: CGFloat = 0
    private var lastEventTime: TimeInterval = 0
    private var lastAdvanceTime = -TimeInterval.infinity
    private var advancedInGesture = false

    func start(advance: @escaping (Int) -> Void) {
        stop()
        let windowNumber = NSWindow.windowNumber(
            at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
        guard
            let window = NSApp.windows.first(where: {
                $0.windowNumber == windowNumber
            })
        else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) {
            [weak self, weak window] event in
            guard let self, let window, event.window === window,
                window.isVisible, !NSApp.isHidden
            else { return event }
            if let step = self.step(for: event) { advance(step) }
            return nil
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        accumulatedDelta = 0
        lastEventTime = 0
        lastAdvanceTime = -.infinity
        advancedInGesture = false
    }

    deinit {
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private func step(for event: NSEvent) -> Int? {
        if event.phase.contains(.began)
            || (event.phase.isEmpty && event.timestamp - lastEventTime > 0.25)
        {
            accumulatedDelta = 0
            advancedInGesture = false
        }
        lastEventTime = event.timestamp
        guard event.momentumPhase.isEmpty else { return nil }
        guard !event.phase.contains(.ended),
            !event.phase.contains(.cancelled)
        else {
            accumulatedDelta = 0
            return nil
        }
        guard event.phase.isEmpty || !advancedInGesture else { return nil }
        let delta =
            abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            ? event.scrollingDeltaX : event.scrollingDeltaY
        if delta * accumulatedDelta < 0 { accumulatedDelta = 0 }
        accumulatedDelta += delta
        let threshold: CGFloat = event.hasPreciseScrollingDeltas ? 40 : 1
        guard abs(accumulatedDelta) >= threshold,
            event.timestamp - lastAdvanceTime >= 0.35
        else { return nil }
        let step = accumulatedDelta < 0 ? 1 : -1
        accumulatedDelta = 0
        lastAdvanceTime = event.timestamp
        advancedInGesture = true
        return step
    }
}

struct OTPSetupView: View {
    let username: String
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var secret = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ToolHeader(
                title: "Auto-OTP", subtitle: "OTP_INFORMATIVE",
                symbol: "lock.shield")
            Text(username).font(.headline)
            SecureField("OTP secret", text: $secret).textFieldStyle(
                .roundedBorder)
            HStack {
                Button("BUTTON_CANCEL", role: .cancel) { dismiss() }
                Spacer()
                Button("BUTTON_OK") {
                    save(secret)
                    secret = ""
                }
                .xomPrimaryButton().disabled(
                    secret.trimmingCharacters(in: .whitespacesAndNewlines)
                        .isEmpty
                )
                .keyboardShortcut(.defaultAction)
            }
        }.padding(32).frame(width: 500)
    }
}
