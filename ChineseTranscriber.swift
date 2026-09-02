import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

func transcriptionTextForMetrics(_ rawText: String, format: String) -> String {
    guard format == "srt" || format == "vtt" else { return rawText }
    return rawText.components(separatedBy: .newlines).compactMap { line in
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("-->"),
              trimmed.range(of: #"^\d+$"#, options: .regularExpression) == nil,
              trimmed.uppercased() != "WEBVTT",
              !trimmed.uppercased().hasPrefix("NOTE "),
              !trimmed.uppercased().hasPrefix("STYLE"),
              !trimmed.uppercased().hasPrefix("REGION") else { return nil }
        return line.replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
    }.joined(separator: "\n")
}

enum OperationWatchdog {
    static let installSeconds: TimeInterval = 300
    static let transcriptionSeconds: TimeInterval = 600
    static let checkInterval: TimeInterval = 5
}

final class ProcessActivityTracker {
    private let lock = NSLock()
    private var lastOutputAt = Date()
    private var watchdogFired = false

    func touch() {
        lock.lock(); lastOutputAt = Date(); lock.unlock()
    }

    var idleSeconds: TimeInterval {
        lock.lock(); defer { lock.unlock() }
        return Date().timeIntervalSince(lastOutputAt)
    }

    func markWatchdogFired() {
        lock.lock(); watchdogFired = true; lock.unlock()
    }

    var didFireWatchdog: Bool {
        lock.lock(); defer { lock.unlock() }
        return watchdogFired
    }
}

enum ASREngine: String, CaseIterable, Identifiable {
    case qwen17 = "qwen-1.7"
    case qwen06 = "qwen-0.6"
    case funASR = "funasr"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .qwen17: return "Qwen3-ASR 1.7B（高准确度）"
        case .qwen06: return "Qwen3-ASR 0.6B（速度优先）"
        case .funASR: return "Fun-ASR Nano"
        }
    }
    var supportsSubtitles: Bool { self != .funASR }
}

enum RecognitionLanguage: String, CaseIterable, Identifiable {
    case automatic, chinese, cantonese, english, japanese, korean
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "自动识别"
        case .chinese: return "中文（普通话）"
        case .cantonese: return "粤语"
        case .english: return "English"
        case .japanese: return "日本語"
        case .korean: return "한국어"
        }
    }

    static func supported(by engine: ASREngine) -> [RecognitionLanguage] {
        engine == .funASR
            ? [.automatic, .chinese, .cantonese, .english, .japanese]
            : [.automatic, .chinese, .cantonese, .english, .japanese, .korean]
    }

    func argument(for engine: ASREngine) -> String? {
        if self == .automatic { return nil }
        if engine == .funASR {
            switch self {
            case .chinese, .cantonese: return "中文"
            case .english: return "英文"
            case .japanese: return "日文"
            default: return nil
            }
        }
        switch self {
        case .chinese, .cantonese: return "Chinese"
        case .english: return "English"
        case .japanese: return "Japanese"
        case .korean: return "Korean"
        case .automatic: return nil
        }
    }
}

#if !TESTING
@main
struct ChineseTranscriberApp: App {
    var body: some Scene {
        WindowGroup("我把你说的话捡起来了") {
            ContentView().frame(minWidth: 760, minHeight: 620)
        }
    }
}
#endif

struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var inputURL: URL?
    @State private var outputDirectory = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    @State private var engine: ASREngine = .qwen17
    @State private var format = "txt"
    @State private var language: RecognitionLanguage = .automatic
    @State private var isRunning = false
    @State private var cancelRequested = false
    @State private var currentTask: Process?
    @State private var status = "拖入、选择或粘贴一个音频/视频文件。"
    @State private var log = ""
    @State private var progress = 0.0
    @State private var elapsedSeconds = 0.0
    @State private var audioDuration: Double?
    @State private var characterSpeed: Double?
    @State private var elapsedTimer: Timer?
    @State private var modelCommand = ""
    @State private var speedReadInFlight = false
    @State private var progressScanTail = ""
    @State private var tracksCharacterSpeed = false
    @State private var isImportingFile = false
    @State private var watchdogTimer: Timer?
    @State private var isModelReady = false

    private let acceptedExtensions = [
        "mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aiff", "aif", "caf", "wma", "amr",
        "mp4", "m4v", "mov", "mkv", "webm", "3gp", "mpeg", "mpg", "ts"
    ]
    private var supportDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("中文语音转写")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("我把你说的话捡起来了").font(.system(size: 28, weight: .bold))
            Text("你把话扔在空气里，我们捞回来打成字。本地识别，不上传音频。")
                .foregroundStyle(.secondary)

            HStack {
                Picker("识别模型", selection: engineBinding) {
                    ForEach(ASREngine.allCases) { Text($0.title).tag($0) }
                }.frame(width: 300).disabled(isRunning)
                Button("一键安装/修复当前模型", action: installSelectedModel)
                    .disabled(isRunning)
                Text(isModelReady ? "已就绪" : "未安装完整")
                    .font(.caption).foregroundStyle(isModelReady ? .green : .orange)
            }

            HStack {
                TextField("模型命令：help、status、install qwen-1.7 / qwen-0.6 / funasr", text: $modelCommand)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(executeModelCommand)
                    .disabled(isRunning)
                Button("执行", action: executeModelCommand).disabled(isRunning)
            }

            GroupBox("源文件") {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(inputURL?.lastPathComponent ?? "将音频/视频拖到此窗口")
                            .fontWeight(inputURL == nil ? .regular : .semibold)
                        Text(inputURL?.path ?? "支持 mp3、m4a、wav、aac、flac、mp4、mov 等格式")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("选择文件…", action: chooseInput).disabled(isRunning)
                    Button("粘贴文件", action: pasteFile).disabled(isRunning)
                    Button("清除", action: clearInput).disabled(inputURL == nil || isRunning)
                }.padding(6)
            }.onDrop(of: [.fileURL], isTargeted: nil, perform: handleDrop)

            HStack(spacing: 16) {
                Picker("语言", selection: $language) {
                    ForEach(RecognitionLanguage.supported(by: engine)) { Text($0.title).tag($0) }
                }.frame(width: 180).disabled(isRunning)
                Picker("导出格式", selection: $format) {
                    Text("纯文本 TXT").tag("txt")
                    if engine.supportsSubtitles {
                        Text("字幕 SRT").tag("srt")
                        Text("字幕 VTT").tag("vtt")
                    }
                }.frame(width: 180).disabled(isRunning)
            }

            HStack {
                Text("保存位置：\(outputDirectory.path)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("更改位置…", action: chooseOutput).disabled(isRunning)
            }

            HStack {
                Button(isRunning ? "处理中…" : "开始转写", action: transcribe)
                    .buttonStyle(.borderedProminent)
                    .disabled(inputURL == nil || isRunning || !isModelReady)
                if isRunning { Button("取消", role: .destructive, action: cancelCurrentOperation) }
                Button("打开输出目录") { NSWorkspace.shared.open(outputDirectory) }
            }

            Divider()
            Text(status).fontWeight(.medium)
            if isRunning || progress > 0 {
                VStack(alignment: .leading, spacing: 7) {
                    if progress > 0 { ProgressView(value: progress) } else { ProgressView() }
                    HStack {
                        Text(progress > 0 ? "进度 \(Int(progress * 100))%" : "正在准备或识别")
                        Spacer()
                        Text("已用时 \(durationText(elapsedSeconds))")
                        if let audioDuration, elapsedSeconds > 0, progress > 0 {
                            Text("处理速度 \(String(format: "%.2f", audioDuration * progress / elapsedSeconds))×")
                        }
                    }.font(.caption).foregroundStyle(.secondary)
                    if tracksCharacterSpeed || characterSpeed != nil {
                        Text("实时文字输出速度：\(String(format: "%.1f", characterSpeed ?? 0)) 字/秒")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            ScrollView {
                Text(log.isEmpty ? "运行日志会显示在这里。" : log)
                    .font(.system(.caption, design: .monospaced))
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }.padding(10).background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }.padding(24)
            .onAppear {
                cleanupStaleInputCache()
                refreshModelReadiness()
            }
            .onChange(of: format) { _ in refreshModelReadiness() }
            .onChange(of: scenePhase) { phase in
                if phase == .active { refreshModelReadiness() }
            }
            .onDisappear {
                if isRunning { cancelCurrentOperation() }
                removeCachedInput(inputURL)
            }
    }

    private var engineBinding: Binding<ASREngine> {
        Binding(get: { engine }, set: changeEngine)
    }

    private func changeEngine(_ newEngine: ASREngine) {
        engine = newEngine
        if !newEngine.supportsSubtitles { format = "txt" }
        if !RecognitionLanguage.supported(by: newEngine).contains(language) { language = .automatic }
        refreshModelReadiness()
    }

    private func refreshModelReadiness() {
        let fm = FileManager.default
        switch engine {
        case .qwen17:
            isModelReady = fm.isExecutableFile(atPath: supportDirectory.appendingPathComponent("Runtimes/qwen/bin/mlx-qwen3-asr").path)
                && qwenSnapshotReady(at: supportDirectory.appendingPathComponent("Models/Qwen3-ASR-1.7B"))
                && (format == "txt" || qwenSnapshotReady(at: supportDirectory.appendingPathComponent("Models/Qwen3-ForcedAligner-0.6B")))
        case .qwen06:
            isModelReady = fm.isExecutableFile(atPath: supportDirectory.appendingPathComponent("Runtimes/qwen/bin/mlx-qwen3-asr").path)
                && qwenSnapshotReady(at: supportDirectory.appendingPathComponent("Models/Qwen3-ASR-0.6B"))
                && (format == "txt" || qwenSnapshotReady(at: supportDirectory.appendingPathComponent("Models/Qwen3-ForcedAligner-0.6B")))
        case .funASR:
            let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models/Fun-ASR-Nano")
            let installed = supportDirectory.appendingPathComponent("Models/Fun-ASR-Nano")
            let vad = supportDirectory.appendingPathComponent("Models/fsmn-vad")
            isModelReady = fm.isExecutableFile(atPath: supportDirectory.appendingPathComponent("Runtimes/funasr/bin/python").path)
                && (bundled.map(funSnapshotReady) == true || funSnapshotReady(installed))
                && vadSnapshotReady(vad)
        }
    }

    private func file(_ url: URL, hasAtLeast minimumBytes: Int64) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return false }
        return size.int64Value >= minimumBytes
    }

    private func qwenSnapshotReady(at directory: URL) -> Bool {
        let fm = FileManager.default
        let required = [
            "config.json", "generation_config.json", "preprocessor_config.json", "tokenizer_config.json",
            "chat_template.json", "merges.txt", "vocab.json"
        ]
        guard required.allSatisfy({ file(directory.appendingPathComponent($0), hasAtLeast: 1) }) else { return false }
        let singleWeights = directory.appendingPathComponent("model.safetensors")
        if file(singleWeights, hasAtLeast: 1_000_000) { return true }
        let indexURL = directory.appendingPathComponent("model.safetensors.index.json")
        guard let data = try? Data(contentsOf: indexURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let weightMap = json["weight_map"] as? [String: String] else { return false }
        let shards = Set(weightMap.values)
        return !shards.isEmpty && shards.allSatisfy {
            fm.fileExists(atPath: directory.appendingPathComponent($0).path)
                && file(directory.appendingPathComponent($0), hasAtLeast: 1_000_000)
        }
    }

    private func funSnapshotReady(_ directory: URL) -> Bool {
        file(directory.appendingPathComponent("model.pt"), hasAtLeast: 100_000_000)
            && file(directory.appendingPathComponent("config.yaml"), hasAtLeast: 1)
            && file(directory.appendingPathComponent("multilingual.tiktoken"), hasAtLeast: 1)
    }

    private func vadSnapshotReady(_ directory: URL) -> Bool {
        file(directory.appendingPathComponent("model.pt"), hasAtLeast: 100_000)
            && file(directory.appendingPathComponent("config.yaml"), hasAtLeast: 1)
    }

    private func chooseInput() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.begin { if $0 == .OK, let url = panel.url { accept(url) } }
    }

    private func pasteFile() {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL], let url = urls.first else {
            status = "剪贴板中没有文件。请先在访达复制音频/视频文件。"; return
        }
        accept(url)
    }

    private func chooseOutput() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.begin { if $0 == .OK, let url = panel.url { outputDirectory = url } }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !isRunning, let provider = providers.first else { return false }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
            guard error == nil else {
                DispatchQueue.main.async { status = "无法读取拖入的文件，请改用“选择文件”或“粘贴文件”导入。" }
                return
            }
            let url: URL?
            if let itemURL = item as? URL {
                url = itemURL
            } else if let itemURL = item as? NSURL {
                url = itemURL as URL
            } else if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = nil
            }
            guard let url else {
                DispatchQueue.main.async { status = "无法读取拖入的文件，请改用“选择文件”或“粘贴文件”导入。" }
                return
            }
            DispatchQueue.main.async { accept(url) }
        }
        return true
    }

    private func accept(_ url: URL) {
        guard acceptedExtensions.contains(url.pathExtension.lowercased()) else {
            status = "不支持 .\(url.pathExtension)；请选择音频或视频文件。"; return
        }
        guard !isImportingFile else {
            status = "正在导入上一个文件，请稍候…"; return
        }
        isImportingFile = true
        status = "正在复制导入：\(url.lastPathComponent)…"
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let stableURL = try cacheInputFile(url)
                DispatchQueue.main.async {
                    removeCachedInput(inputURL)
                    inputURL = stableURL; status = "已导入：\(url.lastPathComponent)"
                    log = ""; progress = 0; characterSpeed = nil; tracksCharacterSpeed = false
                    isImportingFile = false
                    loadMediaDuration(stableURL)
                }
            } catch {
                DispatchQueue.main.async {
                    isImportingFile = false
                    status = "无法保存输入文件：\(error.localizedDescription)"
                }
            }
        }
    }

    private func cacheInputFile(_ source: URL) throws -> URL {
        let fm = FileManager.default
        let directory = supportDirectory.appendingPathComponent("输入缓存/\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        do {
            try fm.copyItem(at: source, to: destination)
        } catch {
            try? fm.removeItem(at: directory)
            throw error
        }
        return destination
    }

    private func removeCachedInput(_ url: URL?) {
        guard let url, url.path.hasPrefix(supportDirectory.appendingPathComponent("输入缓存").path) else { return }
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }

    private func clearInput() {
        removeCachedInput(inputURL); inputURL = nil; audioDuration = nil; progress = 0; characterSpeed = nil
        tracksCharacterSpeed = false; status = "已清除输入缓存。"
    }

    private func cleanupStaleInputCache() {
        let fm = FileManager.default
        let root = supportDirectory.appendingPathComponent("输入缓存", isDirectory: true)
        guard let directories = try? fm.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        for directory in directories {
            guard let values = try? directory.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey]),
                  values.isDirectory == true,
                  (values.contentModificationDate ?? .distantPast) < cutoff else { continue }
            try? fm.removeItem(at: directory)
        }
    }

    private func loadMediaDuration(_ url: URL) {
        audioDuration = nil
        Task {
            let duration = try? await AVURLAsset(url: url).load(.duration)
            let seconds = duration.map(CMTimeGetSeconds)
            if let seconds, seconds.isFinite, seconds > 0 {
                await MainActor.run { if inputURL == url { audioDuration = seconds } }
            }
        }
    }

    private func transcribe() {
        guard let inputURL else { return }
        let selectedEngine = engine, selectedLanguage = language, selectedFormat = format
        let destination = outputDirectory, support = supportDirectory, startedAt = Date()
        let stagingDirectory = support.appendingPathComponent("输出暂存/\(UUID().uuidString)", isDirectory: true)
        let stagedOutput = stagingDirectory
            .appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent)
            .appendingPathExtension(selectedFormat)
        do {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        } catch {
            status = "无法创建输出暂存目录：\(error.localizedDescription)"
            return
        }
        beginOperation(
            message: "正在本地识别，请保持此窗口打开…",
            startedAt: startedAt,
            outputFile: stagedOutput,
            outputFormat: selectedFormat
        )
        DispatchQueue.global(qos: .userInitiated).async {
            let task = Process()
            guard let qwenLauncher = Bundle.main.url(forResource: "transcribe_local", withExtension: "sh")?.path,
                  let funLauncher = Bundle.main.url(forResource: "funasr_local", withExtension: "py")?.path else {
                try? FileManager.default.removeItem(at: stagingDirectory)
                finishWithLaunchError("应用资源不完整，请重新安装应用。"); return
            }
            var environment = ProcessInfo.processInfo.environment
            if selectedEngine == .funASR {
                task.executableURL = support.appendingPathComponent("Runtimes/funasr/bin/python")
                var args = [funLauncher, inputURL.path, "--output", stagingDirectory.path]
                if let hint = selectedLanguage.argument(for: selectedEngine) { args += ["--language", hint] }
                task.arguments = args
                let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models/Fun-ASR-Nano")
                environment["FUNASR_MODEL_DIR"] = (bundled.map { FileManager.default.fileExists(atPath: $0.appendingPathComponent("model.pt").path) } == true)
                    ? bundled!.path : support.appendingPathComponent("Models/Fun-ASR-Nano").path
                environment["FUNASR_VAD_MODEL_DIR"] = support.appendingPathComponent("Models/fsmn-vad").path
            } else {
                task.executableURL = URL(fileURLWithPath: qwenLauncher)
                var args = [inputURL.path, "--format", selectedFormat, "--output", stagingDirectory.path]
                if selectedEngine == .qwen06 { args.append("--fast") }
                if let hint = selectedLanguage.argument(for: selectedEngine) { args += ["--language", hint] }
                else { args.append("--auto-language") }
                task.arguments = args
                environment["QWEN_ASR_RUNTIME"] = support.appendingPathComponent("Runtimes/qwen").path
                environment["QWEN_MODEL_17_DIR"] = support.appendingPathComponent("Models/Qwen3-ASR-1.7B").path
                environment["QWEN_MODEL_06_DIR"] = support.appendingPathComponent("Models/Qwen3-ASR-0.6B").path
                environment["QWEN_ALIGNER_DIR"] = support.appendingPathComponent("Models/Qwen3-ForcedAligner-0.6B").path
            }
            task.environment = environment
            runTask(makeGroupLeader(task), startedAt: startedAt, idleTimeout: OperationWatchdog.transcriptionSeconds) { success in
                guard success else {
                    try? FileManager.default.removeItem(at: stagingDirectory)
                    return "转写失败，请查看下方日志。"
                }
                do {
                    let finalOutput = try commitOutput(stagedOutput, to: destination)
                    calculateCharacterSpeed(file: finalOutput, format: selectedFormat, elapsed: Date().timeIntervalSince(startedAt))
                    try? FileManager.default.removeItem(at: stagingDirectory)
                    return "转写完成：\(finalOutput.path)"
                } catch {
                    return "识别已完成，但保存结果失败：\(error.localizedDescription)。临时结果保留在 \(stagingDirectory.path)"
                }
            }
        }
    }

    private func installSelectedModel() { installModel(engine) }

    private func installModel(_ selectedEngine: ASREngine) {
        beginOperation(message: "正在安装 \(selectedEngine.title)，请保持网络连接…")
        let support = supportDirectory, startedAt = Date()
        DispatchQueue.global(qos: .userInitiated).async {
            guard let installer = Bundle.main.url(forResource: "install_model", withExtension: "sh") else {
                finishWithLaunchError("应用缺少模型安装器。"); return
            }
            let task = Process(); task.executableURL = installer; task.arguments = [selectedEngine.rawValue]
            var environment = ProcessInfo.processInfo.environment
            environment["ASR_SUPPORT_DIR"] = support.path
            if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Models/Fun-ASR-Nano"),
               FileManager.default.fileExists(atPath: bundled.appendingPathComponent("model.pt").path) {
                environment["BUNDLED_FUN_MODEL_DIR"] = bundled.path
            }
            task.environment = environment
            runTask(makeGroupLeader(task), startedAt: startedAt, idleTimeout: OperationWatchdog.installSeconds) { $0 ? "模型安装完成，可以开始转写。" : "模型安装失败，请查看日志后重试。" }
        }
    }

    private func executeModelCommand() {
        guard !isRunning else { return }
        let parts = modelCommand.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let command = parts.first?.lowercased() else { return }
        switch command {
        case "help": appendLog("可用命令：help、status、install qwen-1.7、install qwen-0.6、install funasr\n")
        case "status": appendLog("当前模型：\(engine.title)，状态：\(isModelReady ? "已就绪" : "未安装完整")\n")
        case "install" where parts.count == 2:
            guard let target = ASREngine(rawValue: parts[1].lowercased()) else { appendLog("未知模型：\(parts[1])\n"); return }
            changeEngine(target); installModel(target)
        default: appendLog("不支持的命令。输入 help 查看允许的命令。\n")
        }
        modelCommand = ""
    }

    private func beginOperation(message: String, startedAt: Date = Date(), outputFile: URL? = nil, outputFormat: String = "txt") {
        isRunning = true; cancelRequested = false; status = message; log = ""; progress = 0; characterSpeed = nil; elapsedSeconds = 0
        speedReadInFlight = false; progressScanTail = ""; tracksCharacterSpeed = outputFile != nil
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            elapsedSeconds = Date().timeIntervalSince(startedAt)
            if let outputFile { refreshCharacterSpeed(file: outputFile, format: outputFormat, elapsed: elapsedSeconds) }
        }
    }

    private func makeGroupLeader(_ specification: Process) -> Process {
        let wrapper = Process()
        wrapper.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        wrapper.arguments = [
            "-e", #"setpgrp(0, 0); exec @ARGV or die "exec failed\n""#,
            "--", specification.executableURL!.path
        ] + (specification.arguments ?? [])
        wrapper.environment = specification.environment
        return wrapper
    }

    private func runTask(_ task: Process, startedAt: Date, idleTimeout: TimeInterval, completionMessage: @escaping (Bool) -> String) {
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = pipe
        let activity = ProcessActivityTracker()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData; guard !data.isEmpty else { return }
            activity.touch()
            let message = String(decoding: data, as: UTF8.self)
            DispatchQueue.main.async { appendLog(message); updateProgress(from: message) }
        }
        do {
            try task.run()
            DispatchQueue.main.sync { currentTask = task }
            scheduleWatchdog(task: task, activity: activity, idleTimeout: idleTimeout)
            task.waitUntilExit(); pipe.fileHandleForReading.readabilityHandler = nil
            let tail = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            DispatchQueue.main.async {
                stopWatchdog()
                appendLog(tail); updateProgress(from: tail); elapsedSeconds = Date().timeIntervalSince(startedAt)
                let timedOut = activity.didFireWatchdog
                let success = task.terminationStatus == 0 && !cancelRequested && !timedOut
                if success { progress = 1 }
                status = cancelRequested ? "操作已取消。"
                    : timedOut ? "任务超过 \(Int(idleTimeout)) 秒没有新输出，已自动终止。请查看日志后重试。"
                    : completionMessage(success)
                refreshModelReadiness()
                endOperation()
            }
        } catch {
            DispatchQueue.main.async {
                appendLog("无法启动任务：\(error.localizedDescription)\n")
                status = completionMessage(false)
                refreshModelReadiness()
                endOperation()
            }
        }
    }

    private func scheduleWatchdog(task: Process, activity: ProcessActivityTracker, idleTimeout: TimeInterval) {
        DispatchQueue.main.async {
            watchdogTimer?.invalidate()
            watchdogTimer = Timer.scheduledTimer(withTimeInterval: OperationWatchdog.checkInterval, repeats: true) { _ in
                guard task.isRunning, activity.idleSeconds >= idleTimeout else { return }
                activity.markWatchdogFired()
                appendLog("\n超过 \(Int(idleTimeout)) 秒没有新输出，判定任务僵死并终止。\n")
                let stalledTask = task
                DispatchQueue.global(qos: .utility).async { terminateTaskTree(stalledTask) }
            }
        }
    }

    private func stopWatchdog() {
        watchdogTimer?.invalidate(); watchdogTimer = nil
    }

    private func terminateTaskTree(_ task: Process) {
        let pid = task.processIdentifier
        if pid > 0, getpgid(pid) == pid {
            killpg(pid, SIGTERM)
        }
        if task.isRunning {
            let childKiller = Process()
            childKiller.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            childKiller.arguments = ["-TERM", "-P", String(pid)]
            try? childKiller.run(); childKiller.waitUntilExit()
        }
        if task.isRunning { task.terminate() }
    }

    private func cancelCurrentOperation() {
        cancelRequested = true; status = "正在取消…"
        guard let task = currentTask else { return }
        DispatchQueue.global(qos: .utility).async {
            terminateTaskTree(task)
        }
    }
    private func endOperation() {
        elapsedTimer?.invalidate(); elapsedTimer = nil
        watchdogTimer?.invalidate(); watchdogTimer = nil
        currentTask = nil; speedReadInFlight = false; isRunning = false
    }
    private func finishWithLaunchError(_ message: String) { DispatchQueue.main.async { status = message; endOperation() } }

    private func appendLog(_ message: String) {
        log += message
        if log.count > 200_000 { log = String(log.suffix(160_000)) }
    }

    private func updateProgress(from text: String) {
        let scanText = progressScanTail + text
        progressScanTail = String(scanText.suffix(1024))
        let regex = try? NSRegularExpression(pattern: "Progress: chunk (\\d+)/(\\d+)")
        if let match = regex?.matches(in: scanText, range: NSRange(scanText.startIndex..., in: scanText)).last,
           let a = Range(match.range(at: 1), in: scanText), let b = Range(match.range(at: 2), in: scanText),
           let current = Double(scanText[a]), let total = Double(scanText[b]), total > 0 {
            progress = min(1, max(progress, current / total))
            return
        }
        let percentRegex = try? NSRegularExpression(pattern: "(?:^|\\r|\\n)\\s*(\\d{1,3})%\\|")
        if let match = percentRegex?.matches(in: scanText, range: NSRange(scanText.startIndex..., in: scanText)).last,
           let range = Range(match.range(at: 1), in: scanText), let percent = Double(scanText[range]) {
            progress = min(0.95, max(progress, percent / 100 * 0.95))
        }
    }

    private func refreshCharacterSpeed(file: URL, format: String, elapsed: Double) {
        guard elapsed > 0, !speedReadInFlight else { return }
        speedReadInFlight = true
        calculateCharacterSpeed(file: file, format: format, elapsed: elapsed, markReadComplete: true)
    }

    private func calculateCharacterSpeed(file: URL, format: String, elapsed: Double, markReadComplete: Bool = false) {
        guard elapsed > 0 else { return }
        DispatchQueue.global(qos: .utility).async {
            let rawText = try? String(contentsOf: file, encoding: .utf8)
            let text = rawText.map { transcriptionTextForMetrics($0, format: format) } ?? ""
            let count = text.unicodeScalars.filter {
                !$0.properties.isWhitespace && !CharacterSet.controlCharacters.contains($0)
            }.count
            DispatchQueue.main.async {
                if count > 0 { characterSpeed = Double(count) / elapsed }
                if markReadComplete { speedReadInFlight = false }
            }
        }
    }

    private func commitOutput(_ stagedFile: URL, to directory: URL) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: stagedFile.path) else {
            throw NSError(domain: "ChineseTranscriber", code: 1, userInfo: [NSLocalizedDescriptionKey: "未找到模型生成的输出文件。"])
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var destination = directory.appendingPathComponent(stagedFile.lastPathComponent)
        if fm.fileExists(atPath: destination.path) {
            let stem = stagedFile.deletingPathExtension().lastPathComponent
            let ext = stagedFile.pathExtension
            var foundAvailableName = false
            for number in 2...9999 {
                let candidate = directory.appendingPathComponent("\(stem) (\(number))").appendingPathExtension(ext)
                if !fm.fileExists(atPath: candidate.path) {
                    destination = candidate; foundAvailableName = true; break
                }
            }
            if !foundAvailableName {
                destination = directory.appendingPathComponent("\(stem)-\(UUID().uuidString)").appendingPathExtension(ext)
            }
        }
        do {
            try fm.moveItem(at: stagedFile, to: destination)
        } catch {
            try fm.copyItem(at: stagedFile, to: destination)
            try fm.removeItem(at: stagedFile)
        }
        return destination
    }

    private func durationText(_ seconds: Double) -> String {
        let total = Int(seconds)
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%02d:%02d", minutes, secs)
    }
}
