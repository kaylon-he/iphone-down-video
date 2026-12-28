import Foundation

enum VideoParserService {
    static func parse(link: ExtractedLink) async throws -> ParsedVideo {
        switch link.platform {
        case .douyin:
            return try await DouyinParser.parse(url: link.url)
        case .youtube:
            return try await YouTubeParser.parse(url: link.url)
        case .x:
            return try await XParser.parse(url: link.url)
        case .generic:
            return try await parseGeneric(url: link.url)
        }
    }

    private static func parseGeneric(url: URL) async throws -> ParsedVideo {
        let lower = url.absoluteString.lowercased()
        let pathExt = url.pathExtension.lowercased()

        // 直接图片链接（jpg / png / webp / heic / gif）
        if ["jpg", "jpeg", "png", "webp", "heic", "gif"].contains(pathExt)
            || lower.contains("pbs.twimg.com/media/") {
            let format = VideoFormat(
                id: "direct-image",
                label: "原图 (1 张)",
                videoURL: url,
                imageURLs: [url],
                streamKind: .imageSet,
                headers: [:]
            )
            return ParsedVideo(
                sourceURL: url,
                platform: .generic,
                mediaType: .images,
                title: url.lastPathComponent.isEmpty ? "网页图片" : url.lastPathComponent,
                author: nil,
                thumbnailURL: url,
                duration: nil,
                formats: [format]
            )
        }

        if lower.contains(".mp4") || lower.contains(".mov") || lower.contains(".m4v") {
            let format = VideoFormat(
                id: "direct-mp4",
                label: "直链视频",
                videoURL: url,
                audioURL: nil,
                streamKind: .directMP4,
                width: nil,
                height: nil,
                fileSize: nil,
                headers: [:]
            )
            return ParsedVideo(
                sourceURL: url,
                platform: .generic,
                title: url.lastPathComponent.isEmpty ? "网页视频" : url.lastPathComponent,
                author: nil,
                thumbnailURL: nil,
                duration: nil,
                formats: [format]
            )
        }

        if lower.contains(".m3u8") {
            let format = VideoFormat(
                id: "direct-hls",
                label: "HLS 视频流",
                videoURL: url,
                audioURL: nil,
                streamKind: .hls,
                width: nil,
                height: nil,
                fileSize: nil,
                headers: [:]
            )
            return ParsedVideo(
                sourceURL: url,
                platform: .generic,
                title: url.lastPathComponent.isEmpty ? "HLS 视频" : url.lastPathComponent,
                author: nil,
                thumbnailURL: nil,
                duration: nil,
                formats: [format]
            )
        }

        return try await WebViewSniffer.shared.sniff(url: url, platform: .generic, timeoutSeconds: 20)
    }
}
