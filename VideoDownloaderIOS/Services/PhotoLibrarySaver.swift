import Foundation
import ImageIO
import Photos
import UIKit

enum PhotoLibraryError: LocalizedError {
    case permissionDenied
    case fileNotFound
    case invalidImageData(String)
    case saveFailed(String)

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "未获得系统相册写入权限，请在「设置 -> 隐私与安全性 -> 照片」中允许添加照片。"
        case .fileNotFound:
            return "本地媒体文件不存在，请点击重试下载"
        case .invalidImageData(let detail):
            return "本地图片文件无法解码（\(detail)），请点击重新解析后再下载"
        case .saveFailed(let reason):
            return "保存到系统相册失败：\(reason)"
        }
    }
}

enum PhotoLibrarySaver {
    /// 将本地视频文件保存到 iOS 系统相册。
    static func saveVideo(at fileURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw PhotoLibraryError.fileNotFound
        }

        let status = await requestAddOnlyPermission()
        guard status == .authorized || status == .limited else {
            throw PhotoLibraryError.permissionDenied
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: fileURL)
            }) { success, error in
                if success {
                    continuation.resume()
                } else {
                    let message = error?.localizedDescription ?? "视频编码可能不被系统相册支持"
                    continuation.resume(throwing: PhotoLibraryError.saveFailed(message))
                }
            }
        }
    }

    /// 将一张或多张本地图片保存到 iOS 系统相册。
    /// 使用 ImageIO + PHAssetCreationRequest 自动将 WebP / HEIC / 无后缀图片转为标准 JPEG/PNG 数据写入，避免相册拒收。
    static func saveImages(at fileURLs: [URL]) async throws {
        let existing = fileURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existing.isEmpty else {
            throw PhotoLibraryError.fileNotFound
        }

        let status = await requestAddOnlyPermission()
        guard status == .authorized || status == .limited else {
            throw PhotoLibraryError.permissionDenied
        }

        var preparedPayloads: [(data: Data, isPNG: Bool)] = []
        for url in existing {
            if let payload = decodeToPhotoLibraryPayload(fileURL: url) {
                preparedPayloads.append(payload)
            }
        }

        guard !preparedPayloads.isEmpty else {
            throw PhotoLibraryError.invalidImageData("可能是防盗链返回了非图片内容或格式不支持")
        }

        // 逐张写入，避免单张异常导致整组全部回滚
        var lastError: Error?
        var savedCount = 0

        for payload in preparedPayloads {
            do {
                try await saveSingleImageData(payload.data, isPNG: payload.isPNG)
                savedCount += 1
            } catch {
                lastError = error
            }
        }

        if savedCount == 0 {
            throw lastError ?? PhotoLibraryError.saveFailed("未能写入任何图片")
        }
    }

    private static func saveSingleImageData(_ data: Data, isPNG: Bool) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges({
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = isPNG ? "public.png" : "public.jpeg"
                request.addResource(with: .photo, data: data, options: options)
            }) { success, error in
                if success {
                    continuation.resume()
                } else {
                    let message = error?.localizedDescription ?? "相册写入被拒绝"
                    continuation.resume(throwing: PhotoLibraryError.saveFailed(message))
                }
            }
        }
    }

    private static func decodeToPhotoLibraryPayload(fileURL: URL) -> (data: Data, isPNG: Bool)? {
        // 优先用 ImageIO 解码（兼容 JPEG / PNG / WebP / HEIC / GIF 首帧，且不依赖文件后缀名）
        if let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
           let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) {
            let uiImage = UIImage(cgImage: cgImage)
            if let jpeg = uiImage.jpegData(compressionQuality: 0.95) {
                return (jpeg, false)
            }
            if let png = uiImage.pngData() {
                return (png, true)
            }
        }

        // 兜底用 UIImage 直接读取
        if let uiImage = UIImage(contentsOfFile: fileURL.path) {
            if let jpeg = uiImage.jpegData(compressionQuality: 0.95) {
                return (jpeg, false)
            }
            if let png = uiImage.pngData() {
                return (png, true)
            }
        }

        return nil
    }

    private static func requestAddOnlyPermission() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if current != .notDetermined {
            return current
        }
        return await withCheckedContinuation { continuation in
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
                continuation.resume(returning: status)
            }
        }
    }
}
