import AppKit
import FlashPillCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class CompressionWindow: NSObject, ObservableObject, NSWindowDelegate {
    enum Mode { case standard, configure, quick }
    @Published private(set) var source: CompressionSource?
    @Published private(set) var directory = FileManager.default.homeDirectoryForCurrentUser
    @Published private(set) var loading = false
    @Published private(set) var fraction: Double?
    @Published private(set) var stopping = false
    @Published private(set) var output: SavedClip?
    @Published private(set) var message: String?
    @Published var preset: CompressionPreset = .balanced { didSet { resetResult() } }
    @Published var codec: VideoCodecOption = .hevc { didSet { resetResult() } }
    @Published var target = "50" { didSet { resetResult() } }
    private var task: Task<Void, Never>?
    private var panel: NSWindow?
    private var generation = UUID()
    private var didSave: ((SavedClip) -> Void)?
    private var quitting = false
    var busy: Bool { fraction != nil }
    var canReceiveService: Bool { !busy && !loading && !quitting && panel?.attachedSheet == nil }
    private var useOriginalFolder = false


    var estimate: Result<CompressionPlan, Error>? {
        guard let source else { return nil }
        return Result { try VideoCompressor.plan(for: source, preset: preset,
            targetMB: Double(target.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) ?? 0,
            codec: codec) }
    }

    func show(_ url: URL?, folder: URL, mode: Mode = .standard, saved: @escaping (SavedClip) -> Void) {
        if panel == nil {
            let host = NSHostingController(rootView: CompressionView(model: self))
            let window = NSWindow(contentViewController: host)
            window.title = "FlashPill · 视频压缩"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            panel = window
        }
        panel?.deminiaturize(nil)
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if busy || panel?.attachedSheet != nil {
            if url != nil { message = "已有视频正在压缩。完成或取消后，请重新选择。" }
            return
        }
        if loading, url != nil {
            // A new selection replaces the one still being inspected instead of leaving stale info.
            task?.cancel()
            task = nil
            loading = false
        }
        didSave = saved
        if let url {
            useOriginalFolder = mode == .configure
            directory = useOriginalFolder ? url.deletingLastPathComponent() : folder
            load(url)
        } else if source == nil {
            useOriginalFolder = false
            directory = folder
            chooseVideo()
        }
    }

    func chooseVideo() {
        guard !busy, let panel, panel.attachedSheet == nil else { return }
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .mpeg4Movie]
        picker.prompt = "选择视频"
        picker.beginSheetModal(for: panel) { [weak self] result in
            if result == .OK, let url = picker.url { self?.load(url) }
        }
    }

    func chooseDirectory() {
        guard !busy, let panel else { return }
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.directoryURL = directory
        picker.prompt = "保存到这里"
        picker.beginSheetModal(for: panel) { [weak self] result in
            if result == .OK, let url = picker.url {
                self?.useOriginalFolder = false
                self?.directory = url
                self?.resetResult()
            }
        }
    }

    func load(_ url: URL) {
        guard !busy, !loading else { return }
        if useOriginalFolder { directory = url.deletingLastPathComponent() }
        task?.cancel()
        generation = UUID()
        loading = true
        source = nil
        resetResult()
        task = Task {
            do {
                let info = try await VideoCompressor.inspect(url)
                guard !Task.isCancelled else { return }
                if info.hdr { codec = .hevc }
                source = info
            } catch {
                guard !Task.isCancelled else { return }
                message = "无法读取这段视频，请确认文件已下载到本机且可用 QuickTime 播放。"
            }
            loading = false
            task = nil
        }
    }

    private func resetResult() { output = nil; message = nil }

    func start() {
        guard !busy, let source, case .success(let plan) = estimate else { return }
        generation = UUID()
        let token = generation, folder = directory
        resetResult()
        fraction = 0
        task = Task(priority: .utility) {
            do {
                let url = try await VideoCompressor.compress(source, plan: plan, directory: folder) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.generation == token, let current = self.fraction else { return }
                        self.fraction = max(value, current)
                    }
                }
                let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let clip = SavedClip(url: url, durationSeconds: source.duration, fileSizeBytes: Int64(size))
                message = nil
                output = clip
                didSave?(clip)
            } catch {
                message = Task.isCancelled ? "已取消，原视频未改动。" : error.localizedDescription
            }
            fraction = nil
            stopping = false
            task = nil
            if quitting { NSApp.reply(toApplicationShouldTerminate: true) }
        }
    }

    func cancel() { stopping = true; task?.cancel() }

    /// Finder's one-click service sends no window and takes no focus, but any window already
    /// open must switch to this file so it never shows another video's details.
    func compressInBackground(_ url: URL, done: @escaping @MainActor (SavedClip) -> Void,
                              failed: @escaping @MainActor (String) -> Void) {
        guard canReceiveService else {
            failed("闪回胶囊正在处理其他视频，请稍等片刻再试。")
            return
        }
        generation = UUID()
        let token = generation
        useOriginalFolder = true
        directory = url.deletingLastPathComponent()
        source = nil
        resetResult()
        loading = true
        fraction = 0
        task = Task(priority: .utility) {
            do {
                let info = try await VideoCompressor.inspect(url)
                guard !Task.isCancelled else { return }
                source = info
                loading = false
                let plan = try VideoCompressor.plan(for: info, preset: .balanced, codec: .hevc)
                let output = try await VideoCompressor.compress(info, plan: plan,
                    directory: url.deletingLastPathComponent()) { [weak self] value in
                    Task { @MainActor in
                        guard let self, self.generation == token, let current = self.fraction else { return }
                        self.fraction = max(value, current)
                    }
                }
                let size = try output.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                let clip = SavedClip(url: output, durationSeconds: info.duration,
                    fileSizeBytes: Int64(size))
                fraction = nil
                loading = false
                task = nil
                if generation == token {
                    self.output = clip
                    done(clip)
                }
            } catch {
                fraction = nil
                loading = false
                task = nil
                if generation == token {
                    failed(error is CancellationError ? "已取消压缩，原视频未改动。" : error.localizedDescription)
                }
            }
        }
    }

    func shouldTerminate() -> NSApplication.TerminateReply {
        guard busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "视频正在压缩，要取消并退出吗？"
        alert.informativeText = "退出会丢弃本次未完成的压缩和未保存的回放，原视频不受影响。"
        alert.addButton(withTitle: "继续压缩")
        alert.addButton(withTitle: "取消压缩并退出")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        guard busy else { return .terminateNow }
        quitting = true
        cancel()
        return .terminateLater
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if busy { sender.miniaturize(nil); return false }
        task?.cancel(); task = nil; loading = false
        source = nil; resetResult()
        return true
    }
}

private struct CompressionView: View {
    @ObservedObject var model: CompressionWindow
    @State private var targeted = false
    private let coral = Color(red: 0.87, green: 0.24, blue: 0.15)
    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .decimal) }
    private func resolution(_ w: Int, _ h: Int) -> String { model.source?.rotated == true ? "\(h) × \(w)" : "\(w) × \(h)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(spacing: 13) {
                Image(systemName: targeted ? "arrow.down.circle.fill" : "film.stack")
                    .font(.system(size: 23)).foregroundStyle(coral)
                    .frame(width: 48, height: 48).background(coral.opacity(0.11), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 5) {
                    Text(model.source?.url.lastPathComponent ?? (model.loading ? "正在读取视频…" : "拖入相机视频"))
                        .font(.headline).lineLimit(1).truncationMode(.middle)
                    if let s = model.source {
                        Text("\(resolution(s.width, s.height)) · \(s.fps, specifier: "%.2f") fps · \(BufferStats.formatDuration(s.duration)) · \(s.hdr ? "HDR · " : "")\(s.hasAudio ? "有声" : "无声")")
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    } else { Text("支持 MP4、MOV、M4V，也可以直接拖到胶囊上").font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 4)
                Button(model.source == nil ? "选择视频…" : "更换…", action: model.chooseVideo).disabled(model.busy || model.loading)
            }
            VStack(alignment: .leading, spacing: 13) {
                Picker("压缩方式", selection: $model.preset) {
                    ForEach(CompressionPreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
                HStack(spacing: 10) {
                    Text("编码").foregroundStyle(.secondary)
                    Picker("编码", selection: $model.codec) {
                        Text("HEVC · 小体积").tag(VideoCodecOption.hevc)
                        Text("H.264 · 易分享").tag(VideoCodecOption.h264)
                    }.labelsHidden().frame(width: 154).disabled(model.source?.hdr == true)
                    Spacer()
                    if model.preset == .custom {
                        Text("不超过").foregroundStyle(.secondary)
                        TextField("50", text: $model.target).textFieldStyle(.roundedBorder).frame(width: 72)
                        Text("MB")
                    } else {
                        Text(model.preset == .high ? "原分辨率优先" : model.preset == .balanced ? "最高 1080p" : "最高 720p")
                            .foregroundStyle(.secondary)
                    }
                }.frame(height: 26)
            }.disabled(model.busy || model.loading)
            VStack(alignment: .leading, spacing: 9) {
                HStack(alignment: .center) {
                    metric("原片", model.source.map { size($0.bytes) } ?? "—")
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    Spacer()
                    if let clip = model.output {
                        metric("实际大小", size(clip.fileSizeBytes))
                    } else if case .success(let plan) = model.estimate {
                        metric("预计大小", "≈ " + size(plan.estimatedBytes))
                    } else { metric("预计大小", "—") }
                    Spacer()
                    if let s = model.source, case .success(let plan) = model.estimate {
                        let bytes = model.output?.fileSizeBytes ?? plan.estimatedBytes
                        let saving = 100 * (1 - Double(bytes) / Double(s.bytes))
                        Text(saving > 0 ? (saving > 99 ? "减小 >99%" : String(format: "减小 %.0f%%", saving)) : (model.output == nil ? "可能变大" : "未减小"))
                            .font(.callout.bold()).foregroundStyle(saving > 0 ? Color.green : Color.orange)
                    }
                }
                if case .success(let plan) = model.estimate {
                    Text("MP4  ·  \(resolution(plan.width, plan.height))  ·  目标 \(Double(plan.videoBitrate) / 1e6, specifier: "%.2f") Mbps  ·  \(plan.audioBitrate > 0 ? "首条音轨 → AAC" : "无音轨")")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                } else { Text("选择视频后显示输出参数").font(.callout).foregroundStyle(.secondary) }
            }.padding(16).background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            HStack {
                Label("另存到", systemImage: "folder").foregroundStyle(.secondary)
                Text(model.directory.lastPathComponent).lineLimit(1).truncationMode(.middle).help(model.directory.path)
                Spacer()
                Button("更改…", action: model.chooseDirectory).disabled(model.busy || model.loading)
            }
            Spacer(minLength: 0)
            if let message = model.message { Text(message).foregroundStyle(.orange).font(.callout).lineLimit(2) }
            else if case .failure(let error) = model.estimate { Text(error.localizedDescription).foregroundStyle(.orange).font(.callout) }
            else if let output = model.output { Text("已保存 · " + output.url.lastPathComponent).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            else { Text(model.busy ? "可最小化到后台继续压缩，录屏独立运行。" : "本机处理，不覆盖原片。预估值仅供参考，指定大小会在保存前核验。")
                    .font(.callout).foregroundStyle(.secondary) }
            Divider()
            HStack {
                if let progress = model.fraction {
                    ProgressView(value: progress).progressViewStyle(.linear)
                    Text("\(Int(progress * 100))%").monospacedDigit().frame(width: 48)
                    Button(model.stopping ? "取消中…" : "取消压缩", action: model.cancel).disabled(model.stopping)
                } else if let output = model.output {
                    Button("播放") { NSWorkspace.shared.open(output.url) }
                    Button("复制文件") { NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([output.url as NSURL]) }
                    Spacer()
                    Button("在访达中显示") { NSWorkspace.shared.activateFileViewerSelecting([output.url]) }.buttonStyle(.borderedProminent)
                } else {
                    Text("保留帧时序和画面方向").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("开始压缩", action: model.start).buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction).disabled((try? model.estimate?.get()) == nil)
                }
            }.controlSize(.large).frame(height: 32)
        }
        .padding(22).frame(width: 565, height: 456).tint(coral)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(targeted ? coral : .clear, lineWidth: 3))
        .dropDestination(for: URL.self) { urls, _ in
            guard !model.busy, !model.loading, let url = MovieSelection.single(urls) else { return false }
            model.load(url); return true
        } isTargeted: { targeted = $0 && !model.busy }
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title2.weight(.semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.68)
        }.frame(minWidth: 120, alignment: .leading)
    }
}
