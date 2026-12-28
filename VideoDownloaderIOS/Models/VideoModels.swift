import Foundation

enum VideoPlatform: String, Codable, CaseIterable, Identifiable {
    case douyin
    case youtube
    case x
    case generic

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .douyin: return "抖音"
        case .youtube: return "YouTube"
        case .x: return "X"
        case .generic: return "网页媒体"
        }
    }

    var badgeColorName: String {
        switch self {
        case .douyin: return "pink"
        case .youtube: return "red"
        case .x: return "primary"
        case .generic: return "blue"
        }
    }

    var loginURL: URL {
        switch self {
        case .douyin: return URL(string: "https://www.douyin.com/")!
        case .youtube: return URL(string: "https://m.youtube.com/")!
        case .x: return URL(string: "https://x.com/i/flow/login")!
        case .generic: return URL(string: "https://www.google.com/")!
        }
    }
}

enum MediaContentType: String, Codable {
    case video
    case images
}

struct ExtractedLink: Equatable, Hashable {
    let url: URL
    let platform: VideoPlatform
}

enum MediaStreamKind: String, Codable {
    case directMP4
    case separateVideoAudio
    case hls
    case imageSet
}

struct VideoFormat: Identifiable, Codable, Hashable {
    let id: String
    let label: String
    let videoURL: URL
    let audioURL: URL?
    let imageURLs: [URL]
    let streamKind: MediaStreamKind
    let width: Int?
    let height: Int?
    let fileSize: Int64?
    let headers: [String: String]

    init(
        id: String,
        label: String,
        videoURL: URL,
        audioURL: URL? = nil,
        imageURLs: [URL] = [],
        streamKind: MediaStreamKind,
        width: Int? = nil,
        height: Int? = nil,
        fileSize: Int64? = nil,
        headers: [String: String] = [:]
    ) {
        self.id = id
        self.label = label
        self.videoURL = videoURL
        self.audioURL = audioURL
        self.imageURLs = imageURLs
        self.streamKind = streamKind
        self.width = width
        self.height = height
        self.fileSize = fileSize
        self.headers = headers
    }

    var resolutionText: String? {
        if let height, height > 0 {
            return "\(height)p"
        }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case id, label, videoURL, audioURL, imageURLs, streamKind, width, height, fileSize, headers
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        videoURL = try c.decode(URL.self, forKey: .videoURL)
        audioURL = try c.decodeIfPresent(URL.self, forKey: .audioURL)
        imageURLs = try c.decodeIfPresent([URL].self, forKey: .imageURLs) ?? []
        streamKind = try c.decodeIfPresent(MediaStreamKind.self, forKey: .streamKind) ?? .directMP4
        width = try c.decodeIfPresent(Int.self, forKey: .width)
        height = try c.decodeIfPresent(Int.self, forKey: .height)
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        headers = try c.decodeIfPresent([String: String].self, forKey: .headers) ?? [:]
    }
}

struct ParsedVideo: Codable {
    let sourceURL: URL
    let platform: VideoPlatform
    let mediaType: MediaContentType
    let title: String
    let author: String?
    let thumbnailURL: URL?
    let duration: Double?
    let formats: [VideoFormat]

    init(
        sourceURL: URL,
        platform: VideoPlatform,
        mediaType: MediaContentType = .video,
        title: String,
        author: String? = nil,
        thumbnailURL: URL? = nil,
        duration: Double? = nil,
        formats: [VideoFormat]
    ) {
        self.sourceURL = sourceURL
        self.platform = platform
        self.mediaType = mediaType
        self.title = title
        self.author = author
        self.thumbnailURL = thumbnailURL
        self.duration = duration
        self.formats = formats
    }
}

enum TaskStatus: String, Codable {
    case pendingParse
    case parsing
    case parsed
    case parseFailed
    case downloading
    case muxing
    case savingToPhotos
    case completed
    case failed

    var label: String {
        switch self {
        case .pendingParse: return "待解析"
        case .parsing: return "正在解析…"
        case .parsed: return "解析完成"
        case .parseFailed: return "解析失败"
        case .downloading: return "下载中"
        case .muxing: return "正在合并音视频…"
        case .savingToPhotos: return "正在保存到相册…"
        case .completed: return "成功"
        case .failed: return "下载失败"
        }
    }

    var isActive: Bool {
        switch self {
        case .parsing, .downloading, .muxing, .savingToPhotos:
            return true
        default:
            return false
        }
    }
}

enum TaskFilter: String, CaseIterable, Identifiable {
    case all
    case pendingParse
    case parsed
    case succeeded
    case failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "全部"
        case .pendingParse: return "待解析"
        case .parsed: return "解析完成"
        case .succeeded: return "成功"
        case .failed: return "失败"
        }
    }

    func matches(_ status: TaskStatus) -> Bool {
        switch self {
        case .all:
            return true
        case .pendingParse:
            return status == .pendingParse || status == .parsing
        case .parsed:
            return status == .parsed || status == .downloading || status == .muxing || status == .savingToPhotos
        case .succeeded:
            return status == .completed
        case .failed:
            return status == .parseFailed || status == .failed
        }
    }
}

struct VideoTask: Identifiable, Codable {
    let id: UUID
    let sourceURL: URL
    let platform: VideoPlatform
    var mediaType: MediaContentType
    var title: String
    var author: String?
    var thumbnailURL: URL?
    var duration: Double?
    var formats: [VideoFormat]
    var selectedFormatID: String?
    var status: TaskStatus
    var progress: Double
    var speedText: String?
    var localFileName: String?
    var localImageFileNames: [String]
    var fileSize: Int64?
    var savedToPhotos: Bool
    var errorMessage: String?
    var createdAt: Date
    var updatedAt: Date

    var selectedFormat: VideoFormat? {
        if let selectedFormatID, let match = formats.first(where: { $0.id == selectedFormatID }) {
            return match
        }
        return formats.first
    }

    var imageCount: Int {
        if !localImageFileNames.isEmpty {
            return localImageFileNames.count
        }
        return selectedFormat?.imageURLs.count ?? 0
    }

    init(
        id: UUID = UUID(),
        sourceURL: URL,
        platform: VideoPlatform,
        title: String? = nil,
        status: TaskStatus = .pendingParse
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.platform = platform
        self.mediaType = .video
        self.title = title ?? sourceURL.absoluteString
        self.author = nil
        self.thumbnailURL = nil
        self.duration = nil
        self.formats = []
        self.selectedFormatID = nil
        self.status = status
        self.progress = 0
        self.speedText = nil
        self.localFileName = nil
        self.localImageFileNames = []
        self.fileSize = nil
        self.savedToPhotos = false
        self.errorMessage = nil
        self.createdAt = Date()
        self.updatedAt = Date()
    }

    // 兼容旧版 history JSON（不含 mediaType / localImageFileNames）
    enum CodingKeys: String, CodingKey {
        case id, sourceURL, platform, mediaType, title, author, thumbnailURL, duration
        case formats, selectedFormatID, status, progress, speedText
        case localFileName, localImageFileNames, fileSize, savedToPhotos, errorMessage
        case createdAt, updatedAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sourceURL = try c.decode(URL.self, forKey: .sourceURL)
        platform = try c.decode(VideoPlatform.self, forKey: .platform)
        mediaType = try c.decodeIfPresent(MediaContentType.self, forKey: .mediaType) ?? .video
        title = try c.decode(String.self, forKey: .title)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        thumbnailURL = try c.decodeIfPresent(URL.self, forKey: .thumbnailURL)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        formats = try c.decodeIfPresent([VideoFormat].self, forKey: .formats) ?? []
        selectedFormatID = try c.decodeIfPresent(String.self, forKey: .selectedFormatID)
        status = try c.decode(TaskStatus.self, forKey: .status)
        progress = try c.decodeIfPresent(Double.self, forKey: .progress) ?? 0
        speedText = try c.decodeIfPresent(String.self, forKey: .speedText)
        localFileName = try c.decodeIfPresent(String.self, forKey: .localFileName)
        localImageFileNames = try c.decodeIfPresent([String].self, forKey: .localImageFileNames) ?? []
        fileSize = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        savedToPhotos = try c.decodeIfPresent(Bool.self, forKey: .savedToPhotos) ?? false
        errorMessage = try c.decodeIfPresent(String.self, forKey: .errorMessage)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }
}

enum ParserError: LocalizedError {
    case invalidURL
    case unsupportedURL
    case networkFailed(String)
    case noVideoFound(String)
    case loginOrCaptchaRequired(VideoPlatform, String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "未识别到有效的媒体链接"
        case .unsupportedURL:
            return "暂不支持该链接格式"
        case .networkFailed(let detail):
            return "网络请求失败：\(detail)"
        case .noVideoFound(let detail):
            return detail
        case .loginOrCaptchaRequired(let platform, let detail):
            return "\(platform.displayName)需要登录或验证：\(detail)"
        case .cancelled:
            return "任务已取消"
        }
    }
}
