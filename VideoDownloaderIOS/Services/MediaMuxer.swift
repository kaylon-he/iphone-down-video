import AVFoundation
import Foundation

enum MediaMuxerError: LocalizedError {
    case missingTracks
    case exportSessionCreationFailed
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingTracks:
            return "无法读取音视频轨道"
        case .exportSessionCreationFailed:
            return "无法创建视频导出会话"
        case .exportFailed(let reason):
            return "视频合并失败：\(reason)"
        }
    }
}

/// 基于 Apple 原生 AVFoundation 的无损音视频合并与 HLS 导出器（零第三方二进制依赖，输出直接兼容系统相册）。
enum MediaMuxer {
    /// 将分离的 MP4 视频轨与 M4A 音频轨无损封装合并为一个 MP4 文件。
    static func mux(videoURL: URL, audioURL: URL, outputURL: URL) async throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let composition = AVMutableComposition()
        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)

        let videoTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let audioTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        guard let sourceVideo = videoTracks.first, let sourceAudio = audioTracks.first else {
            throw MediaMuxerError.missingTracks
        }

        let videoDuration = try await videoAsset.load(.duration)
        let audioDuration = try await audioAsset.load(.duration)
        let finalDuration = CMTimeMinimum(videoDuration, audioDuration)
        let timeRange = CMTimeRange(start: .zero, duration: finalDuration)

        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ),
        let compAudio = composition.addMutableTrack(
            withMediaType: .audio,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw MediaMuxerError.missingTracks
        }

        try compVideo.insertTimeRange(timeRange, of: sourceVideo, at: .zero)
        let preferredTransform = try await sourceVideo.load(.preferredTransform)
        compVideo.preferredTransform = preferredTransform
        try compAudio.insertTimeRange(timeRange, of: sourceAudio, at: .zero)

        let presets = [AVAssetExportPresetPassthrough, AVAssetExportPresetHighestQuality]
        var lastError: Error = MediaMuxerError.exportSessionCreationFailed

        for preset in presets {
            if FileManager.default.fileExists(atPath: outputURL.path) {
                try? FileManager.default.removeItem(at: outputURL)
            }
            guard let exporter = AVAssetExportSession(asset: composition, presetName: preset) else {
                continue
            }
            exporter.outputURL = outputURL
            exporter.outputFileType = .mp4
            exporter.shouldOptimizeForNetworkUse = true

            await exporter.export()
            switch exporter.status {
            case .completed:
                return
            case .cancelled:
                throw ParserError.cancelled
            default:
                lastError = MediaMuxerError.exportFailed(exporter.error?.localizedDescription ?? "未知错误")
            }
        }

        throw lastError
    }

    /// 将 HLS (.m3u8) 视频流直接导出为本地 MP4。
    static func exportHLS(
        m3u8URL: URL,
        headers: [String: String],
        outputURL: URL
    ) async throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try? FileManager.default.removeItem(at: outputURL)
        }

        let options: [String: Any] = headers.isEmpty ? [:] : ["AVURLAssetHTTPHeaderFieldsKey": headers]
        let asset = AVURLAsset(url: m3u8URL, options: options)

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw MediaMuxerError.exportSessionCreationFailed
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true

        await exporter.export()
        switch exporter.status {
        case .completed:
            return
        case .cancelled:
            throw ParserError.cancelled
        default:
            throw MediaMuxerError.exportFailed(exporter.error?.localizedDescription ?? "HLS 导出失败")
        }
    }
}
