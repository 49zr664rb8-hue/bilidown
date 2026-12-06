import Foundation

// MARK: - 错误

enum BiliError: LocalizedError {
    case invalidLink
    case api(String)
    case network(String)
    case noStream
    case mergeFailed(String)
    case photoDenied

    var errorDescription: String? {
        switch self {
        case .invalidLink:        return "没在链接里找到 BV 号"
        case .api(let m):         return "B 站接口返回：\(m)"
        case .network(let m):     return "网络错误：\(m)"
        case .noStream:           return "没有拿到可用的视频流"
        case .mergeFailed(let m): return "合并失败：\(m)"
        case .photoDenied:        return "没有相册写入权限，请到 设置 › B站下载 中开启"
        }
    }
}

// MARK: - 模型

struct VideoPage: Identifiable, Hashable {
    let cid: Int
    let index: Int
    let title: String
    var id: Int { cid }
}

struct VideoInfo {
    let bvid: String
    let title: String
    let owner: String
    let cover: URL?
    let duration: Int
    let pages: [VideoPage]
    let viewCount: Int
}

struct Stream {
    let url: URL
    /// B 站同一路流通常会给多个 CDN 镜像，主节点不可用时依次回退
    let backups: [URL]
    let height: Int
    let codec: String
    let bandwidth: Int

    var allURLs: [URL] { [url] + backups }
}

struct PlayInfo {
    let videos: [Stream]
    let audios: [Stream]
    let qualityNames: [Int: String]

    /// 去重后的可用高度，从高到低
    var heights: [Int] {
        Array(Set(videos.map { $0.height })).sorted(by: >)
    }
}

// MARK: - 接口

enum BiliAPI {

    static let ua = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    static func request(_ url: URL) -> URLRequest {
        var r = URLRequest(url: url)
        r.setValue(ua, forHTTPHeaderField: "User-Agent")
        r.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        r.timeoutInterval = 30
        return r
    }

    static func getJSON(_ url: URL) async throws -> [String: Any] {
        do {
            let (data, resp) = try await URLSession.shared.data(for: request(url))
            if let h = resp as? HTTPURLResponse, h.statusCode != 200 {
                throw BiliError.network("HTTP \(h.statusCode)")
            }
            guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw BiliError.network("返回内容不是 JSON")
            }
            return obj
        } catch let e as BiliError {
            throw e
        } catch {
            throw BiliError.network(error.localizedDescription)
        }
    }

    static func extractBV(_ text: String) -> String? {
        guard let r = text.range(of: "BV[0-9A-Za-z]{10}", options: .regularExpression) else {
            return nil
        }
        return String(text[r])
    }

    /// 支持完整链接、b23.tv 短链、裸 BV 号
    static func resolve(_ input: String) async throws -> String {
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { throw BiliError.invalidLink }
        if let bv = extractBV(t) { return bv }

        guard let u = URL(string: t.hasPrefix("http") ? t : "https://" + t) else {
            throw BiliError.invalidLink
        }
        do {
            let (_, resp) = try await URLSession.shared.data(for: request(u))
            if let final = resp.url?.absoluteString, let bv = extractBV(final) {
                return bv
            }
        } catch {
            throw BiliError.network(error.localizedDescription)
        }
        throw BiliError.invalidLink
    }

    static func fetchInfo(bvid: String) async throws -> VideoInfo {
        guard let url = URL(string: "https://api.bilibili.com/x/web-interface/view?bvid=\(bvid)") else {
            throw BiliError.invalidLink
        }
        let obj = try await getJSON(url)
        guard (obj["code"] as? Int) == 0, let d = obj["data"] as? [String: Any] else {
            throw BiliError.api((obj["message"] as? String) ?? "未知错误")
        }

        var pages: [VideoPage] = []
        if let arr = d["pages"] as? [[String: Any]] {
            for (i, p) in arr.enumerated() {
                pages.append(VideoPage(cid: p["cid"] as? Int ?? 0,
                                       index: (p["page"] as? Int) ?? (i + 1),
                                       title: (p["part"] as? String) ?? "P\(i + 1)"))
            }
        }

        var cover: URL?
        if let pic = d["pic"] as? String {
            cover = URL(string: pic.replacingOccurrences(of: "http://", with: "https://"))
        }

        let owner = ((d["owner"] as? [String: Any])?["name"] as? String) ?? ""
        let stat = d["stat"] as? [String: Any]

        return VideoInfo(bvid: bvid,
                         title: (d["title"] as? String) ?? "未命名",
                         owner: owner,
                         cover: cover,
                         duration: (d["duration"] as? Int) ?? 0,
                         pages: pages,
                         viewCount: (stat?["view"] as? Int) ?? 0)
    }

    /// fnval=4048 取 DASH；try_look=1 让未登录状态也能拿到 1080P
    static func fetchPlay(bvid: String, cid: Int, qn: Int) async throws -> PlayInfo {
        var comps = URLComponents(string: "https://api.bilibili.com/x/player/playurl")!
        comps.queryItems = [
            URLQueryItem(name: "bvid", value: bvid),
            URLQueryItem(name: "cid", value: String(cid)),
            URLQueryItem(name: "qn", value: String(qn)),
            URLQueryItem(name: "fnval", value: "4048"),
            URLQueryItem(name: "fourk", value: "1"),
            URLQueryItem(name: "try_look", value: "1"),
        ]
        guard let url = comps.url else { throw BiliError.invalidLink }

        let obj = try await getJSON(url)
        guard (obj["code"] as? Int) == 0, let d = obj["data"] as? [String: Any] else {
            throw BiliError.api((obj["message"] as? String) ?? "未知错误")
        }

        var videos: [Stream] = []
        var audios: [Stream] = []

        if let dash = d["dash"] as? [String: Any] {
            for v in (dash["video"] as? [[String: Any]] ?? []) {
                guard let s = v["baseUrl"] as? String, let u = URL(string: s) else { continue }
                videos.append(Stream(url: u,
                                     backups: mirrors(v),
                                     height: (v["height"] as? Int) ?? 0,
                                     codec: (v["codecs"] as? String) ?? "",
                                     bandwidth: (v["bandwidth"] as? Int) ?? 0))
            }
            for a in (dash["audio"] as? [[String: Any]] ?? []) {
                guard let s = a["baseUrl"] as? String, let u = URL(string: s) else { continue }
                audios.append(Stream(url: u,
                                     backups: mirrors(a),
                                     height: 0,
                                     codec: (a["codecs"] as? String) ?? "audio",
                                     bandwidth: (a["bandwidth"] as? Int) ?? 0))
            }
        } else if let durl = d["durl"] as? [[String: Any]],
                  let first = durl.first,
                  let s = first["url"] as? String,
                  let u = URL(string: s) {
            // 老接口兜底：单文件自带音轨
            videos.append(Stream(url: u,
                                 backups: mirrors(first),
                                 height: (d["quality"] as? Int) ?? 0,
                                 codec: "mp4",
                                 bandwidth: 0))
        }

        guard !videos.isEmpty else { throw BiliError.noStream }

        var names: [Int: String] = [:]
        let qs = (d["accept_quality"] as? [Int]) ?? []
        let ns = (d["accept_description"] as? [String]) ?? []
        for (i, q) in qs.enumerated() where i < ns.count {
            names[q] = ns[i]
        }

        return PlayInfo(videos: videos, audios: audios, qualityNames: names)
    }

    /// 解析 backupUrl / backup_url 里的 CDN 镜像列表
    private static func mirrors(_ obj: [String: Any]) -> [URL] {
        var out: [URL] = []
        for key in ["backupUrl", "backup_url"] {
            guard let arr = obj[key] as? [String] else { continue }
            for s in arr {
                if let u = URL(string: s), !out.contains(u) {
                    out.append(u)
                }
            }
        }
        return out
    }

    /// 挑最合适的视频流：优先 H.264（兼容性最好），同编码取最高码率
    static func pickVideo(from play: PlayInfo, maxHeight: Int) -> Stream? {
        let pool = play.videos.filter { maxHeight <= 0 || $0.height <= maxHeight }
        guard !pool.isEmpty else { return play.videos.min { $0.height < $1.height } }
        let best = pool.max { a, b in
            if a.height != b.height { return a.height < b.height }
            return a.bandwidth < b.bandwidth
        }
        let sameHeight = pool.filter { $0.height == (best?.height ?? 0) }
        if let h264 = sameHeight.filter({ $0.codec.hasPrefix("avc1") }).max(by: { $0.bandwidth < $1.bandwidth }) {
            return h264
        }
        return best
    }

    static func pickAudio(from play: PlayInfo) -> Stream? {
        play.audios.max { $0.bandwidth < $1.bandwidth }
    }
}
