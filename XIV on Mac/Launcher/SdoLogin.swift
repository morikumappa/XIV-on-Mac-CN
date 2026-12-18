//
//  SdoLogin.swift
//  XIV on Mac
//
//  CN：国服登录模型层（开发计划 §5.5/§6/附录 A）。
//  桥接 XIVLauncher.NativeAOT 的 trySdo* 导出；Keychain service 走 cas.sdo.com（§6.3）。
//

import Foundation
import os
import SeeURL
import KeychainAccess
import XIVLauncher

/// CN 联调日志：`log show --predicate 'subsystem == "com.xivmac.cn"'` 可读
enum CNLog {
    static let sdo = Logger(subsystem: "com.xivmac.cn", category: "SdoLogin")
}
private let sdoLog = CNLog.sdo

// MARK: - 数据结构（对应附录 A 的 JSON 契约）

struct SdoEndpoint: Codable {
    let Areaid: String
    let LobbyHost: String
    let GmHost: String
    let DbHost: String
    let AreaName: String
}

/// 登录成功结果：sndaId/tgt/sessionKey 全部要在登录后落 Keychain（§6.3，session key 等价密码）
struct SdoLoginOutcome: Codable {
    let State: String
    let SndaId: String
    let SessionId: String
    let QuickLoginSecret: String
    let Tgt: String
    let Guid: String
    let InputUserId: String
}

/// 扫码登录 Start：二维码 PNG（base64）+ 会话句柄
struct SdoQrStart: Codable {
    let QrPngBase64: String
    let Handle: Int
}

/// 推送确认 Start：序列号（手机端核对用）+ 会话句柄
struct SdoPushStart: Codable {
    let SerialNum: String
    let Handle: Int
}

/// Poll 统一返回：waiting（继续轮询）/ expired（二维码或推送超时，重新 Start）/ ok（登录字段）
struct SdoPollOutcome: Codable {
    let State: String
    let SndaId: String?
    let SessionId: String?
    let QuickLoginSecret: String?
    let Tgt: String?
    let Guid: String?
    let InputUserId: String?

    var asLoginOutcome: SdoLoginOutcome? {
        guard State == "ok" else { return nil }
        return SdoLoginOutcome(
            State: "Ok",
            SndaId: SndaId ?? "", SessionId: SessionId ?? "",
            QuickLoginSecret: QuickLoginSecret ?? "", Tgt: Tgt ?? "",
            Guid: Guid ?? "", InputUserId: InputUserId ?? "")
    }
}

struct SdoCancelOutcome: Codable {
    let Ok: Bool
}

/// 启动游戏返回：wine 侧游戏进程 PID
struct SdoStartGameOutcome: Codable {
    let Pid: Int
}

/// V3 官方清单完整性校验：Kind = missing/size-mismatch/md5-mismatch/extra
struct SdoIntegrityProblem: Codable {
    let Path: String
    let Kind: String
    let ExpectedSize: Int64
    let ActualSize: Int64
}

struct SdoIntegrityOutcome: Codable {
    let State: String
    let TotalListed: Int
    let Checked: Int
    let Ok: Int
    let Problems: [SdoIntegrityProblem]?
}

/// V3 按清单修复：Status = replaced/failed
struct SdoRepairFile: Codable {
    let Path: String
    let Status: String
    let Size: Int64
}

struct SdoRepairOutcome: Codable {
    let State: String
    let Repaired: Int
    let Failed: Int
    let TotalBytes: Int64
    let Details: [SdoRepairFile]?
}

/// 并行校验槽位：每槽一个正在校验的文件及单文件字节进度
struct SdoVerifySlotOutcome: Codable {
    let File: String
    let Done: Int64
    let Total: Int64
}

struct SdoRepairProgressOutcome: Codable {
    /// verify = 预检并行 MD5（Slots=各并发槽）/ download = 重下替换 / idle = 无任务
    let Phase: String?
    let Done: Int64
    let Total: Int64
    let Slots: [SdoVerifySlotOutcome]?
}

/// V3 版本检查：State = up-to-date/needs-update
struct SdoV3Package: Codable {
    let Name: String
    let From: String
    let To: String
    let VersionView: String
}

struct SdoV3PlanOutcome: Codable {
    let State: String
    let CurrentVersion: String
    let TargetVersion: String
    let Packages: [SdoV3Package]?
}

struct SdoV3UpdateOutcome: Codable {
    let State: String
    let PackagesApplied: Int
    let PackagesFailed: Int
    let TotalBytes: Int64
}

struct SdoV3ProgressOutcome: Codable {
    let Phase: String
    let File: String
    let Progress: Int64
    let Total: Int64
    let Speed: Int64
    /// true = Progress/Total 为字节数（下载阶段）；false = 包数/差分文件数（应用阶段，Speed 无效）
    let IsByteProgress: Bool?
}

struct SdoError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 登录成功后要保管的会话（§6.3：sndaId / tgt / autoLoginSessionKey 进 Keychain）
struct SdoLoginSession: Codable {
    let username: String
    let sndaId: String
    let tgt: String
    let quickLoginSecret: String
    let guid: String
}

// MARK: - 桥接调用

enum SdoBridge {
    private struct SdoErrorResponse: Codable {
        let Error: String?
    }

    /// 所有导出共享的调用形态：拿 cString → String → free → 解码 → Error 字段转异常
    private static func call<T: Decodable>(
        _ payload: String, as type: T.Type
    ) throws -> T {
        guard let data = payload.data(using: .utf8) else {
            throw SdoError(message: "返回数据不是有效的 UTF-8")
        }
        if
            let wrapper = try? JSONDecoder().decode(
                SdoErrorResponse.self, from: data),
            let error = wrapper.Error
        {
            throw SdoError(message: localized(error))
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            // 不把 payload 原文塞进错误消息：登录返回里的 tgt/sessionId 是等价凭据，
            // 解码失败时原文会同时出现在界面提示和日志里
            throw SdoError(
                message: localized("返回了无法识别的数据格式（\(type)）"))
        }
    }

    private static func read(_ cString: UnsafePointer<CChar>!) -> String {
        defer { free(UnsafeMutableRawPointer(mutating: cString)) }
        return String(cString: cString)
    }

    /// 联调日志：payload 只打结构摘要（字段名 + 值长度），成功失败都不打值本身——
    /// 登录/启动游戏的返回里有 tgt/sessionId 等价凭据，解码失败时全文落日志等于泄漏。
    /// 失败原因由调用方按 error.message 记录，不依赖这里。
    private static func logPayload(_ payload: String, ok: Bool) {
        let fields = payload.split(separator: ",").map { part -> String in
            guard let i = part.firstIndex(of: ":") else { return String(part) }
            let value = part[part.index(after: i)...].trimmingCharacters(in: .init(charactersIn: "\" }"))
            let key = part[..<i].trimmingCharacters(in: .init(charactersIn: "\" "))
            return value.isEmpty ? String(key) : "\(key):<len \(value.count)>"
        }
        if ok {
            sdoLog.notice("sdo ok → \(fields.joined(separator: ", "), privacy: .public)")
        } else {
            sdoLog.error("sdo err → \(fields.joined(separator: ", "), privacy: .public)")
        }
    }

    static func getEndpoint() throws -> SdoEndpoint {
        sdoLog.notice("getEndpoint →")
        let payload = read(trySdoGetEndpoint())
        do { let r = try call(payload, as: SdoEndpoint.self)
            logPayload(payload, ok: true); return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func login(
        account: String, password: String, otp: String?
    ) throws -> SdoLoginOutcome {
        sdoLog.notice("login → account=\(account.prefix(3))…(len \(account.count)) otp=\(otp == nil ? "无" : "有")")
        let payload = read(trySdoLogin(account, password, otp, false))
        do { let r = try call(payload, as: SdoLoginOutcome.self)
            logPayload(payload, ok: true); return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    // MARK: 扫码 / 推送（Start/Poll/Cancel 三段式，会话句柄由后端托管）

    static func qrLoginStart() throws -> SdoQrStart {
        sdoLog.notice("qrLoginStart →")
        let payload = read(trySdoQrLoginStart())
        do { let r = try call(payload, as: SdoQrStart.self)
            sdoLog.notice("qrLoginStart ok：handle=\(r.Handle) png=\(r.QrPngBase64.count) bytes(base64)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func qrLoginPoll(handle: Int) throws -> SdoPollOutcome {
        let payload = read(trySdoQrLoginPoll(Int32(handle)))
        do { let r = try call(payload, as: SdoPollOutcome.self)
            sdoLog.notice("qrLoginPoll → State=\(r.State, privacy: .public)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func qrLoginCancel(handle: Int) {
        _ = try? call(read(trySdoQrLoginCancel(Int32(handle))), as: SdoCancelOutcome.self)
    }

    static func pushLoginStart(account: String) throws -> SdoPushStart {
        sdoLog.notice("pushLoginStart → account=\(account.prefix(3))…(len \(account.count))")
        let payload = read(trySdoPushLoginStart(account))
        do { let r = try call(payload, as: SdoPushStart.self)
            sdoLog.notice("pushLoginStart ok：handle=\(r.Handle) serial=\(r.SerialNum, privacy: .public)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func pushLoginPoll(handle: Int) throws -> SdoPollOutcome {
        let payload = read(trySdoPushLoginPoll(Int32(handle)))
        do { let r = try call(payload, as: SdoPollOutcome.self)
            sdoLog.notice("pushLoginPoll → State=\(r.State, privacy: .public)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func pushLoginCancel(handle: Int) {
        _ = try? call(read(trySdoPushLoginCancel(Int32(handle))), as: SdoCancelOutcome.self)
    }

    // MARK: 启动游戏（P4：TGT 实时换 ticket → 端点解析 → 明文参数 → wine 启动）

    static func startGame(from outcome: SdoLoginOutcome) throws -> SdoStartGameOutcome {
        sdoLog.notice("startGame → sndaId=\(outcome.SndaId.prefix(3))…(len \(outcome.SndaId.count))")
        let json = String(data: try JSONEncoder().encode(outcome), encoding: .utf8) ?? "{}"
        let payload = read(trySdoStartGame(json))
        do { let r = try call(payload, as: SdoStartGameOutcome.self)
            sdoLog.notice("startGame ok：pid=\(r.Pid)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    // MARK: 版本检查（P5 §9.1：POST {AreaPatch}/shanda_release_chs_game/{ver}）

    static func integrityCheck(deep: Bool, path: URL? = nil) throws -> SdoIntegrityOutcome {
        let gamePath = path ?? Settings.gamePath
        sdoLog.notice("integrityCheck → deep=\(deep) path=\(gamePath.path)")
        let payload = read(tryGameIntegrityCheck(gamePath.path, deep))
        do { let r = try call(payload, as: SdoIntegrityOutcome.self)
            sdoLog.notice("integrityCheck → State=\(r.State, privacy: .public) ok=\(r.Ok)/\(r.TotalListed) problems=\(r.Problems?.count ?? 0)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func repairFiles() throws -> SdoRepairOutcome {
        // 文件级并发数：UserDefaults "SDORepairConcurrency" 显式设置优先；
        // 未设置时对齐官方 GameInstaller 的 Clamp(CPU 核数, 8, 16)。
        // 下载器内部另有全局连接闸门（8）与 >256MB 文件的 Range 分段（≤8 段/文件）
        setDownloadSpeedLimit()
        let configured = UserDefaults.standard.integer(forKey: "SDORepairConcurrency")
        let concurrent: Int32
        if configured > 0 {
            concurrent = Int32(configured)
        } else {
            concurrent = Int32(max(8, min(16, ProcessInfo.processInfo.processorCount)))
        }
        sdoLog.notice("repairFiles → path=\(Settings.gamePath.path) concurrent=\(concurrent)")
        let payload = read(tryGameRepairFiles(Settings.gamePath.path, concurrent))
        do { let r = try call(payload, as: SdoRepairOutcome.self)
            sdoLog.notice("repairFiles → State=\(r.State, privacy: .public) repaired=\(r.Repaired) failed=\(r.Failed) bytes=\(r.TotalBytes)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    /// 把 Swift 设置页的「限制下载速度」（HTTPClient.maxSpeed，MB/s，0=不限）注入 C# 下载器。
    /// 原先该设置只作用于 xom 自己的 cURL 下载路径，V3 修复/全量下载不走那条路
    static func setDownloadSpeedLimit() {
        let payload = read(tryGameSetDownloadSpeedLimit(HTTPClient.maxSpeed))
        _ = try? call(payload, as: SdoCancelOutcome.self)
    }

    static func repairProgress() -> SdoRepairProgressOutcome? {
        let payload = read(tryGameRepairProgress())
        return try? call(payload, as: SdoRepairProgressOutcome.self)
    }

    /// 取消进行中的修复/全量下载（全新安装导引）：repairFiles 会以 State="cancelled" 快速返回
    static func repairCancel() throws {
        let payload = read(tryGameRepairCancel())
        do { _ = try call(payload, as: SdoCancelOutcome.self)
            sdoLog.notice("repairCancel → ok")
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func v3CheckUpdate() throws -> SdoV3PlanOutcome {
        sdoLog.notice("v3CheckUpdate → path=\(Settings.gamePath.path)")
        let payload = read(tryGameV3CheckUpdate(Settings.gamePath.path))
        do { let r = try call(payload, as: SdoV3PlanOutcome.self)
            sdoLog.notice("v3CheckUpdate → State=\(r.State, privacy: .public) current=\(r.CurrentVersion, privacy: .public) target=\(r.TargetVersion, privacy: .public) packages=\(r.Packages?.count ?? 0)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func v3Update() throws -> SdoV3UpdateOutcome {
        sdoLog.notice("v3Update → path=\(Settings.gamePath.path)")
        // 限速贯通（P1-4）：增量包下载与兜底全量下载都在 C# 侧走全局令牌桶，这里先注入当前设置
        setDownloadSpeedLimit()
        let payload = read(tryGameV3Update(Settings.gamePath.path))
        do { let r = try call(payload, as: SdoV3UpdateOutcome.self)
            sdoLog.notice("v3Update → State=\(r.State, privacy: .public) applied=\(r.PackagesApplied)")
            return r
        } catch { logPayload(payload, ok: false); throw error }
    }

    static func v3UpdateProgress() -> SdoV3ProgressOutcome? {
        let payload = read(tryGameV3UpdateProgress())
        return try? call(payload, as: SdoV3ProgressOutcome.self)
    }

    /// 取消进行中的 V3 增量更新（P0-2）：v3Update 会以 State="cancelled" 快速返回；
    /// 已完成的包保留在 patchstore 以支持续跑。粒度=停止派发新任务，当前合并中的文件完成后停。
    static func v3UpdateCancel() throws {
        let payload = read(tryGameV3UpdateCancel())
        do { _ = try call(payload, as: SdoCancelOutcome.self)
            sdoLog.notice("v3UpdateCancel → ok")
        } catch { logPayload(payload, ok: false); throw error }
    }

    /// §6.5 错误串映射：后端已是中文的直通，技术性报错换成中文说明
    private static func localized(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("not implemented") { return "该功能尚未实装，请等待后续版本" }
        if text.contains("unsupported on macOS") { return "WeGame 登录在 macOS 上不可用" }
        if text.lowercased().contains("timed out") || text.contains("超时") {
            return "连接超时，请检查网络后重试"
        }
        if text.lowercased().contains("connection") || text.lowercased().contains("network") {
            return "网络连接失败，请检查网络后重试"
        }
        return text
    }
}

// MARK: - 凭据与会话存储（§6.3：cas.sdo.com）

enum SdoCredentials {
    /// Keychain service 用 cas.sdo.com（§4.3/§6.3），与国际服 square-enix 的存储隔离
    private static let keychain = Keychain(server: "https://cas.sdo.com", protocolType: .https)

    /// 上次登录用的账号名（只记名，不记密码）
    static func rememberedAccount() -> String? {
        keychain["account"]
    }

    static func save(account: String) {
        keychain["account"] = account
    }

    static func saveSession(_ session: SdoLoginSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        let json = String(data: data, encoding: .utf8)
        // session-current 固定键：启动游戏只读这一条，Keychain 授权弹窗只弹一次
        //（按用户名分键的条目保留用于多账号扩展，读取成本高）
        keychain["session-current"] = json
        keychain["session-\(session.username)"] = json
    }

    /// 启动游戏用的当前会话（单条 Keychain 条目，含 username/sndaId/tgt/guid）
    static func currentSession() -> SdoLoginSession? {
        guard let json = keychain["session-current"],
            let data = json.data(using: .utf8),
            let session = try? JSONDecoder().decode(SdoLoginSession.self, from: data)
        else { return nil }
        return session
    }

    static func session(username: String) -> SdoLoginSession? {
        guard let json = keychain["session-\(username)"],
            let data = json.data(using: .utf8),
            let session = try? JSONDecoder().decode(SdoLoginSession.self, from: data)
        else { return nil }
        return session
    }

    /// P8-B「切换账号」：删除当前会话（按用户名分键的历史条目保留，用于多账号扩展）
    static func deleteCurrentSession() {
        removeWithLog("session-current")
    }

    /// 删除指定账号的会话分键条目
    static func deleteSession(username: String) {
        removeWithLog("session-\(username)")
    }

    /// 钥匙串删除（带诊断日志）：subscript 设 nil 会静默吞错，这里显式记录成败。
    /// Debug 本地签名构建下 SecItemDelete 会报 errSecInvalidOwnerEdit（条目 owner 是旧的
    /// 二进制，每次重编译都换），删除失败退而改写为空值——读取方解码空值等同不存在；
    /// 改写权限是有的（登录覆盖保存一直成功），正式签名构建会走正常删除路径。
    private static func removeWithLog(_ key: String) {
        do {
            try keychain.remove(key)
            sdoLog.notice("keychain remove ok：\(key, privacy: .public)")
        } catch {
            sdoLog.error(
                "keychain remove 失败 \(key, privacy: .public)：\(String(describing: error), privacy: .public)，改写为空值兜底")
            keychain[key] = ""
        }
    }

    /// 删除登录状态（会话分键）；删的是当前登录账号时同时清 session-current，
    /// 用户名记忆（记名/密码）保留。返回是否删了当前账号。
    @discardableResult
    static func removeSession(username: String) -> Bool {
        let wasCurrent = currentSession()?.username == username
        if wasCurrent { deleteCurrentSession() }
        deleteSession(username: username)
        if wasCurrent {
            sdoLog.notice("removeSession：\(username, privacy: .public) 为当前登录账号，session-current 已清")
        }
        return wasCurrent
    }

    /// 删除用户名记忆，不动登录会话——未登录态下拉的管理入口。
    /// 旧版本会把密码写进 password-<账号>，这里顺手清掉历史遗留条目。
    static func removeRememberedAccount(_ username: String) {
        var list = UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
        list.removeAll { $0 == username }
        UserDefaults.standard.set(list, forKey: "sdoKnownAccounts")
        removeWithLog("password-\(username)")
        // 自动填充名指向被删记忆时，回落到剩余记忆
        if keychain["account"] == username {
            removeWithLog("account")
        }
    }

    /// P8 演示残留清理：移除 -demoMultiAccount 注入的假会话（sndaId 带 demo- 前缀），
    /// 涉及 session-current、分键条目、sdoKnownAccounts 三处。
    /// 返回可用于恢复 session-current 的真实会话（仅当 current 被假数据覆盖时才非 nil）。
    static func purgeDemoSessions() -> SdoLoginSession? {
        let known = UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
        // session-current 是假数据时，找出首个真实会话用于恢复
        var restored: SdoLoginSession?
        if let current = currentSession(), current.sndaId.hasPrefix("demo-") {
            restored = known.compactMap { session(username: $0) }
                .first { !$0.sndaId.hasPrefix("demo-") }
            deleteCurrentSession()
        }
        let demoNames = known.filter {
            session(username: $0)?.sndaId.hasPrefix("demo-") == true
        }
        for name in demoNames { deleteSession(username: name) }
        if !demoNames.isEmpty {
            UserDefaults.standard.set(
                known.filter { !demoNames.contains($0) }, forKey: "sdoKnownAccounts")
        }
        if restored != nil || !demoNames.isEmpty {
            sdoLog.notice(
                "purgeDemoSessions：清理演示会话残留（\(demoNames.count) 个分键），恢复=\(restored?.username ?? "无", privacy: .public)")
        }
        return restored
    }

    // MARK: - 多账号（P8-B）

    /// 未登录态下拉：用户名记忆列表（sdoKnownAccounts 原始记名，不过滤会话——
    /// 会话被删后用户名记忆仍在，方便重新输入）
    static func knownAccounts() -> [String] {
        UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
    }

    /// 已登录面板 person.2：仍持有本地会话的账号列表
    static func sessionAccounts() -> [String] {
        knownAccounts().filter { session(username: $0) != nil }
    }

    static func recordAccount(_ account: String) {
        var list = UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
        if !list.contains(account) {
            list.append(account)
            UserDefaults.standard.set(list, forKey: "sdoKnownAccounts")
        }
    }

    /// 切换激活账号：把该账号的会话写回 session-current
    static func activateSession(username: String) -> SdoLoginSession? {
        guard let session = session(username: username) else { return nil }
        saveSession(session)
        return session
    }
}
