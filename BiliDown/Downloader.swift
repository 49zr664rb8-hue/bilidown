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

    func download(_ url: URL,
                  to dest: URL,
                  progress: @escaping (Double) -> Void) async throws {

        var req = URLRequest(url: url)
        req.setValue(BiliAPI.ua, forHTTPHeaderField: "User-Agent")
        req.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
        req.timeoutInterval = 60

        let (bytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, http.statusCode == 200 else {
            throw BiliError.network("视频流返回异常")
        }
        let total = max(http.expectedContentLength, 0)

        try? FileManager.default.removeItem(at: dest)
        FileManager.default.createFile(atPath: dest.path, contents: nil)
        let fh = try FileHandle(forWritingTo: dest)
        defer { try? fh.close() }

        var buf = Data()
        buf.reserveCapacity(262_144)
        var got: Int64 = 0
        var lastReport = Date()

        for try await byte in bytes {
            buf.append(byte)
            if buf.count >= 262_144 {
                try fh.write(contentsOf: buf)
                got += Int64(buf.count)
                buf.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastReport) > 0.2 {
                    lastReport = Date()
                    if total > 0 {
                        progress(min(Double(got) / Double(total), 0.999))
                    }
                }
            }
        }
        if !buf.isEmpty {
            try fh.write(contentsOf: buf)
            got += Int64(buf.count)
        }
        guard got > 1024 else { throw BiliError.network("下载内容为空") }
        progress(1)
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
