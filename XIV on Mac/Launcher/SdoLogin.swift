//
//  SdoLogin.swift
//  XIV on Mac
//
//  CN：国服登录模型层（开发计划 §5.5/§6/附录 A）。
//  桥接 XIVLauncher.NativeAOT 的 trySdo* 导出；Keychain 用自家 service 名（旧 cas.sdo.com 条目不读也不删）。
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

/// 启动进度轮询（trySdoStartGame 阻塞期间 ~0.5s 一次）：
/// Phase = idle/session/endpoint/dalamud-wait/inject/launch-plain/done；
/// Retry/MaxTries = 卫月更新已失败次数与上限（1-based；日志 [DUPDATE] try n 的 n 是 0-based 序号，差 1）；
/// SkipReason = 本次跳过卫月注入回退直启的原因："" 正常注入 / "timeout" 等待超时 /
/// "update-failed" 更新失败 / "outdated" 卫月不支持当前游戏版本 / "inject-failed" 注入阶段失败
struct SdoLaunchProgressOutcome: Codable {
    let Phase: String
    let DalamudState: String
    let Retry: Int
    let MaxTries: Int
    let SkipReason: String?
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

    /// 复查第4轮 L4：otp 形参删除（Swift 侧从未传非 nil，动态密码走密码框）；
    /// 后端 trySdoLogin 的 otp 形参保留占位（ABI 不动），固定传 nil
    static func login(
        account: String, password: String
    ) throws -> SdoLoginOutcome {
        sdoLog.notice("login → account=\(account.prefix(3))…(len \(account.count))")
        let payload = read(trySdoLogin(account, password, nil, false))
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

    /// 启动进度轮询：只读后端静态快照，非阻塞级开销，可在轮询循环里直接调
    static func launchProgress() throws -> SdoLaunchProgressOutcome {
        try call(read(trySdoLaunchProgress()), as: SdoLaunchProgressOutcome.self)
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

// MARK: - 凭据与会话存储（§6.3：自家 Keychain service，不碰 cas.sdo.com）

enum SdoCredentials {
    /// 单一 Keychain 条目（键 sdo-session，version=1）里放全部国服会话：current + 按账号分键的 sessions。
    /// 动机：ad-hoc 签名下每次更新 partition_id 都变，Keychain 里每条条目都要独立过一次
    /// 授权检查；旧版 account / session-current / session-<账号> 分散存，多账号会放大成
    /// N+2 次密码弹窗。合并成一条后，无论多少账号，更新后首次启动只需授权一次。
    /// 账号名记忆（非机密）移到 UserDefaults。旧版分散条目不再读取也不删（不碰
    /// cas.sdo.com，避免将来与盛趣自己的条目重名误删），sdo-session 缺失就按空状态处理，
    /// 升级后重新登录一次即可。读失败（钥匙串被锁/授权被拒）时放弃写入而不是当空状态覆盖。
    private struct StoredState: Codable {
        var version = 1
        var current: SdoLoginSession?
        var sessions: [String: SdoLoginSession] = [:]

        private enum CodingKeys: String, CodingKey { case version, current, sessions }

        init() {}

        /// 合成 Codable 不使用属性默认值（非可选属性缺 key 直接抛错），显式 decodeIfPresent：
        /// 缺 version/sessions 的数据也能解码，避免整包被当损坏清掉
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
            current = try container.decodeIfPresent(SdoLoginSession.self, forKey: .current)
            sessions =
                try container.decodeIfPresent([String: SdoLoginSession].self, forKey: .sessions) ?? [:]
        }
    }

    /// 国服会话 Keychain：自家 service 名 + generic password（应用密码）类型，
    /// 与盛趣官方可能写入的 cas.sdo.com 条目彻底隔离（旧版用 server=cas.sdo.com 的
    /// Internet password，在钥匙串里容易和盛趣自己的条目混淆误删）
    private static let keychain = Keychain(service: "com.morikumappa.XIVonMacCN.sdo")

    /// 任意 JSON object 都能解（只探测形状，不取值）；非 object（损坏/截断）会抛错
    private struct AnyObjectProbe: Decodable {
        init(from decoder: Decoder) throws {
            struct AnyKey: CodingKey {
                var stringValue: String
                init?(stringValue: String) { self.stringValue = stringValue }
                var intValue: Int? { nil }
                init?(intValue: Int) { return nil }
            }
            _ = try decoder.container(keyedBy: AnyKey.self)
        }
    }

    private static let stateKey = "sdo-session"
    private static let rememberedAccountKey = "sdoRememberedAccount"

    /// 串行队列：读-改-写（load → mutate → save）在同一事务内完成，避免并发覆盖；
    /// UserDefaults 的账号名记忆读写也走同一队列，保证与 state 快照一致
    private static let queueKey = DispatchSpecificKey<Void>()
    private static let queue: DispatchQueue = {
        let q = DispatchQueue(label: "com.xivmac.cn.sdo-credentials")
        q.setSpecific(key: queueKey, value: ())
        return q
    }()

    private static func onQueue<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
        return try queue.sync(execute: body)
    }

    // MARK: - 账号名记忆（UserDefaults，非机密）

    /// 上次登录用的账号名（只记名，不记密码）。
    /// 空串等价不存在（清记忆/删不掉兜底留下的空值归一为 nil）
    static func rememberedAccount() -> String? {
        onQueue {
            guard let value = UserDefaults.standard.string(forKey: rememberedAccountKey),
                !value.isEmpty
            else { return nil }
            return value
        }
    }

    static func save(account: String) {
        onQueue { UserDefaults.standard.set(account, forKey: rememberedAccountKey) }
    }

    // MARK: - 会话（单条 state）

    /// 保存会话（current + 按账号分键）。返回是否成功落盘，失败时调用方应提示用户
    @discardableResult
    static func saveSession(_ session: SdoLoginSession) -> Bool {
        onQueue {
            // 读失败（被锁/授权被拒）不能当空状态写回：会把已有账号的会话全部覆盖掉
            guard var state = loadStateUnlocked() else {
                sdoLog.error("sdo-session 读取失败，本次会话未保存")
                return false
            }
            state.current = session
            state.sessions[session.username] = session
            return saveStateUnlocked(state)
        }
    }

    /// 启动游戏用的当前会话（单条 state 条目里的 current，含 username/sndaId/tgt/guid）
    static func currentSession() -> SdoLoginSession? {
        onQueue { loadStateUnlocked()?.current }
    }

    /// P8-B「切换账号」：只清当前，按用户名分键的会话保留（多账号扩展）。
    /// 返回是否成功落盘；失败时调用方应保留内存会话兜底。
    @discardableResult
    static func deleteCurrentSession() -> Bool {
        onQueue {
            guard var state = loadStateUnlocked() else { return false }
            state.current = nil
            return saveStateUnlocked(state)
        }
    }

    /// 删除登录状态；删的是当前登录账号时同时清 current。
    /// 用户名记忆（记名）保留。
    /// 返回 (wasCurrent: 是否删的是当前账号, saved: 是否成功落盘)。
    static func removeSession(username: String) -> (wasCurrent: Bool, saved: Bool) {
        onQueue {
            guard var state = loadStateUnlocked() else {
                sdoLog.error("sdo-session 读取失败，本次删除未执行")
                return (false, false)
            }
            let wasCurrent = state.current?.username == username
            if wasCurrent { state.current = nil }
            state.sessions.removeValue(forKey: username)
            let saved = saveStateUnlocked(state)
            if wasCurrent, saved {
                sdoLog.notice("removeSession：\(username, privacy: .public) 为当前登录账号，current 已清")
            }
            return (wasCurrent, saved)
        }
    }

    /// 删除用户名记忆，不动登录会话——未登录态下拉的管理入口。
    static func removeRememberedAccount(_ username: String) {
        onQueue {
            var list = UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
            list.removeAll { $0 == username }
            UserDefaults.standard.set(list, forKey: "sdoKnownAccounts")
            // 自动填充名指向被删记忆时清掉记忆
            if UserDefaults.standard.string(forKey: rememberedAccountKey) == username {
                UserDefaults.standard.set("", forKey: rememberedAccountKey)
            }
        }
    }

    // MARK: - 多账号（P8-B）

    /// 未登录态下拉：用户名记忆列表（sdoKnownAccounts 原始记名，不过滤会话——
    /// 会话被删后用户名记忆仍在，方便重新输入）
    static func knownAccounts() -> [String] {
        onQueue { UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? [] }
    }

    /// 已登录面板 person.2：仍持有本地会话的账号列表（一次读 state，不按账号逐个读 Keychain）
    static func sessionAccounts() -> [String] {
        onQueue {
            guard let state = loadStateUnlocked() else { return [] }
            return knownAccounts().filter { state.sessions[$0] != nil }
        }
    }

    static func recordAccount(_ account: String) {
        onQueue {
            var list = UserDefaults.standard.stringArray(forKey: "sdoKnownAccounts") ?? []
            if !list.contains(account) {
                list.append(account)
                UserDefaults.standard.set(list, forKey: "sdoKnownAccounts")
            }
        }
    }

    /// 切换激活账号：把该账号的会话写回 current。读/写失败返回 nil（调用方提示重试）
    static func activateSession(username: String) -> SdoLoginSession? {
        onQueue {
            guard var state = loadStateUnlocked() else { return nil }
            guard let session = state.sessions[username] else { return nil }
            state.current = session
            // 写失败不能当切换成功：current 没落盘，下次启动会回到别的账号
            guard saveStateUnlocked(state) else { return nil }
            return session
        }
    }

    // MARK: - state 读写

    /// nil = 读取失败（钥匙串被锁 / 授权被拒 / 数据版本高于本版支持）。
    /// 调用方必须放弃本次写入——把失败当空状态会用空数据覆盖掉全部账号会话。
    /// 只有条目不存在 / 空串 / 解码失败才按空状态处理（解码失败说明数据已损坏，重新登录即可恢复）。
    private static func loadStateUnlocked() -> StoredState? {
        let json: String?
        do {
            json = try keychain.get(stateKey)
        } catch {
            sdoLog.error("sdo-session 读取失败：\(String(describing: error), privacy: .public)，放弃本次读写")
            return nil
        }
        guard let json, !json.isEmpty else { return StoredState() }
        guard let data = json.data(using: .utf8) else {
            sdoLog.error("sdo-session 数据无法转 UTF-8，按空状态处理")
            return StoredState()
        }
        // 先做只读版本探测再全量解码：未来版本若是不兼容的字段形状，完整解码会抛错，
        // 不能让它落进「解码失败按空状态处理」把 v2 数据覆盖掉。
        // version 用非可选：缺键/类型不对都会让 probe 失败，落到下面的未知版本保护
        struct VersionProbe: Decodable { let version: Int }
        let probe = try? JSONDecoder().decode(VersionProbe.self, from: data)
        if let probe, probe.version > 1 {
            sdoLog.error("sdo-session 版本 \(probe.version) 高于本版支持（1），不读也不写（仅保护不覆盖）")
            return nil
        }
        if probe == nil,
            (try? JSONDecoder().decode(AnyObjectProbe.self, from: data)) != nil
        {
            // version 字段缺失或形状认不出来（未来版本改类型/结构）：只要还是 JSON object
            // 就按未知版本保护；整个解不出 object 才算真损坏，按空状态处理
            sdoLog.error("sdo-session 版本无法识别，不读也不写（仅保护不覆盖）")
            return nil
        }
        guard let state = try? JSONDecoder().decode(StoredState.self, from: data) else {
            sdoLog.error("sdo-session 解码失败，按空状态处理（数据已损坏，重新登录即可恢复）")
            return StoredState()
        }
        return state
    }

    /// 返回是否成功落盘
    @discardableResult
    private static func saveStateUnlocked(_ state: StoredState) -> Bool {
        if state.current == nil && state.sessions.isEmpty {
            return removeStateUnlocked()
        }
        do {
            let data = try JSONEncoder().encode(state)
            guard let json = String(data: data, encoding: .utf8) else {
                sdoLog.error("sdo-session 编码结果无法转 UTF-8，放弃写入")
                return false
            }
            try keychain.set(json, key: stateKey)
            return true
        } catch {
            sdoLog.error("sdo-session 写入失败：\(String(describing: error), privacy: .public)")
            return false
        }
    }

    /// 钥匙串删除（带诊断日志）：Debug 本地签名构建下 SecItemDelete 会报
    /// errSecInvalidOwnerEdit（条目 owner 是旧的二进制，每次重编译都换），
    /// 删除失败退而改写为空值——读取方把空串等同不存在；
    /// 改写权限是有的（登录覆盖保存一直成功），正式签名构建会走正常删除路径。
    private static func removeStateUnlocked() -> Bool {
        do {
            try keychain.remove(stateKey)
            sdoLog.notice("keychain remove ok：sdo-session")
            return true
        } catch {
            sdoLog.error(
                "keychain remove 失败 sdo-session：\(String(describing: error), privacy: .public)，改写为空值兜底")
            do {
                try keychain.set("", key: stateKey)
                return true
            } catch {
                return false
            }
        }
    }
}
