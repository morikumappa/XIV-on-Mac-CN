//
//  FFXIVApp.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 17.03.22.
//

import Foundation

public struct FFXIVApp {
    /// CN：gameConfigPath 由可变的 gamePath 推导，用 static let 会在首次访问后冻结到旧目录，
    /// 换游戏目录后 cfg 预置会写错位置（黑屏复发），所以每次重新求值
    static var configURL: URL {
        Settings.gameConfigPath.appendingPathComponent("FFXIV.cfg")
    }
    static let seConfigURL = Util.userHome.appendingPathComponent(
        "/Documents/My Games/FINAL FANTASY XIV - A Realm Reborn/",
        isDirectory: true)
    let bootRepoURL, bootExeURL, bootExe64URL, launcherExe64URL,
        updaterExe64URL: URL
    let gameRepoURL, dx9URL, dx11URL, sqpackFolderURL: URL
    private let bootFiles: [URL]

    init() {
        bootRepoURL = Settings.gamePath.appendingPathComponent("boot")
        bootExeURL = bootRepoURL.appendingPathComponent("ffxivboot.exe")
        bootExe64URL = bootRepoURL.appendingPathComponent("ffxivboot64.exe")
        launcherExe64URL = bootRepoURL.appendingPathComponent(
            "ffxivlauncher64.exe")
        updaterExe64URL = bootRepoURL.appendingPathComponent(
            "ffxivupdater64.exe")

        gameRepoURL = Settings.gamePath.appendingPathComponent("game")
        dx9URL = gameRepoURL.appendingPathComponent("ffxiv.exe")
        dx11URL = gameRepoURL.appendingPathComponent("ffxiv_dx11.exe")
        sqpackFolderURL = gameRepoURL.appendingPathComponent("sqpack")

        bootFiles = [
            bootExeURL, bootExe64URL, launcherExe64URL, updaterExe64URL,
        ]
    }

    static var running: Bool {
        instances > 0
    }

    static var instances: Int {
        Wine.pidsOf(processName: "ffxiv_dx11.exe").count
    }

    var installed: Bool {
        bootFiles.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func createConfigDirectory() {
        // Do we need to create the config directory itself?
        if !Util.pathExists(path: Settings.gameConfigPath) {
            Log.information("Cfg: Game Config path doesn't exist.")
            // Ok, so, it may be our first launch, or our prefix was wiped etc. However, there might be an existing install from either an older XOM or
            // the SE client. See if that cfg location exists.
            if Util.pathExists(path: seConfigURL) {
                Log.information("Cfg: Found existing game Cfg path to import.")
                // It does exist. Copy theirs to ours.
                do {
                    try FileManager.default.copyItem(
                        at: seConfigURL, to: Settings.gameConfigPath)
                } catch let createError as NSError {
                    Log.error(
                        "Cfg: Could not import existing Cfg: \(createError.localizedDescription)"
                    )
                }
            } else {
                Log.information("Cfg: No existing game Cfg found.")
                // SE version does not exist. Just create the directory.
                do {
                    try FileManager.default.createDirectory(
                        atPath: Settings.gameConfigPath.path,
                        withIntermediateDirectories: true, attributes: nil)
                } catch let createError as NSError {
                    Log.error(
                        "Cfg: Could not create Cfg directory: \(createError.localizedDescription)"
                    )
                }
            }
        }
    }

    /// Attempt to load the FFXIV.cfg file (raw contents) from disk. If it does not yet exist, we attempt to create it with default values, as well as its containing folders.
    ///  - Returns: The contents of the cfg file, or nil if it cannot be read and a default could not be created.
    static func loadCfgFile() -> String? {
        var configFileContents: String?
        if !Util.pathExists(path: FFXIVApp.configURL) {
            createConfigDirectory()
        }
        // One way or another we should have a config folder now. IF we copied the SE one, we might also now have a .cfg file. Check again.
        if !Util.pathExists(path: FFXIVApp.configURL) {
            // .cfg still doesn't exist, so let's copy in our Mac default one.
            Log.information(
                "Cfg: No existing game configuration, establishing Mac default settings."
            )
            do {
                let defaultCfgURL = Bundle.main.url(
                    forResource: "FFXIV-MacDefault", withExtension: "cfg")!
                try FileManager.default.copyItem(
                    at: defaultCfgURL, to: FFXIVApp.configURL)
            } catch let createError as NSError {
                Log.error(
                    "Cfg: Could not create default Mac settings: \(createError.localizedDescription)"
                )
            }
        }

        do {
            configFileContents = try String(contentsOf: FFXIVApp.configURL)
        } catch {
            Log.error(error.localizedDescription)
            return nil
        }
        return configFileContents
    }

    /// CN：cfg 内容国服化替换（Language/Region=4 国服区服标识、CutsceneMovieOpening=1
    /// 跳过开场 CG——国服基础游戏 CG 是 WMV/ASF 封装，wine 下走 Windows WMV 解码链必挂起）。
    /// provisionCnCfgIfMissing 与 resetConfiguration 共用：重置写回的 bundle 默认 cfg
    /// 是国际服值，不替换的话国服用户重置后会复发开场 CG 挂起与语言缺失（2026-12-19）
    static func cnLocalizedCfg(_ content: String) -> String {
        content
            .replacingOccurrences(of: "Language\t0", with: "Language\t4")
            .replacingOccurrences(of: "Region\t0", with: "Region\t4")
            .replacingOccurrences(of: "CutsceneMovieOpening\t0",
                                  with: "CutsceneMovieOpening\t1")
    }

    /// 国服专用（2026-12-12 全新安装黑屏根因）：启动前预置 FFXIV.cfg。
    /// 上游只在 FirstAid 里建 cfg，且目录指向 Documents（国际服路径）；
    /// 国服客户端读 game/My Games 下的 cfg，全新安装首启（无 cfg）会卡死在角色加载前。
    /// 内容 = bundle 的 MacDefault（保留上游「Mac 图形默认值」的意图）+ cnLocalizedCfg 国服化。
    /// 已有 cfg（含用户自己的）一律不动。
    static func provisionCnCfgIfMissing() {
        let cfgURL = FFXIVApp.configURL
        if Util.pathExists(path: cfgURL) { return }
        createConfigDirectory()
        guard let defaultCfgURL = Bundle.main.url(
            forResource: "FFXIV-MacDefault", withExtension: "cfg")
        else {
            Log.error("Cfg: bundle 里找不到 FFXIV-MacDefault.cfg，跳过国服预置")
            return
        }
        do {
            let content = try String(contentsOf: defaultCfgURL, encoding: .utf8)
            try cnLocalizedCfg(content).write(
                to: cfgURL, atomically: true, encoding: .utf8)
            Log.information(
                "Cfg: 国服预置 FFXIV.cfg（Language/Region=4, CutsceneMovieOpening=1）→ \(cfgURL.path)")
        } catch {
            Log.error("Cfg: 国服预置 FFXIV.cfg 失败: \(error.localizedDescription)")
        }
    }

    static func resetConfiguration() throws {
        let xomConfigBackupURL = FFXIVApp.configURL.deletingLastPathComponent()
            .appendingPathComponent("FFXIV.cfg.XOMBackup")
        if (try? xomConfigBackupURL.checkResourceIsReachable()) ?? false {
            // Delete any previous backup we may have made so that the copy will succeed
            try? FileManager.default.removeItem(at: xomConfigBackupURL)
        }
        try FileManager.default.copyItem(
            at: FFXIVApp.configURL, to: xomConfigBackupURL)
        try FileManager.default.removeItem(at: FFXIVApp.configURL)
        let defaultCfgURL = Bundle.main.url(
            forResource: "FFXIV-MacDefault", withExtension: "cfg")!
        // CN：重置写回的 bundle 默认 cfg 是国际服值（Language/Region=0、CG 开启），
        // 必须做国服化替换再落盘，否则国服复发开场 CG 挂起（2026-12-19）
        let content = try String(contentsOf: defaultCfgURL, encoding: .utf8)
        try cnLocalizedCfg(content).write(
            to: FFXIVApp.configURL, atomically: true, encoding: .utf8)
    }
}
