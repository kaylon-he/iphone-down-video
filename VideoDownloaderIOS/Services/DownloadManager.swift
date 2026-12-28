import Foundation
import SwiftUI

@MainActor
final class DownloadManager: ObservableObject {
    @Published var tasks: [VideoTask] = []
    @Published var autoParseOnAdd: Bool {
        didSet { UserDefaults.standard.set(autoParseOnAdd, forKey: "vd_autoParseOnAdd") }
    }
    @Published var autoDownloadAfterParse: Bool {
        didSet { UserDefaults.standard.set(autoDownloadAfterParse, forKey: "vd_autoDownloadAfterParse") }
    }
    @Published var autoSaveToPhotos: Bool {
        didSet { UserDefaults.standard.set(autoSaveToPhotos, forKey: "vd_autoSaveToPhotos") }
    }
    @Published var toastMessage: String?

    private var activeSwiftTasks: [UUID: Task<Void, Never>] = [:]
    private let fileManager = FileManager.default
    private var dismissedLocalFiles: Set<String> = []
    private static let dismissedFilesKey = "vd_dismissedLocalFiles"

    var pendingParseCount: Int {
        tasks.filter { $0.status == .pendingParse }.count
    }

    func count(for filter: TaskFilter) -> Int {
        tasks.filter { filter.matches($0.status) }.count
    }

    func filteredTasks(for filter: TaskFilter) -> [VideoTask] {
        tasks.filter { filter.matches($0.status) }
    }

    private var mediaDirectory: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Videos", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var historyFileURL: URL {
        let docs = fileManager.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("video_tasks.json")
    }

    init() {
        let defaults = UserDefaults.standard
        self.autoParseOnAdd = defaults.object(forKey: "vd_autoParseOnAdd") as? Bool ?? false
        self.autoDownloadAfterParse = defaults.object(forKey: "vd_autoDownloadAfterParse") as? Bool ?? true
        self.autoSaveToPhotos = defaults.object(forKey: "vd_autoSaveToPhotos") as? Bool ?? true
        self.dismissedLocalFiles = Set(defaults.stringArray(forKey: Self.dismissedFilesKey) ?? [])
        loadHistory()
    }

    /// 接收任意输入文本（URL、抖音分享口令、X/YouTube 分享文案、多行文本），提取链接并创建任务。
    @discardableResult
    func submitInput(_ rawText: String) -> Int {
        let links = LinkExtractor.extractLinks(from: rawText)
        guard !links.isEmpty else {
            showToast("未在文本中识别到有效链接")
            return 0
        }

        var createdIDs: [UUID] = []
        for link in links {
            let task = VideoTask(sourceURL: link.url, platform: link.platform, status: .pendingParse)
            tasks.insert(task, at: 0)
            createdIDs.append(task.id)
        }
        saveHistory()

        if autoParseOnAdd {
            for id in createdIDs {
                startParsing(taskID: id)
            }
            showToast("已识别 \(links.count) 条链接，正在解析…")
        } else {
            showToast("已加入 \(links.count) 条待解析任务，点击「开始解析」启动")
        }
        return links.count
    }

    /// 批量开始解析所有「待解析」状态的任务。
    func startParsingAllPending() {
        let pendingIDs = tasks.filter { $0.status == .pendingParse }.map(\.id)
        guard !pendingIDs.isEmpty else {
            showToast("当前没有待解析任务")
            return
        }
        for id in pendingIDs {
            startParsing(taskID: id)
        }
    }

    func startParsing(taskID: UUID) {
        activeSwiftTasks[taskID]?.cancel()
        updateTask(id: taskID) { task in
            task.status = .parsing
            task.progress = 0
            task.speedText = nil
            task.errorMessage = nil
        }

        let work = Task { [weak self] in
            guard let self else { return }
            guard let current = self.task(for: taskID) else { return }
            let link = ExtractedLink(url: current.sourceURL, platform: current.platform)

            do {
                let parsed = try await VideoParserService.parse(link: link)
                guard !Task.isCancelled else { return }

                self.updateTask(id: taskID) { task in
                    task.mediaType = parsed.mediaType
                    task.title = parsed.title
                    task.author = parsed.author
                    task.thumbnailURL = parsed.thumbnailURL
                    task.duration = parsed.duration
                    task.formats = parsed.formats
                    task.selectedFormatID = parsed.formats.first?.id
                    task.status = .parsed
                    task.errorMessage = nil
                }

                if self.autoDownloadAfterParse, parsed.formats.first != nil {
                    self.startDownload(taskID: taskID)
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateTask(id: taskID) { task in
                    task.status = .parseFailed
                    task.errorMessage = error.localizedDescription
                }
            }
        }
        activeSwiftTasks[taskID] = work
    }

    func selectFormat(taskID: UUID, formatID: String) {
        updateTask(id: taskID) { task in
            task.selectedFormatID = formatID
        }
    }

    func startDownload(taskID: UUID) {
        activeSwiftTasks[taskID]?.cancel()
        guard let current = task(for: taskID), let format = current.selectedFormat else {
            updateTask(id: taskID) { task in
                task.status = .failed
                task.errorMessage = "未找到可下载的媒体格式"
            }
            return
        }

        updateTask(id: taskID) { task in
            task.status = .downloading
            task.progress = 0
            task.speedText = nil
            task.errorMessage = nil
        }

        let work = Task { [weak self] in
            guard let self else { return }
            do {
                switch format.streamKind {
                case .imageSet:
                    let urls = format.imageURLs.isEmpty ? [format.videoURL] : format.imageURLs
                    var savedNames: [String] = []
                    var savedURLs: [URL] = []
                    var totalSize: Int64 = 0

                    for (index, imgURL) in urls.enumerated() {
                        try Task.checkCancellation()
                        let rawExt = imgURL.pathExtension.lowercased()
                        let ext = ["jpg", "jpeg", "png", "webp", "heic", "gif"].contains(rawExt) ? rawExt : "jpg"
                        let fileName = "\(taskID.uuidString)_img_\(index).\(ext)"
                        let destURL = self.mediaDirectory.appendingPathComponent(fileName)

                        let stepStart = Double(index) / Double(urls.count)
                        let stepEnd = Double(index + 1) / Double(urls.count)

                        self.updateTask(id: taskID) { task in
                            task.speedText = "第 \(index + 1)/\(urls.count) 张"
                        }

                        try await self.downloadFile(
                            from: imgURL,
                            headers: format.headers,
                            to: destURL,
                            progressRange: stepStart...stepEnd,
                            taskID: taskID
                        )

                        let attrs = try? self.fileManager.attributesOfItem(atPath: destURL.path)
                        totalSize += (attrs?[.size] as? Int64) ?? 0
                        savedNames.append(fileName)
                        savedURLs.append(destURL)
                    }

                    guard !Task.isCancelled else { return }

                    self.updateTask(id: taskID) { task in
                        task.mediaType = .images
                        task.localImageFileNames = savedNames
                        task.localFileName = savedNames.first
                        task.fileSize = totalSize
                        task.progress = 1.0
                        task.speedText = nil
                    }

                    if self.autoSaveToPhotos {
                        self.updateTask(id: taskID) { task in
                            task.status = .savingToPhotos
                        }
                        do {
                            try await PhotoLibrarySaver.saveImages(at: savedURLs)
                            self.updateTask(id: taskID) { task in
                                task.savedToPhotos = true
                                task.status = .completed
                                task.errorMessage = nil
                            }
                            self.showToast("已保存 \(savedURLs.count) 张图片到系统相册")
                        } catch {
                            self.updateTask(id: taskID) { task in
                                task.savedToPhotos = false
                                task.status = .completed
                                task.errorMessage = error.localizedDescription
                            }
                        }
                    } else {
                        self.updateTask(id: taskID) { task in
                            task.status = .completed
                            task.errorMessage = nil
                        }
                    }

                case .directMP4, .separateVideoAudio, .hls:
                    let fileName = "\(taskID.uuidString).mp4"
                    let finalURL = self.mediaDirectory.appendingPathComponent(fileName)

                    switch format.streamKind {
                    case .directMP4:
                        try await self.downloadFile(
                            from: format.videoURL,
                            headers: format.headers,
                            to: finalURL,
                            progressRange: 0.0...1.0,
                            taskID: taskID
                        )

                    case .separateVideoAudio:
                        guard let audioURL = format.audioURL else {
                            throw ParserError.noVideoFound("缺少音频轨道地址")
                        }
                        let tempVideo = self.fileManager.temporaryDirectory.appendingPathComponent("\(taskID.uuidString)_v.mp4")
                        let tempAudio = self.fileManager.temporaryDirectory.appendingPathComponent("\(taskID.uuidString)_a.m4a")
                        defer {
                            try? self.fileManager.removeItem(at: tempVideo)
                            try? self.fileManager.removeItem(at: tempAudio)
                        }

                        try await self.downloadFile(
                            from: format.videoURL,
                            headers: format.headers,
                            to: tempVideo,
                            progressRange: 0.0...0.8,
                            taskID: taskID
                        )
                        try await self.downloadFile(
                            from: audioURL,
                            headers: format.headers,
                            to: tempAudio,
                            progressRange: 0.8...0.95,
                            taskID: taskID
                        )

                        self.updateTask(id: taskID) { task in
                            task.status = .muxing
                            task.progress = 0.96
                            task.speedText = nil
                        }
                        try await MediaMuxer.mux(videoURL: tempVideo, audioURL: tempAudio, outputURL: finalURL)

                    case .hls:
                        self.updateTask(id: taskID) { task in
                            task.status = .muxing
                            task.progress = 0.5
                            task.speedText = "HLS 转封装中"
                        }
                        try await MediaMuxer.exportHLS(
                            m3u8URL: format.videoURL,
                            headers: format.headers,
                            outputURL: finalURL
                        )

                    case .imageSet:
                        break
                    }

                    guard !Task.isCancelled else { return }

                    let attrs = try? self.fileManager.attributesOfItem(atPath: finalURL.path)
                    let size = attrs?[.size] as? Int64

                    self.updateTask(id: taskID) { task in
                        task.localFileName = fileName
                        task.fileSize = size
                        task.progress = 1.0
                        task.speedText = nil
                    }

                    if self.autoSaveToPhotos {
                        self.updateTask(id: taskID) { task in
                            task.status = .savingToPhotos
                        }
                        do {
                            try await PhotoLibrarySaver.saveVideo(at: finalURL)
                            self.updateTask(id: taskID) { task in
                                task.savedToPhotos = true
                                task.status = .completed
                                task.errorMessage = nil
                            }
                            self.showToast("已下载并保存到系统相册")
                        } catch {
                            self.updateTask(id: taskID) { task in
                                task.savedToPhotos = false
                                task.status = .completed
                                task.errorMessage = error.localizedDescription
                            }
                        }
                    } else {
                        self.updateTask(id: taskID) { task in
                            task.status = .completed
                            task.errorMessage = nil
                        }
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.updateTask(id: taskID) { task in
                    task.status = .failed
                    task.speedText = nil
                    task.errorMessage = error.localizedDescription
                }
            }
        }
        activeSwiftTasks[taskID] = work
    }

    func saveToPhotos(taskID: UUID) {
        guard let item = task(for: taskID) else { return }

        if item.mediaType == .images {
            let urls = localImageURLs(for: taskID)
            guard !urls.isEmpty else {
                showToast("本地图片文件不存在")
                return
            }
            updateTask(id: taskID) { task in
                task.status = .savingToPhotos
                task.errorMessage = nil
            }
            Task { [weak self] in
                guard let self else { return }
                do {
                    try await PhotoLibrarySaver.saveImages(at: urls)
                    self.updateTask(id: taskID) { task in
                        task.savedToPhotos = true
                        task.status = .completed
                        task.errorMessage = nil
                    }
                    self.showToast("已保存 \(urls.count) 张图片到系统相册")
                } catch {
                    self.updateTask(id: taskID) { task in
                        task.status = .completed
                        task.errorMessage = error.localizedDescription
                    }
                }
            }
            return
        }

        guard let url = localFileURL(for: taskID) else {
            showToast("本地视频文件不存在")
            return
        }
        updateTask(id: taskID) { task in
            task.status = .savingToPhotos
            task.errorMessage = nil
        }

        Task { [weak self] in
            guard let self else { return }
            do {
                try await PhotoLibrarySaver.saveVideo(at: url)
                self.updateTask(id: taskID) { task in
                    task.savedToPhotos = true
                    task.status = .completed
                    task.errorMessage = nil
                }
                self.showToast("已保存到系统相册")
            } catch {
                self.updateTask(id: taskID) { task in
                    task.status = .completed
                    task.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func deleteTask(taskID: UUID) {
        activeSwiftTasks[taskID]?.cancel()
        activeSwiftTasks.removeValue(forKey: taskID)
        if let url = localFileURL(for: taskID) {
            try? fileManager.removeItem(at: url)
        }
        for imgURL in localImageURLs(for: taskID) {
            try? fileManager.removeItem(at: imgURL)
        }
        tasks.removeAll { $0.id == taskID }
        saveHistory()
    }

    /// 仅清空指定筛选分类下的软件任务记录，保留本地已下载文件和系统相册内容。
    func clearRecords(for filter: TaskFilter) {
        let targets = tasks.filter { filter.matches($0.status) }
        guard !targets.isEmpty else {
            showToast("「\(filter.title)」下没有可清空的记录")
            return
        }

        let targetIDs = Set(targets.map(\.id))
        for task in targets {
            activeSwiftTasks[task.id]?.cancel()
            activeSwiftTasks.removeValue(forKey: task.id)
            if let fileName = task.localFileName {
                dismissedLocalFiles.insert(fileName)
            }
            for imgName in task.localImageFileNames {
                dismissedLocalFiles.insert(imgName)
            }
        }

        UserDefaults.standard.set(Array(dismissedLocalFiles), forKey: Self.dismissedFilesKey)
        tasks.removeAll { targetIDs.contains($0.id) }
        saveHistory()
        showToast("已清空「\(filter.title)」\(targets.count) 条记录（本地文件已保留）")
    }

    func localFileURL(for taskID: UUID) -> URL? {
        guard let item = task(for: taskID), let name = item.localFileName else { return nil }
        let url = mediaDirectory.appendingPathComponent(name)
        return fileManager.fileExists(atPath: url.path) ? url : nil
    }

    func localImageURLs(for taskID: UUID) -> [URL] {
        guard let item = task(for: taskID) else { return [] }
        return item.localImageFileNames.compactMap { name in
            let url = mediaDirectory.appendingPathComponent(name)
            return fileManager.fileExists(atPath: url.path) ? url : nil
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if self?.toastMessage == message {
                self?.toastMessage = nil
            }
        }
    }

    // MARK: - Private Helpers

    private func task(for id: UUID) -> VideoTask? {
        tasks.first(where: { $0.id == id })
    }

    private func updateTask(id: UUID, mutate: (inout VideoTask) -> Void) {
        guard let idx = tasks.firstIndex(where: { $0.id == id }) else { return }
        mutate(&tasks[idx])
        tasks[idx].updatedAt = Date()
        saveHistory()
    }

    private func downloadFile(
        from remoteURL: URL,
        headers: [String: String],
        to destinationURL: URL,
        progressRange: ClosedRange<Double>,
        taskID: UUID
    ) async throws {
        var request = URLRequest(url: remoteURL)
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let cookie = await WebViewSniffer.shared.cookieHeader(for: remoteURL),
           request.value(forHTTPHeaderField: "Cookie") == nil {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }
        request.timeoutInterval = 300

        let downloader = StreamingDownloader(
            request: request,
            destinationURL: destinationURL
        ) { [weak self] fraction, bytesPerSecond in
            Task { @MainActor in
                guard let self else { return }
                let mapped = progressRange.lowerBound + fraction * (progressRange.upperBound - progressRange.lowerBound)
                self.updateTask(id: taskID) { task in
                    task.progress = min(max(mapped, 0), 1)
                    if bytesPerSecond > 0 {
                        task.speedText = Self.formatSpeed(bytesPerSecond)
                    }
                }
            }
        }

        try await downloader.run()
    }

    private func loadHistory() {
        var loaded: [VideoTask] = []

        if let data = try? Data(contentsOf: historyFileURL) {
            if let decoded = try? JSONDecoder().decode([VideoTask].self, from: data) {
                loaded = decoded
            } else if let rawArray = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
                // 逐条容错解码，避免单条旧记录异常导致整份历史丢失
                let decoder = JSONDecoder()
                for dict in rawArray {
                    if let itemData = try? JSONSerialization.data(withJSONObject: dict),
                       let item = try? decoder.decode(VideoTask.self, from: itemData) {
                        loaded.append(item)
                    }
                }
            }
        }

        for i in loaded.indices {
            if loaded[i].status.isActive {
                loaded[i].status = loaded[i].formats.isEmpty ? .pendingParse : .failed
                loaded[i].errorMessage = loaded[i].formats.isEmpty ? nil : "上次任务被中断，请点击重试"
            }
        }

        // 扫描本地 Videos/ 目录，自动恢复磁盘上已存在但未在 history.json 中且未被用户清空的视频和图集文件
        let knownFiles = Set(loaded.compactMap(\.localFileName) + loaded.flatMap(\.localImageFileNames))
            .union(dismissedLocalFiles)
        if let files = try? fileManager.contentsOfDirectory(
            at: mediaDirectory,
            includingPropertiesForKeys: [.fileSizeKey, .creationDateKey],
            options: [.skipsHiddenFiles]
        ) {
            var recovered: [VideoTask] = []
            var groupedImages: [String: [URL]] = [:]

            for fileURL in files {
                let fileName = fileURL.lastPathComponent
                guard !knownFiles.contains(fileName) else { continue }
                let ext = fileURL.pathExtension.lowercased()

                if ext == "mp4" {
                    let stem = fileURL.deletingPathExtension().lastPathComponent
                    let taskID = UUID(uuidString: stem) ?? UUID()
                    let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
                    let createdAt = values?.creationDate ?? Date()
                    var task = VideoTask(
                        id: taskID,
                        sourceURL: URL(string: "https://local.recovered/\(fileName)")!,
                        platform: .generic,
                        title: "已恢复本地视频",
                        status: .completed
                    )
                    task.localFileName = fileName
                    task.fileSize = values?.fileSize.map(Int64.init)
                    task.progress = 1.0
                    task.createdAt = createdAt
                    task.updatedAt = createdAt
                    recovered.append(task)
                } else if fileName.contains("_img_") {
                    let prefix = String(fileName.split(separator: "_").first ?? "")
                    if !prefix.isEmpty {
                        groupedImages[prefix, default: []].append(fileURL)
                    }
                }
            }

            for (prefix, urls) in groupedImages {
                let sortedURLs = urls.sorted { $0.lastPathComponent < $1.lastPathComponent }
                let taskID = UUID(uuidString: prefix) ?? UUID()
                let totalSize: Int64 = sortedURLs.reduce(0) { acc, u in
                    let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    return acc + Int64(sz)
                }
                let createdAt = (try? sortedURLs.first?.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? Date()
                var task = VideoTask(
                    id: taskID,
                    sourceURL: URL(string: "https://local.recovered/\(prefix)")!,
                    platform: .generic,
                    title: "已恢复本地图集 (\(sortedURLs.count) 张)",
                    status: .completed
                )
                task.mediaType = .images
                task.localImageFileNames = sortedURLs.map(\.lastPathComponent)
                task.localFileName = sortedURLs.first?.lastPathComponent
                task.fileSize = totalSize
                task.progress = 1.0
                task.createdAt = createdAt
                task.updatedAt = createdAt
                recovered.append(task)
            }

            if !recovered.isEmpty {
                recovered.sort { $0.createdAt > $1.createdAt }
                loaded.append(contentsOf: recovered)
            }
        }

        self.tasks = loaded
    }

    private func saveHistory() {
        guard let data = try? JSONEncoder().encode(tasks) else { return }
        try? data.write(to: historyFileURL, options: [.atomic])
    }

    private static func formatSpeed(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1_048_576 {
            return String(format: "%.2f MB/s", bytesPerSecond / 1_048_576)
        } else if bytesPerSecond >= 1024 {
            return String(format: "%.0f KB/s", bytesPerSecond / 1024)
        }
        return String(format: "%.0f B/s", bytesPerSecond)
    }
}

/// 基于 URLSessionDownloadDelegate 的带进度和实时网速的下载器。
private final class StreamingDownloader: NSObject, URLSessionDownloadDelegate {
    private let request: URLRequest
    private let destinationURL: URL
    private let onProgress: (Double, Double) -> Void

    private var session: URLSession?
    private var downloadTask: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var lastSampleTime = Date()
    private var lastSampleBytes: Int64 = 0
    private var finished = false

    init(
        request: URLRequest,
        destinationURL: URL,
        onProgress: @escaping (Double, Double) -> Void
    ) {
        self.request = request
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func run() async throws {
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let config = URLSessionConfiguration.default
                config.waitsForConnectivity = true
                let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
                self.session = session
                let task = session.downloadTask(with: request)
                self.downloadTask = task
                task.resume()
            }
        } onCancel: {
            self.downloadTask?.cancel()
            self.finish(with: .failure(ParserError.cancelled))
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let now = Date()
        let elapsed = now.timeIntervalSince(lastSampleTime)
        var speed: Double = 0
        if elapsed >= 0.4 {
            speed = Double(totalBytesWritten - lastSampleBytes) / elapsed
            lastSampleTime = now
            lastSampleBytes = totalBytesWritten
        }

        let fraction: Double
        if totalBytesExpectedToWrite > 0 {
            fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        } else {
            fraction = 0
        }
        onProgress(fraction, speed)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<400).contains(http.statusCode) {
            if http.statusCode == 403 {
                finish(with: .failure(ParserError.networkFailed("下载返回 HTTP 403（链接已失效或受限），请点击重新解析获取新地址")))
            } else {
                finish(with: .failure(ParserError.networkFailed("下载返回 HTTP \(http.statusCode)")))
            }
            return
        }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            onProgress(1.0, 0)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            finish(with: .failure(error))
        }
    }

    private func finish(with result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        session?.invalidateAndCancel()
        session = nil
        downloadTask = nil
        continuation?.resume(with: result)
        continuation = nil
    }
}
