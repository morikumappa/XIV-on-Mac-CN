//
//  Frontier.swift
//  XIV on Mac
//
//  Created by Marc-Aurel Zent on 07.02.22.
//

import Cocoa
import ImageIO
import OrderedCollections
import SeeURL
import XIVLauncher

class Frontier {
    private static var squareTime: Int64 {
        Int64((Date().timeIntervalSince1970 * 1000.0).rounded())
    }

    public static let frontierURLTemplate =
        "https://launcher.finalfantasyxiv.com/v720/index.html?rc_lang={0}&time={1}"

    private static func generateReferer(lang: FFXIVLanguage) -> URL {
        let dateFormatter = DateFormatter()
        dateFormatter.timeZone = TimeZone(secondsFromGMT: 0)
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd-HH-mm"
        let time = dateFormatter.string(from: Date())
        let rcLang = lang.code.replacingOccurrences(of: "-", with: "_")
        let frontierURL =
            frontierURLTemplate
            .replacingOccurrences(of: "{0}", with: rcLang)
            .replacingOccurrences(of: "{1}", with: time)
        return URL(string: frontierURL)!
    }

    private static var referer: URL {
        generateReferer(lang: Settings.language)
    }

    private static var refererGlobal: URL {
        generateReferer(lang: FFXIVLanguage.english)
    }

    private static var headline: URL {
        let lang = Settings.language.code
        return URL(
            string:
                "https://frontier.ffxiv.com/news/headline.json?lang=\(lang)&media=pcapp&_=\(squareTime)"
        )!
    }

    private static var banner: URL {
        let lang = Settings.language.code
        return URL(
            string:
                "https://frontier.ffxiv.com/v2/topics/\(lang)/banner.json?lang=\(lang)&media=pcapp&_=\(squareTime)"
        )!
    }

    static func fetch(url: URL, accept: String? = nil, global: Bool = false)
        -> HTTPClient.Response?
    {
        let headers: OrderedDictionary = [
            "User-Agent": String(cString: getUserAgent()),
            "Accept": accept,
            "Accept-Encoding": "gzip, deflate",
            "Origin": "https://launcher.finalfantasyxiv.com",
            "Referer": (global ? refererGlobal : referer).absoluteString,
            "Connection": "Keep-Alive",
        ]
        return HTTPClient.fetch(url: url, headers: headers)
    }

    static func fetchImage(url: URL) -> NSImage? {
        // 国服图源（盛趣 CDN）不需要国际服 Origin/Referer，用轻量请求头
        guard
            let response = HTTPClient.fetch(
                url: url,
                headers: [
                    "User-Agent": String(cString: getUserAgent()),
                    "Accept-Encoding": "gzip, deflate",
                    "Connection": "Keep-Alive",
                ])
        else {
            return nil
        }
        guard response.statusCode == 200,
            let source = CGImageSourceCreateWithData(
                response.body as CFData, nil),
            let image = CGImageSourceCreateImageAtIndex(
                source, 0,
                [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else {
            return nil
        }
        return NSImage(
            cgImage: image,
            size: NSSize(width: image.width, height: image.height))
    }

    struct LoadedBanner: Identifiable {
        let id: String
        let destination: URL
        let image: NSImage
    }

    struct Gate: Codable {
        let status: Int
        let message: [String]?
        let news: [String]?
    }

    struct Login: Codable {
        let status: Int
    }

    static var gameMaintenance: Bool {
        // 盛趣无公开的世界状态 API，默认非维护；维护由 SDO 登录错误提示兜底
        return false
    }

    static var loginMaintenance: Bool {
        // 同上：国服维护状态无公开 API，交给登录流程的错误分支
        return false
    }

    typealias Info = FrontierHeadlines

    // MARK: - 国服资讯（盛趣）

    // 公告类栏目（维护/官方公告）：CategoryCode 8324–8327；新闻/活动：5309–5313
    private static let noticeCategoryCodes: Set<Int> = [8324, 8325, 8326, 8327]
    private static let categoryLabels: [Int: String] = [
        8324: "维护", 8325: "维护", 8326: "公告", 8327: "热修",
        5309: "资讯", 5310: "活动", 5311: "联动", 5312: "客服", 5313: "资讯",
    ]

    private static let sdoNewsURL =
        "https://cqnews.web.sdo.com/api/news/newsList?gameCode=ff&CategoryCode=8324,8325,8326,8327,5309,5310,5311,5312,5313&pageIndex=0&pageSize=30"
    private static let sdoBannerURL =
        "https://cqnews.web.sdo.com/api/news/newsList?gameCode=ff&CategoryCode=5203&pageIndex=0&pageSize=8"

    // 复查第5轮：原 sdoHeaders（含 Accept-Encoding: gzip）随 libcurl 链一并弃用——
    // URLSession 只在自己协商压缩时才自动解压，手写该头会拿到未解压字节导致 JSON 解码失败

    /// 复查第5轮（公告/新闻被腾讯 EdgeOne 拦截）：cqnews.web.sdo.com 启用反爬策略后，
    /// 系统 libcurl（SecureTransport 握手特征）一律被 567 拦截，同 UA/同头的 URLSession 实测 200。
    /// 新闻/横幅这一条链整体从 HTTPClient.fetch（libcurl）切到 URLSession：
    /// ephemeral（不共享缓存/cookie）+ 显式禁代理（对齐 libcurl 原行为：开不开代理都直连，
    /// 不引入「用户一开代理出口变境外 IP 又被按地区拦」的新故障）；macOS 12 目标，
    /// 不能用 14+ 才有的 proxyConfigurations。
    /// 登录/更新/下载/修包仍走 HTTPClient.fetch 或 .NET（不在本策略影响面内，不要动）。
    private static let sdoNewsSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.timeoutIntervalForRequest = 20
        config.connectionProxyDictionary = [
            kCFNetworkProxiesHTTPEnable: false,
            kCFNetworkProxiesHTTPSEnable: false,
            kCFNetworkProxiesSOCKSEnable: false,
            kCFNetworkProxiesProxyAutoConfigEnable: false,
        ]
        return URLSession(configuration: config)
    }()

    struct SdoNewsItem: Codable {
        let id: String?
        let title: String?
        let summary: String?
        let url: String?
        let date: String?
        let image: String?
        let tag: String?

        enum CodingKeys: String, CodingKey {
            case id = "Id"
            case title = "Title"
            case summary = "Summary"
            case url = "OutLink"
            case date = "PublishDate"
            case image = "HomeImagePath"
            case tag = "CategoryCode"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decodeIfPresent(String.self, forKey: .title)
            summary = try container.decodeIfPresent(
                String.self, forKey: .summary)
            url = try container.decodeIfPresent(String.self, forKey: .url)
            date = try container.decodeIfPresent(String.self, forKey: .date)
            image = try container.decodeIfPresent(
                String.self, forKey: .image)

            // Id / CategoryCode 可能是 Int 或 String
            if let idInt = try? container.decodeIfPresent(
                Int.self, forKey: .id)
            {
                id = String(idInt)
            } else {
                id = try container.decodeIfPresent(String.self, forKey: .id)
            }
            if let tagInt = try? container.decodeIfPresent(
                Int.self, forKey: .tag)
            {
                tag = String(tagInt)
            } else {
                tag = try container.decodeIfPresent(String.self, forKey: .tag)
            }
        }
    }

    private struct SdoNewsResponse: Codable {
        let Data: [SdoNewsItem]?
        let Code: String?
        let Message: String?
    }

    /// 新闻/横幅列表抓取（URLSession 通路，复查第5轮）。
    /// 仅在 backgroundWork（GCD 全局队列）里调用——信号量阻塞写法不能上主线程。
    /// 重试对齐 CN 侧 Headlines（3 次尝试、间隔 2 秒）：按单个请求重试，
    /// info/banners 内部各连发 2 个请求，重跑整个 info 会变成 6 次请求。
    /// 200 但正文不是 JSON（如验证码挑战页）不重试，直接失败返回 nil。
    private static func fetchSdoNews(_ urlString: String) -> [SdoNewsItem]? {
        guard let url = URL(string: urlString) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(String(cString: getUserAgent()), forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Keep-Alive", forHTTPHeaderField: "Connection")

        /// 跨线程结果盒子（复查第5轮 A2.2）：completion 在 URLSession 队列写、
        /// 本线程读，信号量建立先后关系；等待本身有 25s 超时兜底，极端情况下
        /// completion 迟到也只是本次按失败计，不会再有永久阻塞。
        /// 函数局部类型不能带类级 private（成员级可以），作用域天然受限
        final class NewsResultBox: @unchecked Sendable {
            private let lock = NSLock()
            private var _status = 0
            private var _body: Data?
            var status: Int { lock.lock(); defer { lock.unlock() }; return _status }
            var body: Data? { lock.lock(); defer { lock.unlock() }; return _body }
            func fill(_ s: Int, _ d: Data?) {
                lock.lock(); _status = s; _body = d; lock.unlock()
            }
        }

        for attempt in 1...3 {
            let semaphore = DispatchSemaphore(value: 0)
            let result = NewsResultBox()
            sdoNewsSession.dataTask(with: request) { data, response, _ in
                result.fill((response as? HTTPURLResponse)?.statusCode ?? 0, data)
                semaphore.signal()  // 成功/失败/超时都必须 signal 一次
            }.resume()
            // A2.1：带超时等待。completion 极端不回调（系统挂起等）时按本次失败重试，
            // 不能永久阻塞——否则 refreshingNews/loadingNews 永不复位，本会话新闻不再刷新
            let timedOut = semaphore.wait(timeout: .now() + 25) == .timedOut

            let status = timedOut ? 0 : result.status
            let body = timedOut ? nil : result.body
            guard status == 200, let body else {
                Log.warning(
                    "[SDO News] 请求失败（第 \(attempt)/3 次）: \(urlString) (status: \(status))")
                if attempt < 3 { Thread.sleep(forTimeInterval: 2) }
                continue
            }
            do {
                return try JSONDecoder().decode(SdoNewsResponse.self, from: body).Data
            } catch {
                let preview = String(data: body, encoding: .utf8)?.prefix(500) ?? "<non-utf8>"
                Log.warning("[SDO News] JSON 解码失败: \(error.localizedDescription). Body: \(preview)")
                return nil
            }
        }
        return nil
    }

    private static func sdoNewsURL(for item: SdoNewsItem) -> String {
        if let link = item.url, !link.isEmpty { return link }
        if let id = item.id {
            return "https://ff.web.sdo.com/web8/index.html#/newstab/newscont/\(id)"
        }
        return ""
    }

    /// 国服资讯主路径：盛趣新闻 API（新闻面板=资讯/活动，话题面板=公告）
    static var info: Info? {
        guard let sdoNews = fetchSdoNews(sdoNewsURL) else { return nil }
        // 横幅里的条目从新闻列表中去重（旧项目同款逻辑）
        let bannerItems = fetchSdoNews(sdoBannerURL) ?? []
        let bannerTitles = Set(bannerItems.compactMap(\.title))
        let bannerIds = Set(bannerItems.compactMap { $0.id.flatMap(Int.init) })

        var newsItems: [Info.News] = []
        var noticeItems: [Info.News] = []
        for item in sdoNews where !bannerTitles.contains(item.title ?? "") {
            if let idStr = item.id, let id = Int(idStr),
                bannerIds.contains(id)
            {
                continue
            }
            let tag: String? =
                item.tag.flatMap(Int.init).flatMap { categoryLabels[$0] }
            let news = Info.News(
                date: item.date ?? "",
                title: item.title ?? "",
                url: sdoNewsURL(for: item),
                id: item.id ?? "",
                tag: tag)
            if let code = item.tag.flatMap(Int.init),
                noticeCategoryCodes.contains(code)
            {
                noticeItems.append(news)
            } else {
                newsItems.append(news)
            }
        }
        Log.information(
            "[SDO News] 公告 \(noticeItems.count) 条，新闻 \(newsItems.count) 条"
        )
        return Info(news: newsItems, topics: noticeItems, pinned: [])
    }

    /// 国服横幅主路径：盛趣活动 Banner API（CategoryCode 5203）
    static var banners: [BannerRoot.Banner]? {
        guard let sdoBanners = fetchSdoNews(sdoBannerURL), !sdoBanners.isEmpty
        else {
            return nil
        }
        let mapped = sdoBanners.enumerated().compactMap {
            (index, item) -> BannerRoot.Banner? in
            guard let imageUrl = item.image, !imageUrl.isEmpty,
                let link = item.url
            else {
                Log.verbose(
                    "[SDO Banner] 跳过无图或无链接条目: \(item.title ?? "?")")
                return nil
            }
            return BannerRoot.Banner(
                lsbBanner: imageUrl, link: link,
                orderPriority: Int32(sdoBanners.count - index), fixOrder: nil)
        }
        return mapped.isEmpty ? nil : mapped
    }

    struct BannerRoot: Codable {
        struct Banner: Codable {
            let lsbBanner: String
            let link: String
            let orderPriority: Int32
            let fixOrder: Int32?

            enum CodingKeys: String, CodingKey {
                case lsbBanner = "lsb_banner"
                case link
                case orderPriority = "order_priority"
                case fixOrder = "fix_order"
            }

            init(
                lsbBanner: String, link: String, orderPriority: Int32,
                fixOrder: Int32?
            ) {
                self.lsbBanner = lsbBanner
                self.link = link
                self.orderPriority = orderPriority
                self.fixOrder = fixOrder
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.container(keyedBy: CodingKeys.self)
                lsbBanner = try container.decode(
                    String.self, forKey: .lsbBanner)
                link = try container.decode(String.self, forKey: .link)

                let orderPriorityString = try container.decode(
                    String.self, forKey: .orderPriority)
                orderPriority = Int32(orderPriorityString) ?? 0

                if let fixOrderString = try container.decodeIfPresent(
                    String.self, forKey: .fixOrder)
                {
                    fixOrder = Int32(fixOrderString) ?? nil
                } else {
                    fixOrder = nil
                }
            }
        }

        let banner: [Banner]
    }

    static var lodestoneURL: URL {
        // 国服对照：原 Lodestone 链接替换为国服官网。
        // 复查第5轮 P1-3：ffxiv.sdo.com 已失效（CNAME nonexist.sdo.com，443 拒绝），
        // 新闻拉不到时面板上的「访问官网」点不开；换实测 200 的官网新闻页
        URL(string: "https://ff.web.sdo.com/web8/index.html")!
    }

    /// 国际服对照源（当前未使用；若启用国际服对照模式可切回）
    static var internationalInfo: Info? {
        guard let response = fetch(url: headline), response.statusCode == 200
        else {
            return nil
        }
        let jsonDecoder = JSONDecoder()
        do {
            return try jsonDecoder.decode(Info.self, from: response.body)
        } catch {
            Log.warning("Could not decode Frontier headlines: \(error)")
            return nil
        }
    }

    /// 国际服对照横幅源（当前未使用）
    static var internationalBanners: [BannerRoot.Banner]? {
        guard let response = fetch(url: banner), response.statusCode == 200
        else {
            return nil
        }
        let jsonDecoder = JSONDecoder()
        do {
            let bannerRoot = try jsonDecoder.decode(
                BannerRoot.self, from: response.body)
            return bannerRoot.banner.sorted {
                if let fixOrder0 = $0.fixOrder, let fixOrder1 = $1.fixOrder {
                    return fixOrder0 > fixOrder1
                }
                if $0.fixOrder != nil {
                    return true
                }
                if $1.fixOrder != nil {
                    return false
                }
                return $0.orderPriority > $1.orderPriority
            }
        } catch {
            Log.warning("Could not decode Frontier banners: \(error)")
            return nil
        }
    }
}
