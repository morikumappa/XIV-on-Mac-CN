//
//  Settings.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 19.02.22.
//

import Foundation
import XIVLauncher

public enum Settings {
    static func syncToXL() {
        let gamePathCString = FileManager.default.fileSystemRepresentation(
            withPath: gamePath.path)
        let gameConfigPathCString = FileManager.default
            .fileSystemRepresentation(withPath: gameConfigPath.path)
        let patchDirCString = FileManager.default.fileSystemRepresentation(
            withPath: Patch.dir.path)
        let loadMethod: Dalamud.LoadMethod =
            dalamudEnabled
            ? (dalamudEntryPoint ? .entryPoint : .dllInject) : .ACLonly
        let delayMs = dalamudEntryPoint ? 0 : Int32(injectionDelay * 1000)
        loadConfig(
            acceptLanguage, gamePathCString, gameConfigPathCString,
            language.rawValue, encryptedArguments, freeTrial, platform.rawValue,
            patchDirCString, 0, 0, loadMethod.rawValue, delayMs, autoLogin,
            Wine.retina)
    }

    private static let platformKey = "Platform"
    static var platform: FFXIVPlatform {
        get {
            FFXIVPlatform(
                rawValue: Util.getSetting(
                    settingKey: platformKey,
                    defaultValue: FFXIVPlatform.mac.rawValue)) ?? .mac
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: platformKey)
            syncToXL()
            Wine.addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine",
                value: "HideWineExports", data: newValue == .mac ? "0" : "1")
        }
    }

    private static let gamePathKey = "GamePath"
    /// CN：全新安装默认目录跟随应用名（XIV on Mac CN/ffxiv），不再挂在 xom 时代的 App Support 根下
    static let defaultGameLoc = Util.applicationSupport.appendingPathComponent(
        "ffxiv")
    static var gamePath: URL {
        get {
            URL(
                fileURLWithPath: Util.getSetting(
                    settingKey: gamePathKey, defaultValue: defaultGameLoc.path))
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: gamePathKey)
            syncToXL()
        }
    }

    static func setDefaultGamepath() {
        UserDefaults.standard.removeObject(forKey: gamePathKey)
        syncToXL()
    }

    private static let gameConfigPathKey = "GameConfigPath"
    static let defaultGameConfigLoc = Util.applicationSupport
        .appendingPathComponent("ffxivConfig")
    /// 视为「未自定义」的默认值集合：新默认 + 15261d6 之前被 getSetting 固化的旧默认
    /// （当时 Util.applicationSupport 还是「XIV on Mac」，不带 CN 段）。只迁移
    /// GameConfigPath，不动 GamePath——旧版下载的游戏本体可能确实还在旧目录
    private static var defaultLikeGameConfigPaths: Set<String> {
        var paths: Set<String> = [defaultGameConfigLoc.path]
        if let support = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask).last {
            paths.insert(
                support.appendingPathComponent("XIV on Mac/ffxivConfig").path)
        }
        return paths
    }
    static var gameConfigPath: URL {
        get {
            // 国服客户端不往「文档\My Games」写配置和形象存档，而是写在游戏安装目录的
            // game/My Games/FINAL FANTASY XIV - A Realm Reborn/ 下（2026-12-12 实测，
            // FFXIV_CHARA_*.dat 全在那里，App Support 旧目录只有启动器自建的死文件）。
            // getSetting 会把旧默认值固化进 UserDefaults，所以只有用户真正自定义过
            // （存储值不等于新旧任一默认）才尊重存储值，否则一律从 gamePath 推导国服真实路径。
            // 复查第4轮 #7：旧默认（…/XIV on Mac/ffxivConfig）命中时一次性清掉陈旧键
            let stored = UserDefaults.standard.string(forKey: gameConfigPathKey)
            if stored == nil || defaultLikeGameConfigPaths.contains(stored!) {
                if stored != nil {
                    UserDefaults.standard.removeObject(forKey: gameConfigPathKey)
                }
                return gamePath.appendingPathComponent(
                    "game/My Games/FINAL FANTASY XIV - A Realm Reborn",
                    isDirectory: true)
            }
            return URL(fileURLWithPath: stored!)
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: gameConfigPathKey)
            syncToXL()
        }
    }

    private static let usernameKey = "Username"
    private static var credentialsCache: LoginCredentials?
    static var credentials: LoginCredentials? {
        get {
            if let creds = credentialsCache {
                return creds
            }
            if let storedUsername = UserDefaults.standard.string(forKey: usernameKey) {
                return LoginCredentials.storedLogin(username: storedUsername)
            }
            return nil
        }
        set {
            if let creds = newValue {
                UserDefaults.standard.set(creds.username, forKey: usernameKey)
                creds.saveLogin()
                credentialsCache = creds
            }
        }
    }

    private static let freeTrialKey = "FreeTrial"
    static var freeTrial: Bool {
        get {
            UserDefaults.standard.bool(forKey: freeTrialKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: freeTrialKey)
            syncToXL()
        }
    }

    private static let verboseLoggingKey = "VerboseLogging"
    static var verboseLogging: Bool {
        get {
            #if DEBUG
                true
            #else
                UserDefaults.standard.bool(forKey: verboseLoggingKey)
            #endif
        }
        set {
            UserDefaults.standard.set(newValue, forKey: verboseLoggingKey)
        }
    }

    private static let exitWithGameKey = "ExitWithGame"
    static var exitWithGame: Bool {
        get {
            Util.getSetting(settingKey: exitWithGameKey, defaultValue: true)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: exitWithGameKey)
        }
    }

    private static let nonZeroExitErrorKey = "NonZeroExitError"
    static var nonZeroExitError: Bool {
        get {
            Util.getSetting(settingKey: nonZeroExitErrorKey, defaultValue: true)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: nonZeroExitErrorKey)
        }
    }

    private static let usesOneTimePasswordKey = "UsesOneTimePassword"
    static var usesOneTimePassword: Bool {
        get {
            UserDefaults.standard.bool(forKey: usesOneTimePasswordKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: usesOneTimePasswordKey)
        }
    }

    private static let skipAutoLoginAfterUpdateKey = "SkipAutoLoginAfterLauncherUpdate"
    static var skipAutoLoginAfterUpdate: Bool {
        get {
            UserDefaults.standard.bool(forKey: skipAutoLoginAfterUpdateKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: skipAutoLoginAfterUpdateKey)
        }
    }

    private static let autoLoginKey = "AutoLogin"
    static var autoLogin: Bool {
        get {
            UserDefaults.standard.bool(forKey: autoLoginKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: autoLoginKey)
        }
    }

    private static let acceptLanguageKey = "AcceptLanguage"
    static var acceptLanguage: String {
        guard
            let storedAcceptLanguage = UserDefaults.standard.object(forKey: acceptLanguageKey)
        else {
            let seed = Int32.random(in: 0..<420)
            let newAcceptLaungage = String(
                cString: generateAcceptLanguage(seed)!)
            UserDefaults.standard.set(newAcceptLaungage, forKey: acceptLanguageKey)
            return newAcceptLaungage
        }
        return storedAcceptLanguage as! String
    }

    private static let languageKey = "Language"
    static var language: FFXIVLanguage {
        get {
            let guess = FFXIVLanguage.guessFromLocale()
            let stored = UInt8(
                Util.getSetting(
                    settingKey: languageKey, defaultValue: guess.rawValue))
            return FFXIVLanguage(rawValue: stored) ?? guess
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: languageKey)
            syncToXL()
        }
    }

    private static let encryptedArgumentsKey = "EncryptedArguments"
    static var encryptedArguments: Bool {
        get {
            Util.getSetting(
                settingKey: encryptedArgumentsKey, defaultValue: true)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: encryptedArgumentsKey)
            syncToXL()
        }
    }

    private static let dalamudSettingsKey = "DalamudEnabled"
    static var dalamudEnabled: Bool {
        get {
            UserDefaults.standard.bool(forKey: dalamudSettingsKey)
        }
        set {
            let wasEnabled = UserDefaults.standard.bool(forKey: dalamudSettingsKey)
            UserDefaults.standard.set(newValue, forKey: dalamudSettingsKey)
            syncToXL()
            // CN：启动器只在卫月开启时才预热更新（关闭状态下不再后台下载几百 MB）；
            // 从未开启→开启时立即触发一轮，否则启动游戏时等不到就绪只能超时
            if newValue && !wasEnabled {
                updateDalamud(Settings.dalamudBetaKind, Settings.dalamudBetaKey)
            }
        }
    }

    private static let dalamudEntryPointSettingsKey = "DalamudEntrypoint"
    static var dalamudEntryPoint: Bool {
        get {
            Util.getSetting(
                settingKey: dalamudEntryPointSettingsKey, defaultValue: true)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: dalamudEntryPointSettingsKey)
            syncToXL()
        }
    }

    private static let dalamudBetaKindKey = "DalamudBetaKind"
    static var dalamudBetaKind: String {
        get {
            Util.getSetting(settingKey: dalamudBetaKindKey, defaultValue: "")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: dalamudBetaKindKey)
        }
    }

    private static let dalamudBetaKeyKey = "DalamudBetaKey"
    static var dalamudBetaKey: String {
        get {
            Util.getSetting(settingKey: dalamudBetaKeyKey, defaultValue: "")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: dalamudBetaKeyKey)
        }
    }

    public static let defaultInjectionDelay = 4.0
    private static let injectionSettingKey = "InjectionDelaySetting"
    static var injectionDelay: Double {
        get {
            return Util.getSetting(
                settingKey: injectionSettingKey,
                defaultValue: defaultInjectionDelay)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: injectionSettingKey)
            syncToXL()
        }
    }

    public static let defaultMetal3PerformanceOverlay: Bool = false
    private static let metal3PerformanceOverlayKey =
        "Metal3PerformanceOverlayEnabled"
    static var metal3PerformanceOverlay: Bool {
        get {
            return Util.getSetting(
                settingKey: metal3PerformanceOverlayKey,
                defaultValue: defaultMetal3PerformanceOverlay)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: metal3PerformanceOverlayKey)
            DispatchQueue.main.async {
                Wine.setup()
            }
        }
    }

    private static let metalFxSpatialSettingsKey = "MetalFxSpatialEnabled"
    static var metalFxSpatialEnabled: Bool {
        get {
            Util.getSetting(
                settingKey: metalFxSpatialSettingsKey, defaultValue: false)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: metalFxSpatialSettingsKey)
            DispatchQueue.main.async {
                Wine.setup()
            }
        }
    }

    private static let metalFxSpatialFactorSettingsKey = "MetalFxSpatialFactor"
    static var metalFxSpatialFactor: Float {
        get {
            Util.getSetting(
                settingKey: metalFxSpatialFactorSettingsKey, defaultValue: 2.0)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: metalFxSpatialFactorSettingsKey)
            DispatchQueue.main.async {
                Wine.setup()
            }
        }
    }

    private static let maxFramerateSettingsKey = "MaxFramerate"
    static var maxFramerate: UInt32 {
        get {
            Util.getSetting(
                settingKey: maxFramerateSettingsKey,
                defaultValue: 0)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: maxFramerateSettingsKey)
            DispatchQueue.main.async {
                Wine.setup()
            }
        }
    }
}
