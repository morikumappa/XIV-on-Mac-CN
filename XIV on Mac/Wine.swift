//
//  Wine.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 01.02.22.
//

import CompatibilityTools
import Foundation

enum Wine {
    static let wineBinURL = Bundle.main.url(
        forResource: "bin", withExtension: nil, subdirectory: "wine")!
    static let wineDllURL = Bundle.main.url(
        forResource: "lib/wine", withExtension: nil, subdirectory: "wine")!
    static let prefix = Util.applicationSupport.appendingPathComponent(
        "wineprefix")

    @MainActor static func setup() {
        addEnvironmentVariable(
            "WINEDLLPATH",
            FileManager.default.fileSystemRepresentation(
                withPath: wineDllURL.path))
        addEnvironmentVariable("WINEMSYNC", msync ? "1" : "0")
        addEnvironmentVariable(
            "DXMT_CONFIG",
            "d3d11.metalSpatialUpscaleFactor=\(Settings.metalFxSpatialFactor);d3d11.preferredMaxFrameRate=\(Settings.maxFramerate);"
        )
        addEnvironmentVariable("DXMT_ENABLE_NVEXT", "1")
        addEnvironmentVariable(
            "DXMT_METALFX_SPATIAL_SWAPCHAIN",
            Settings.metalFxSpatialEnabled ? "1" : "0")
        // CN：国服客户端 ANSI 路径（窗口标题等）按 GBK/CP936 设计，上游的 en_US 是
        // CP1252，中文标题会变成「？？？？」（cn 分支改动，上游保持 en_US）
        addEnvironmentVariable("LANG", "zh_CN.UTF-8")
        addEnvironmentVariable("MVK_CONFIG_LOG_LEVEL", "mvk_error")
        addEnvironmentVariable("DOTNET_EnableWriteXorExecute", "0")  // XXX Required for Apple Silicon and .NET 7+
        addEnvironmentVariable(
            "MTL_HUD_ENABLED", Settings.metal3PerformanceOverlay ? "1" : "0")
        createCompatToolsInstance(
            FileManager.default.fileSystemRepresentation(
                withPath: wineBinURL.path), debug, false)
    }

    static func boot() {
        DispatchQueue.global(qos: .utility).async {
            ensurePrefix()
            restorePersistentSettings()
        }
    }

    static func launch(
        command: String, blocking: Bool = false, wineD3D: Bool = false
    ) {
        runInPrefix(command, blocking, wineD3D)
    }

    static func pidsOf(processName: String) -> [Int] {
        Array(
            String(cString: getProcessIds(processName)).split(separator: " ")
                .compactMap { Int($0) })
    }

    static func convertToUnixPidFrom(winePid: Int) -> pid_t {
        getUnixProcessId(Int32(winePid))
    }

    static func running(processName: String) -> Bool {
        pidsOf(processName: processName).count > 0
    }

    private static let msyncSettingKey = "MsyncSetting"
    static var msync: Bool {
        get {
            Util.getSetting(settingKey: msyncSettingKey, defaultValue: true)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: msyncSettingKey)
            addEnvironmentVariable("WINEMSYNC", msync ? "1" : "0")
        }
    }

    private static let wineDebugSettingKey = "WineDebugSetting"
    static var debug: String {
        get {
            Util.getSetting(
                settingKey: wineDebugSettingKey, defaultValue: "-all")
        }
        set {
            UserDefaults.standard.set(newValue, forKey: wineDebugSettingKey)
            createCompatToolsInstance(
                FileManager.default.fileSystemRepresentation(
                    withPath: wineBinURL.path), debug, false)
        }
    }

    static func kill() {
        killWine()
    }

    static func deletePrefix() throws {
        kill()
        if FileManager.default.fileExists(atPath: prefix.path) {
            try FileManager.default.removeItem(at: prefix)
        }
        boot()
    }

    private static func restorePersistentSettings() {
        retina = retina
        leftOptionIsAlt = leftOptionIsAlt
        rightOptionIsAlt = rightOptionIsAlt
        leftCommandIsCtrl = leftCommandIsCtrl
        rightCommandIsCtrl = rightCommandIsCtrl
        Settings.platform = Settings.platform
        // CN：把 prefix 的 ANSI 代码页固定为 CP936（GBK）。LANG 只影响新建 prefix，
        // 已有 prefix 的代码页写在注册表里，这里每次 boot 幂等校正；
        // 否则国服客户端的 GBK 窗口标题/文本在 CP1252 下变「？？？？」
        addReg(
            key: "HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\Nls\\CodePage",
            value: "ACP", data: "936")
        addReg(
            key: "HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\Nls\\CodePage",
            value: "OEMCP", data: "936")
        restoreCjkFontSubstitutes()
    }

    /// CN：wine 自带 UI（winecfg / regedit / 对话框）的中文字体修复。
    /// LANG=zh_CN 时 wine 的 UI 文案是中文，但默认字体仍走 Windows 字体名：
    /// wineboot 把 "MS Shell Dlg" 写成 SimSun、"MS Shell Dlg 2" 写成 Tahoma，控件再请求
    /// Tahoma。macOS prefix 里没有 SimSun（FontLink 的 SIMSUN.TTC 也找不到），Tahoma 又
    /// 不含 CJK 字形，于是中文菜单/标签退化成「口口口」。游戏内文字走客户端自带字体
    /// （sqpack 的 fdt），不受影响。
    /// 把这些名字映射到 macOS 自带的 Arial Unicode MS（prefix 的 Fonts 注册表里由
    /// CoreText 枚举注册的家族名，含完整 CJK 字形）；缺失时回退 STHeiti。
    /// 必须在 ensurePrefix() 之后跑——wineboot -u 会把 MS Shell Dlg 重写回 SimSun。
    private static func restoreCjkFontSubstitutes() {
        let cjkFont =
            FileManager.default.fileExists(
                atPath: "/System/Library/Fonts/Supplemental/Arial Unicode.ttf")
            ? "Arial Unicode MS" : "STHeiti"
        let key =
            "HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes"
        for name in [
            "MS Shell Dlg", "MS Shell Dlg 2", "Tahoma",
            "SimSun", "NSimSun", "SimHei",
            "Microsoft YaHei", "Microsoft YaHei UI",
            "Microsoft Sans Serif", "MS Sans Serif",
        ] {
            addReg(key: key, value: name, data: cjkFont)
        }
    }

    static func addReg(key: String, value: String, data: String) {
        addRegistryKey(key, value, data)
    }

    static func override(dll: String, type: String) {
        addReg(
            key: "HKEY_CURRENT_USER\\Software\\Wine\\DllOverrides", value: dll,
            data: type)
    }

    static func set(version: String) {
        launch(command: "winecfg -v \(version)", blocking: true)
    }

    private static let retinaSettingKey = "RetinaMode"
    static var retina: Bool {
        get {
            Util.getSetting(settingKey: retinaSettingKey, defaultValue: false)
        }
        set(_retina) {
            addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver",
                value: "RetinaMode", data: _retina ? "y" : "n")
            UserDefaults.standard.set(_retina, forKey: retinaSettingKey)
        }
    }

    private static let leftOptionIsAltSettingKey = "LeftOptionIsAlt"
    static var leftOptionIsAlt: Bool {
        get {
            Util.getSetting(
                settingKey: leftOptionIsAltSettingKey, defaultValue: true)
        }
        set(_leftOpenIsAlt) {
            addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver",
                value: "LeftOptionIsAlt", data: _leftOpenIsAlt ? "y" : "n")
            UserDefaults.standard.set(
                _leftOpenIsAlt, forKey: leftOptionIsAltSettingKey)
        }
    }

    private static let rightOptionIsAltSettingKey = "RightOptionIsAlt"
    static var rightOptionIsAlt: Bool {
        get {
            Util.getSetting(
                settingKey: rightOptionIsAltSettingKey, defaultValue: true)
        }
        set(_rightOpenIsAlt) {
            addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver",
                value: "RightOptionIsAlt", data: _rightOpenIsAlt ? "y" : "n")
            UserDefaults.standard.set(
                _rightOpenIsAlt, forKey: rightOptionIsAltSettingKey)
        }
    }

    private static let leftCommandIsCtrlSettingKey = "LeftCommandIsCtrl"
    static var leftCommandIsCtrl: Bool {
        get {
            Util.getSetting(
                settingKey: leftCommandIsCtrlSettingKey, defaultValue: true)
        }
        set(_leftCommandIsCtrl) {
            addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver",
                value: "LeftCommandIsCtrl", data: _leftCommandIsCtrl ? "y" : "n"
            )
            UserDefaults.standard.set(
                _leftCommandIsCtrl, forKey: leftCommandIsCtrlSettingKey)
        }
    }

    private static let rightCommandIsCtrlSettingKey = "RightCommandIsCtrl"
    static var rightCommandIsCtrl: Bool {
        get {
            Util.getSetting(
                settingKey: rightCommandIsCtrlSettingKey, defaultValue: true)
        }
        set(_rightCommandIsCtrl) {
            addReg(
                key: "HKEY_CURRENT_USER\\Software\\Wine\\Mac Driver",
                value: "RightCommandIsCtrl",
                data: _rightCommandIsCtrl ? "y" : "n")
            UserDefaults.standard.set(
                _rightCommandIsCtrl, forKey: rightCommandIsCtrlSettingKey)
        }
    }
}
