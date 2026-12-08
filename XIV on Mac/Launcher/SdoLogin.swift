//
//  SdoLogin.swift
//  XIV on Mac
//
//  CN：国服登录模型层（开发计划 §5.5/§6/附录 A）。
//  桥接 XIVLauncher.NativeAOT 的 trySdo* 导出；Keychain service 走 cas.sdo.com（§6.3）。
//

import Foundation
import KeychainAccess
import XIVLauncher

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
            throw SdoError(
                message: localized(
                    "返回了无法识别的数据格式：\(payload.prefix(200))"))
        }
    }

    private static func read(_ cString: UnsafePointer<CChar>!) -> String {
        defer { free(UnsafeMutableRawPointer(mutating: cString)) }
        return String(cString: cString)
    }

    static func getEndpoint() throws -> SdoEndpoint {
        try call(read(trySdoGetEndpoint()), as: SdoEndpoint.self)
    }

    static func login(
        account: String, password: String, otp: String?
    ) throws -> SdoLoginOutcome {
        try call(read(trySdoLogin(account, password, otp, false)), as: SdoLoginOutcome.self)
    }

    static func oneClickLogin(
        sessionKey: String, sndaId: String
    ) throws -> SdoLoginOutcome {
        try call(read(trySdoOneClickLogin(sessionKey, sndaId, false)), as: SdoLoginOutcome.self)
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

    static func loadSavedAccount() -> (account: String, password: String)? {
        guard let account = keychain["account"], let password = keychain["password-\(account)"] else {
            return nil
        }
        return (account, password)
    }

    static func save(account: String, password: String) {
        keychain["account"] = account
        keychain["password-\(account)"] = password
    }

    static func saveSession(_ session: SdoLoginSession) {
        guard let data = try? JSONEncoder().encode(session) else { return }
        keychain["session-\(session.username)"] = String(data: data, encoding: .utf8)
    }

    static func session(username: String) -> SdoLoginSession? {
        guard let json = keychain["session-\(username)"],
            let data = json.data(using: .utf8),
            let session = try? JSONDecoder().decode(SdoLoginSession.self, from: data)
        else { return nil }
        return session
    }
}
