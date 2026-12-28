import Foundation

enum LinkExtractor {
    private static let trailingTrimCharacters = CharacterSet(charactersIn: ".,;:!?)]}>'\"，。；：！？）】》」』、")

    /// 从任意文本（单条 URL、多行 URL、抖音分享口令、X/YouTube 分享文案）中提取所有去重后的链接。
    static func extractLinks(from rawText: String) -> [ExtractedLink] {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        var results: [ExtractedLink] = []
        var seen = Set<String>()

        let pattern = #"https?://[^\s\u4E00-\u9FFF\u3000-\u303F\uFF00-\uFFEF<>"'`]+"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            let matches = regex.matches(in: trimmed, options: [], range: nsRange)

            for match in matches {
                guard let range = Range(match.range, in: trimmed) else { continue }
                var candidate = String(trimmed[range])
                candidate = trimTrailingPunctuation(candidate)
                appendCandidate(candidate, to: &results, seen: &seen)
            }
        }

        // 兜底使用系统 NSDataDetector，确保任何特殊排版文本里的链接都能提取出来
        if results.isEmpty,
           let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) {
            let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
            for match in detector.matches(in: trimmed, options: [], range: nsRange) {
                guard let url = match.url else { continue }
                appendCandidate(trimTrailingPunctuation(url.absoluteString), to: &results, seen: &seen)
            }
        }

        return results
    }

    private static func appendCandidate(
        _ candidate: String,
        to results: inout [ExtractedLink],
        seen: inout Set<String>
    ) {
        guard let url = URL(string: candidate),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host?.lowercased(),
              !host.isEmpty else {
            return
        }

        let normalized = url.absoluteString
        guard seen.insert(normalized).inserted else { return }

        let platform = detectPlatform(for: url)
        results.append(ExtractedLink(url: url, platform: platform))
    }

    static func detectPlatform(for url: URL) -> VideoPlatform {
        guard let host = url.host?.lowercased() else { return .generic }

        if host == "douyin.com" || host.hasSuffix(".douyin.com")
            || host == "iesdouyin.com" || host.hasSuffix(".iesdouyin.com") {
            return .douyin
        }

        if host == "youtube.com" || host.hasSuffix(".youtube.com")
            || host == "youtu.be" || host.hasSuffix(".youtu.be") {
            return .youtube
        }

        if host == "x.com" || host.hasSuffix(".x.com")
            || host == "twitter.com" || host.hasSuffix(".twitter.com")
            || host == "t.co" || host == "fxtwitter.com" || host == "vxtwitter.com" {
            return .x
        }

        return .generic
    }

    private static func trimTrailingPunctuation(_ input: String) -> String {
        var result = input
        while let last = result.unicodeScalars.last, trailingTrimCharacters.contains(last) {
            result.unicodeScalars.removeLast()
        }
        return result
    }
}
