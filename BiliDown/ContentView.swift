import SwiftUI
import UIKit

// MARK: - 状态

@MainActor
final class DownloadVM: ObservableObject {
    @Published var link = ""
    @Published var info: VideoInfo?
    @Published var page: VideoPage?
    @Published var play: PlayInfo?

    @Published var selectedHeight = 0
    @Published var selectedPageIndex = 0

    @Published var parsing = false
    @Published var downloading = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var errorText: String?
    @Published var output: URL?
    @Published var savedToPhotos = false

    private var job: Task<Void, Never>?

    nonisolated init() {}

    // MARK: 输入

    func pasteFromClipboard() {
        if let s = UIPasteboard.general.string, !s.isEmpty {
            link = s
        }
    }

    func reset() {
        info = nil; page = nil; play = nil
        output = nil; errorText = nil
        progress = 0; status = ""; savedToPhotos = false
    }

    // MARK: 解析

    func parse() {
        reset()
        job?.cancel()
        job = Task { await runParse() }
    }

    private func runParse() async {
        parsing = true
        status = "正在解析…"
        defer { parsing = false }

        do {
            let bvid = try await BiliAPI.resolve(link)
            let v = try await BiliAPI.fetchInfo(bvid: bvid)
            info = v
            guard let first = v.pages.first else { throw BiliError.noStream }
            page = first
            selectedPageIndex = 0

            let pl = try await BiliAPI.fetchPlay(bvid: bvid, cid: first.cid, qn: 127)
            play = pl
            selectedHeight = pl.heights.first ?? 0
            status = ""
        } catch {
            errorText = error.localizedDescription
            status = ""
        }
    }

    func selectPage(_ idx: Int) {
        guard let info, idx < info.pages.count else { return }
        selectedPageIndex = idx
        page = info.pages[idx]
        guard let p = page else { return }
        play = nil
        Task {
            do {
                let pl = try await BiliAPI.fetchPlay(bvid: info.bvid, cid: p.cid, qn: 127)
                self.play = pl
                self.selectedHeight = pl.heights.first ?? 0
            } catch {
                self.errorText = error.localizedDescription
            }
        }
    }

    // MARK: 下载

    func startDownload() {
        guard let info, let page, let play else { return }
        errorText = nil; output = nil; savedToPhotos = false
        downloading = true
        progress = 0
        job?.cancel()
        job = Task { await runDownload(info: info, page: page, play: play) }
    }

    private func runDownload(info: VideoInfo, page: VideoPage, play: PlayInfo) async {
        let d = Downloader.shared
        d.cleanTemp()

        do {
            guard let vs = BiliAPI.pickVideo(from: play, maxHeight: selectedHeight) else {
                throw BiliError.noStream
            }
            let asStream = BiliAPI.pickAudio(from: play)

            let vFile = d.tempFile("video.mp4")
            let aFile = d.tempFile("audio.m4a")

            status = "下载视频流…"
            try await d.download(vs.allURLs, to: vFile) { [weak self] p in
                Task { @MainActor in self?.progress = p * 0.70 }
            }

            if let a = asStream {
                status = "下载音频流…"
                try await d.download(a.allURLs, to: aFile) { [weak self] p in
                    Task { @MainActor in self?.progress = 0.70 + p * 0.15 }
                }
            }

            status = "合并音视频（不转码，水印无损）…"
            progress = 0.88

            let base = sanitize("\(info.owner) - \(info.title)")
            let out = d.tempFile(base + ".mp4")

            try await d.merge(video: vFile,
                              audio: asStream != nil ? aFile : nil,
                              title: info.title,
                              artist: info.owner,
                              output: out)

            progress = 1
            output = out
            status = "下载完成"
            downloading = false
        } catch {
            errorText = error.localizedDescription
            downloading = false
            status = ""
        }
    }

    func saveToPhotos() {
        guard let out = output else { return }
        Task {
            do {
                try await Downloader.shared.saveToPhotos(out)
                savedToPhotos = true
                status = "已存入相册"
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func sanitize(_ s: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|")
        return s.components(separatedBy: bad).joined(separator: "_")
    }

    func heightLabel(_ h: Int) -> String {
        h > 0 ? "\(h)P" : "自动"
    }
}

// MARK: - 主界面

struct ContentView: View {
    @StateObject private var vm = DownloadVM()

    private let pink = Color(red: 0.984, green: 0.447, blue: 0.600)
    private let bg = Color(white: 0.96)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 14) {
                    inputCard

                    if let info = vm.info {
                        infoCard(info)
                    }

                    if let play = vm.play {
                        qualityCard(play)
                    }

                    if vm.info != nil {
                        actionCard
                    }

                    if let err = vm.errorText {
                        errorCard(err)
                    }

                    Text("不转码 · 不裁剪 · 作者水印完整保留")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.top, 4)
                }
                .padding(16)
            }
            .background(bg.ignoresSafeArea())
            .navigationTitle("B站下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("清空") { vm.link = ""; vm.reset() }
                        .disabled(vm.downloading)
                }
            }
        }
    }

    // MARK: 输入卡

    private var inputCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("视频链接")
                .font(.subheadline.bold())

            HStack(spacing: 8) {
                TextField("粘贴 B 站链接或 BV 号", text: $vm.link)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .padding(11)
                    .background(Color(white: 0.97))
                    .cornerRadius(10)

                Button {
                    vm.pasteFromClipboard()
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundColor(.primary)
                        .padding(11)
                        .background(Color(white: 0.93))
                        .cornerRadius(10)
                }
            }

            Button {
                vm.parse()
            } label: {
                HStack(spacing: 8) {
                    if vm.parsing {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    }
                    Text(vm.parsing ? "解析中…" : "解析")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(vm.link.isEmpty ? Color(white: 0.85) : pink)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(vm.link.isEmpty || vm.parsing || vm.downloading)
        }
        .card()
    }

    // MARK: 信息卡

    private func infoCard(_ info: VideoInfo) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                CoverImage(url: info.cover)
                    .frame(width: 120, height: 76)

                VStack(alignment: .leading, spacing: 5) {
                    Text(info.title)
                        .font(.subheadline.bold())
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Label(info.owner, systemImage: "person.crop.circle")
                        .font(.caption)
                        .foregroundColor(.secondary)

                    HStack(spacing: 10) {
                        Label(dur(info.duration), systemImage: "clock")
                        Label(views(info.viewCount), systemImage: "play.rectangle")
                    }
                    .font(.caption2)
                    .foregroundColor(.secondary)
                }
                Spacer(minLength: 0)
            }

            if info.pages.count > 1 {
                Divider()
                HStack {
                    Text("分P")
                        .font(.caption.bold())
                        .foregroundColor(.secondary)
                    Picker("分P", selection: Binding(
                        get: { vm.selectedPageIndex },
                        set: { vm.selectPage($0) }
                    )) {
                        ForEach(Array(info.pages.enumerated()), id: \.offset) { i, p in
                            Text("P\(p.index) \(p.title)").tag(i)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(pink)
                    Spacer()
                }
            }
        }
        .card()
    }

    // MARK: 画质卡

    private func qualityCard(_ play: PlayInfo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("画质")
                    .font(.subheadline.bold())
                Spacer()
                Text("未登录最高 1080P")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(play.heights, id: \.self) { h in
                        Button {
                            vm.selectedHeight = h
                        } label: {
                            Text(vm.heightLabel(h))
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .background(vm.selectedHeight == h ? pink : Color(white: 0.95))
                                .foregroundColor(vm.selectedHeight == h ? .white : .primary)
                                .cornerRadius(9)
                        }
                    }
                }
            }

            if let v = BiliAPI.pickVideo(from: play, maxHeight: vm.selectedHeight) {
                Text("编码 \(v.codec.split(separator: ".").first.map { String($0) } ?? "-") · \(v.bandwidth / 1000) kbps")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .card()
    }

    // MARK: 操作卡

    private var actionCard: some View {
        VStack(spacing: 12) {
            if vm.downloading || vm.progress > 0 {
                VStack(spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(white: 0.92))
                            Capsule()
                                .fill(pink)
                                .frame(width: max(6, geo.size.width * vm.progress))
                        }
                    }
                    .frame(height: 8)

                    HStack {
                        Text(vm.status.isEmpty ? "准备中…" : vm.status)
                        Spacer()
                        Text("\(Int(vm.progress * 100))%")
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                }
            }

            Button {
                vm.startDownload()
            } label: {
                HStack(spacing: 8) {
                    if vm.downloading {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(vm.downloading ? "下载中…" : "开始下载")
                        .font(.headline)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(vm.downloading ? Color(white: 0.85) : pink)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(vm.downloading)

            if let out = vm.output {
                HStack(spacing: 10) {
                    Button {
                        vm.saveToPhotos()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: vm.savedToPhotos ? "checkmark.circle.fill" : "photo.on.rectangle")
                            Text(vm.savedToPhotos ? "已存相册" : "存入相册")
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color(white: 0.95))
                        .foregroundColor(.primary)
                        .cornerRadius(11)
                    }

                    ShareLink(item: out) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text("分享")
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                        .background(Color(white: 0.95))
                        .foregroundColor(.primary)
                        .cornerRadius(11)
                    }
                }
            }
        }
        .card()
    }

    private func errorCard(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            Text(text)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .card()
    }

    // MARK: 格式化

    private func dur(_ s: Int) -> String {
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec)
                     : String(format: "%d:%02d", m, sec)
    }

    private func views(_ n: Int) -> String {
        if n >= 10000 {
            return String(format: "%.1f万", Double(n) / 10000)
        }
        return "\(n)"
    }
}

// MARK: - 封面（B 站图有防盗链，必须带 Referer）

struct CoverImage: View {
    let url: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color(white: 0.93))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "photo")
                    .foregroundColor(Color(white: 0.65))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .task(id: url) {
            guard let url else { return }
            var r = URLRequest(url: url)
            r.setValue("https://www.bilibili.com", forHTTPHeaderField: "Referer")
            r.setValue(BiliAPI.ua, forHTTPHeaderField: "User-Agent")
            if let (d, _) = try? await URLSession.shared.data(for: r) {
                image = UIImage(data: d)
            }
        }
    }
}

// MARK: - 卡片样式

extension View {
    func card() -> some View {
        self
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white)
            .cornerRadius(16)
            .shadow(color: .black.opacity(0.05), radius: 6, y: 2)
    }
}
