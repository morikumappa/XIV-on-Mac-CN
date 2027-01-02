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
        configureCjkEnvironment()
    }

    // MARK: - CN：wine 侧中文环境（对齐 XIVLauncherCN preview.19 的方案）

    private static let cjkFallbackSourcePaths = [
        "/System/Library/Fonts/Supplemental/Arial Unicode.ttf",
        "/Library/Fonts/Arial Unicode.ttf",
    ]
    private static let cjkFallbackFileName = "XIVLauncherCJKFallback.ttf"
    private static let cjkFallbackEntry = "XIVLauncherCJKFallback.ttf,Arial Unicode MS"

    /// 启动时在后台队列执行（ensurePrefix() 之后，wineboot -u 会重置部分注册表值）。
    /// 每次先读 system.reg / user.reg 文本预检，已满足条件就不起任何 wine 进程。
    private static func configureCjkEnvironment() {
        let systemReg =
            (try? String(contentsOfFile: prefix.appendingPathComponent("system.reg").path))
            ?? ""
        let userReg =
            (try? String(contentsOfFile: prefix.appendingPathComponent("user.reg").path))
            ?? ""
        configureCjkLocale(systemReg: systemReg)
        cleanLegacyFontSubstitutes(systemReg: systemReg)
        configureCjkFontFallback(systemReg: systemReg)
        configureClearType(userReg: userReg)
    }

    /// CN：把 prefix 的代码页固定为 CP936（GBK）且系统语言设为简体中文。
    /// LANG=zh_CN.UTF-8 只影响新建 prefix，已有 prefix 必须写注册表：
    /// 否则国服客户端按 GBK 设计的 ANSI 路径/窗口标题会变「？？？」，若只设 ACP/OEMCP
    /// 则 API 层仍报 en-US（Default=0409）。改 locale 可能重置 wine 默认 FontLink，
    /// 所以放在字体回退之前。
    private static func configureCjkLocale(systemReg: String) {
        let codePage = registrySection(
            systemReg,
            header: "[System\\\\ControlSet001\\\\Control\\\\Nls\\\\Codepage]")
        let language = registrySection(
            systemReg,
            header: "[System\\\\ControlSet001\\\\Control\\\\Nls\\\\Language]")
        let ok =
            regString(codePage, "ACP") == "936"
            && regString(codePage, "OEMCP") == "936"
            && regString(codePage, "MACCP") == "10008"
            && (regString(language, "Default") ?? "").lowercased() == "0804"
        guard !ok else { return }
        CNLog.sdo.info(
            "CN wine 环境：补写 NLS 代码页/语言（ACP/OEMCP=936, MACCP=10008, Default=0804）")
        let codePageKey =
            "HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\Nls\\CodePage"
        addReg(key: codePageKey, value: "ACP", data: "936")
        addReg(key: codePageKey, value: "OEMCP", data: "936")
        addReg(key: codePageKey, value: "MACCP", data: "10008")
        addReg(
            key: "HKEY_LOCAL_MACHINE\\System\\CurrentControlSet\\Control\\Nls\\Language",
            value: "Default", data: "0804")
    }

    /// CN：旧版曾把 Tahoma/SimSun/微软雅黑等 10 个名字在 FontSubstitutes 里整体映射到
    /// Arial Unicode MS，副作用是英文数字也被换字体、粗体只能合成，且 Wine 会直接忽略
    /// 被替换字体的 SystemLink 条目（win32u load_system_links）。现在改用 FontLink 后
    /// 幂等恢复 wine 默认：MS Shell Dlg / MS Shell Dlg 2 指回 Tahoma，其余删掉我们加过的映射。
    private static func cleanLegacyFontSubstitutes(systemReg: String) {
        let lines = registrySection(
            systemReg,
            header: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontSubstitutes]")
        let legacyNames = [
            "Tahoma", "SimSun", "NSimSun", "SimHei",
            "Microsoft YaHei", "Microsoft YaHei UI",
            "Microsoft Sans Serif", "MS Sans Serif",
        ]
        let legacyValues: Set<String> = ["Arial Unicode MS", "STHeiti"]
        let removeNames = legacyNames.filter { name in
            guard let value = regString(lines, name) else { return false }
            return legacyValues.contains(value)
        }
        let shellNames = ["MS Shell Dlg", "MS Shell Dlg 2"]
        let shellNeedsReset = shellNames.contains { name in
            guard let value = regString(lines, name) else { return false }
            return value != "Tahoma"
        }
        guard !removeNames.isEmpty || shellNeedsReset else { return }
        CNLog.sdo.info(
            "CN wine 环境：清理旧 FontSubstitutes 映射（删除 \(removeNames.count, privacy: .public) 项，MS Shell Dlg=\(shellNeedsReset ? "Tahoma" : "保持", privacy: .public)）")
        for name in removeNames {
            Wine.launch(
                command:
                    "reg delete \"HKLM\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes\" /v \"\(name)\" /f",
                blocking: true)
        }
        if shellNeedsReset {
            let key =
                "HKEY_LOCAL_MACHINE\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontSubstitutes"
            for name in shellNames {
                addReg(key: key, value: name, data: "Tahoma")
            }
        }
    }

    /// CN：CJK 字形回退走 FontLink\SystemLink\Tahoma（XIVLauncherCN preview.19 的做法）：
    /// 把 macOS 自带的 Arial Unicode.ttf 软链进 prefix 的 Fonts 目录（失败则拷贝），
    /// 再往 Tahoma 的 SystemLink 列表追加「文件名,家族名」。Tahoma 本身（wine 内置
    /// tahoma.ttf，含粗体）继续负责英文/数字，只有缺字才回退，度量与字重保真。
    private static func configureCjkFontFallback(systemReg: String) {
        guard
            let sourcePath = cjkFallbackSourcePaths.first(where: {
                FileManager.default.fileExists(atPath: $0)
            })
        else { return }
        let fontsDir = prefix.appendingPathComponent("drive_c/windows/Fonts")
        let target = fontsDir.appendingPathComponent(cjkFallbackFileName)
        let linkOK =
            (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path))
            == sourcePath
        if !linkOK {
            try? FileManager.default.createDirectory(
                at: fontsDir, withIntermediateDirectories: true)
            let fm = FileManager.default
            try? fm.removeItem(at: target)
            do {
                try fm.createSymbolicLink(
                    atPath: target.path, withDestinationPath: sourcePath)
            } catch {
                try? fm.copyItem(atPath: sourcePath, toPath: target.path)
            }
            CNLog.sdo.info("CN wine 环境：已将 Arial Unicode.ttf 软链进 prefix Fonts")
        }
        let lines = registrySection(
            systemReg,
            header: "[Software\\\\Microsoft\\\\Windows NT\\\\CurrentVersion\\\\FontLink\\\\SystemLink]")
        let existing = regMultiString(lines, "Tahoma") ?? []
        if existing.contains(where: {
            $0.caseInsensitiveCompare(cjkFallbackEntry) == .orderedSame
        }) {
            return
        }
        let merged =
            existing.filter { !$0.lowercased().hasPrefix("xivlaunchercjkfallback") }
            + [cjkFallbackEntry]
        CNLog.sdo.info("CN wine 环境：写入 Tahoma FontLink（XIVLauncherCJKFallback.ttf）")
        Wine.launch(
            command:
                "reg add \"HKLM\\Software\\Microsoft\\Windows NT\\CurrentVersion\\FontLink\\SystemLink\" /v Tahoma /t REG_MULTI_SZ /d \"\(merged.joined(separator: "\\0"))\" /f",
            blocking: true)
    }

    /// CN：开启 ClearType 次像素平滑（FontSmoothingType=2），中文小字号观感接近 Windows
    private static func configureClearType(userReg: String) {
        let desktop = registrySection(userReg, header: "[Control Panel\\\\Desktop]")
        if regDword(desktop, "FontSmoothingType") == 2 { return }
        CNLog.sdo.info("CN wine 环境：开启 ClearType（FontSmoothingType=2）")
        Wine.launch(
            command:
                "reg add \"HKCU\\Control Panel\\Desktop\" /v FontSmoothingType /t REG_DWORD /d 2 /f",
            blocking: true)
    }

    // MARK: - 注册表文本解析（预检用，不依赖 reg.exe 输出）

    /// 取 system.reg / user.reg 里某个 `[section]` 下的所有行（大小写不敏感匹配节名）
    private static func registrySection(_ text: String, header: String) -> [String] {
        var lines: [String] = []
        var inside = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = String(raw)
            if line.hasSuffix("\r") { line.removeLast() }
            if line.hasPrefix("[") {
                if let end = line.firstIndex(of: "]") {
                    inside =
                        String(line[line.startIndex...end])
                        .caseInsensitiveCompare(header) == .orderedSame
                } else {
                    inside = false
                }
                continue
            }
            if inside { lines.append(line) }
        }
        return lines
    }

    /// 读 REG_SZ 行：`"名字"="值"`
    private static func regString(_ lines: [String], _ valueName: String) -> String? {
        let head = "\"\(valueName)\"=\""
        for line in lines where line.hasPrefix(head) {
            guard line.hasSuffix("\""), line.count > head.count else { continue }
            return String(line.dropFirst(head.count).dropLast())
        }
        return nil
    }

    /// 读 REG_MULTI_SZ 行：`"名字"=str(7):"a\0b\0"`（system.reg 里的 `\0` 是字面两字符）
    private static func regMultiString(_ lines: [String], _ valueName: String) -> [String]? {
        let head = "\"\(valueName)\"=str(7):\""
        for line in lines where line.hasPrefix(head) {
            guard line.hasSuffix("\""), line.count > head.count else { continue }
            let inner = String(line.dropFirst(head.count).dropLast())
            return inner.components(separatedBy: "\\0")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        return nil
    }

    /// 读 REG_DWORD 行：`"名字"=dword:00000002`
    private static func regDword(_ lines: [String], _ valueName: String) -> UInt32? {
        let head = "\"\(valueName)\"=dword:"
        for line in lines where line.hasPrefix(head) {
            return UInt32(line.dropFirst(head.count), radix: 16)
        }
        return nil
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
