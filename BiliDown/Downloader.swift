import Foundation
import AVFoundation
import Photos
import UIKit

/// 下载 → 合并 → 存相册。全程 -c copy 语义：只搬运、不重编码，作者水印原样保留。
final class Downloader {

    static let shared = Downloader()
    private init() {}

    // MARK: - 临时目录

    func workDir() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("BiliDown", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func tempFile(_ name: String) -> URL {
        workDir().appendingPathComponent(name)
    }

    // MARK: - 下载单个流

    /// 用系统级 URLSessionDownloadTask 下载。
    /// 逐字节读取的 AsyncBytes 在几百 MB 的视频上会让消费速度跟不上网络，
    /// CDN 判定连接停滞后重置，表现为 "The network connection was lost"(-1005)。
    func download(_ candidates: [URL],
                  to dest: URL,
                  progress: @escaping (Double) -> Void) async throws {

        guard !candidates.isEmpty else { throw BiliError.noStream }

        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 120          // 单次请求最长等待
        cfg.timeoutIntervalForResource = 7200        // 整个资源最长 2 小时
        cfg.waitsForConnectivity = true
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 4
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }

        var lastDetail = "未知错误"

        // 依次尝试主节点和各个 CDN 镜像，每个节点给两次机会
        for (idx, url) in candidates.enumerated() {
            for attempt in 1...2 {
                if idx > 0 || attempt > 1 {
                    progress(0)
                    try? await Task.sleep(nanoseconds: 800_000_000)
                }

                var req = URLRequest(url: url)
                req.setValue(BiliAPI.ua, forHTTPHeaderField: "User-Agent")
                req.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
                req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")

                do {
                    let delegate = ProgressDelegate(onProgress: progress)
                    let (tmp, resp) = try await session.download(for: req, delegate: delegate)

                    guard let http = resp as? HTTPURLResponse else {
                        lastDetail = "无 HTTP 响应"
                        continue
                    }
                    guard http.statusCode == 200 else {
                        lastDetail = "HTTP \(http.statusCode)"
                        continue
                    }

                    let attrs = try? FileManager.default.attributesOfItem(atPath: tmp.path)
                    let size = (attrs?[.size] as? Int64) ?? 0
                    guard size > 1024 else {
                        lastDetail = "内容为空 \(size)B"
                        continue
                    }

                    try? FileManager.default.removeItem(at: dest)
                    try FileManager.default.moveItem(at: tmp, to: dest)
                    progress(1)
                    return
                } catch {
                    let ns = error as NSError
                    lastDetail = "\(ns.domain)#\(ns.code) \(ns.localizedDescription)"
                }
            }
        }

        throw BiliError.network("\(lastDetail)（已试 \(candidates.count) 个节点）")
    }

    // MARK: - 合并（passthrough，不重编码）

    func merge(video: URL,
               audio: URL?,
               title: String,
               artist: String,
               output: URL) async throws {

        let vAsset = AVURLAsset(url: video)
        let comp = AVMutableComposition()

        let vTracks = try await vAsset.loadTracks(withMediaType: .video)
        guard let vTrack = vTracks.first else {
            throw BiliError.mergeFailed("读不到视频轨，可能是流格式不受支持")
        }
        let vDur = try await vAsset.load(.duration)
        guard let cv = comp.addMutableTrack(withMediaType: .video,
                                           preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw BiliError.mergeFailed("无法创建视频轨")
        }
        try cv.insertTimeRange(CMTimeRange(start: .zero, duration: vDur), of: vTrack, at: .zero)

        let tf = try await vTrack.load(.preferredTransform)
        if !tf.isIdentity { cv.preferredTransform = tf }

        if let aURL = audio {
            let aAsset = AVURLAsset(url: aURL)
            if let aTrack = try await aAsset.loadTracks(withMediaType: .audio).first {
                let aDur = try await aAsset.load(.duration)
                if let ca = comp.addMutableTrack(withMediaType: .audio,
                                                 preferredTrackID: kCMPersistentTrackID_Invalid) {
                    let d = CMTimeMinimum(aDur, vDur)
                    try? ca.insertTimeRange(CMTimeRange(start: .zero, duration: d),
                                            of: aTrack, at: .zero)
                }
            }
        }

        try? FileManager.default.removeItem(at: output)

        guard let export = AVAssetExportSession(asset: comp,
                                                presetName: AVAssetExportPresetPassthrough) else {
            throw BiliError.mergeFailed("无法创建导出会话")
        }
        export.outputURL = output
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.metadata = [
            metaItem(.commonKeyTitle, title),
            metaItem(.commonKeyArtist, artist),
            metaItem(.commonKeyAuthor, artist),
        ]

        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            export.exportAsynchronously { c.resume() }
        }

        guard export.status == .completed else {
            throw BiliError.mergeFailed(export.error?.localizedDescription ?? "导出被中断")
        }
    }

    private func metaItem(_ key: AVMetadataKey, _ value: String) -> AVMetadataItem {
        let m = AVMutableMetadataItem()
        m.keySpace = .common
        m.key = key.rawValue as NSString
        m.value = value as NSString
        return m
    }

    // MARK: - 存相册

    func saveToPhotos(_ url: URL) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw BiliError.photoDenied }

        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url)
        }
    }

    func cleanTemp() {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: workDir(),
                                                   includingPropertiesForKeys: nil) {
            for i in items { try? fm.removeItem(at: i) }
        }
    }
}

/// 上报下载进度，供 URLSession.download(for:delegate:) 使用
final class ProgressDelegate: NSObject, URLSessionTaskDelegate, URLSessionDownloadDelegate {

    private let onProgress: (Double) -> Void
    private var lastReport = Date.distantPast

    init(onProgress: @escaping (Double) -> Void) {
        self.onProgress = onProgress
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let now = Date()
        guard now.timeIntervalSince(lastReport) > 0.15 else { return }
        lastReport = now
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        onProgress(min(max(p, 0), 0.999))
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        // 由 download(for:delegate:) 的返回值处理，这里无需动作
    }
}
