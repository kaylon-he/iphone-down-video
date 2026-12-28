import SwiftUI

struct TaskCardView: View {
    let task: VideoTask
    let onStartParse: () -> Void
    let onPreview: () -> Void
    let onDownload: () -> Void
    let onReparse: () -> Void
    let onSaveToPhotos: () -> Void
    let onSelectFormat: (String) -> Void
    let onDelete: () -> Void
    let onOpenLogin: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                thumbnailView

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        platformLabel
                        statusBadge
                        Spacer(minLength: 4)
                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundColor(Color(.tertiaryLabel))
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if task.status == .downloading || task.status == .muxing || task.status == .savingToPhotos {
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: task.progress)
                        .tint(.accentColor)
                    HStack {
                        Text(task.status.label)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                        if let speed = task.speedText, !speed.isEmpty {
                            Text(speed)
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        Text("\(Int(task.progress * 100))%")
                            .font(.caption.monospacedDigit().weight(.medium))
                            .foregroundColor(.primary)
                    }
                }
                .padding(.top, 2)
            }

            if let error = task.errorMessage, !error.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(.top, 1)
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if error.contains("登录") || error.contains("验证") {
                        Button {
                            onOpenLogin()
                        } label: {
                            Label("打开内置浏览器登录 \(task.platform.displayName)", systemImage: "safari")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.accentColor)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(Color.accentColor.opacity(0.1))
                                )
                        }
                        .buttonStyle(.plain)
                    } else if error.contains("重新解析") {
                        Button {
                            onReparse()
                        } label: {
                            Label("重新解析链接", systemImage: "arrow.clockwise")
                                .font(.caption.weight(.semibold))
                                .foregroundColor(.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.red.opacity(0.06))
                )
            }

            if showsActionBar {
                Divider()
                    .opacity(0.45)
                actionBar
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.035), radius: 8, y: 3)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color(.separator).opacity(0.22), lineWidth: 0.5)
        )
    }

    private var showsActionBar: Bool {
        switch task.status {
        case .downloading, .muxing, .savingToPhotos:
            return false
        default:
            return true
        }
    }

    private var subtitleParts: [String] {
        var parts: [String] = []
        if task.mediaType == .images {
            parts.append(task.imageCount > 1 ? "图集 \(task.imageCount) 张" : "图片")
        }
        if let author = task.author, !author.isEmpty {
            parts.append(author)
        }
        if let size = task.fileSize, size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        return parts
    }

    private var thumbnailView: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let thumb = task.thumbnailURL {
                    AsyncImage(url: thumb) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            placeholderThumb
                        }
                    }
                } else {
                    placeholderThumb
                }
            }
            .frame(width: 104, height: 68)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color(.separator).opacity(0.2), lineWidth: 0.5)
            )
            .onTapGesture {
                if task.status == .completed {
                    onPreview()
                }
            }

            if task.mediaType == .images, task.imageCount > 0 {
                Text("\(task.imageCount) 张")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .padding(5)
            } else if let duration = task.duration, duration > 0 {
                Text(formatDuration(duration))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.72)))
                    .padding(5)
            }
        }
    }

    private var placeholderThumb: some View {
        ZStack {
            Color(.secondarySystemGroupedBackground)
            Image(systemName: task.mediaType == .images ? "photo.on.rectangle.angled" : (task.status == .completed ? "play.circle.fill" : "film"))
                .font(.title3)
                .foregroundColor(Color(.tertiaryLabel))
        }
    }

    private var platformLabel: some View {
        Text(task.platform.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundColor(platformColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(platformColor.opacity(0.12)))
    }

    private var platformColor: Color {
        switch task.platform {
        case .douyin: return Color(red: 0.90, green: 0.22, blue: 0.45)
        case .youtube: return Color(red: 0.88, green: 0.18, blue: 0.18)
        case .x: return .primary
        case .generic: return Color(red: 0.18, green: 0.48, blue: 0.92)
        }
    }

    private var statusBadge: some View {
        Text(task.savedToPhotos && task.status == .completed ? "已存相册" : task.status.label)
            .font(.caption2.weight(.semibold))
            .foregroundColor(statusColor)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Capsule().fill(statusColor.opacity(0.12)))
    }

    private var statusColor: Color {
        switch task.status {
        case .pendingParse: return Color(red: 0.88, green: 0.50, blue: 0.12)
        case .completed: return Color(red: 0.16, green: 0.65, blue: 0.40)
        case .failed, .parseFailed: return Color(red: 0.85, green: 0.25, blue: 0.25)
        case .parsing, .downloading, .muxing, .savingToPhotos: return .accentColor
        case .parsed: return Color(red: 0.18, green: 0.48, blue: 0.92)
        }
    }

    @ViewBuilder
    private var actionBar: some View {
        HStack(spacing: 8) {
            if !task.formats.isEmpty && (task.status == .parsed || task.status == .failed || task.status == .completed) {
                if task.mediaType == .images {
                    Text(task.selectedFormat?.label ?? "原图")
                        .font(.caption.weight(.medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                } else {
                    Menu {
                        ForEach(task.formats) { format in
                            Button {
                                onSelectFormat(format.id)
                            } label: {
                                HStack {
                                    Text(format.label)
                                    if format.id == task.selectedFormat?.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(task.selectedFormat?.label ?? "选择清晰度")
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .font(.caption.weight(.medium))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                    }
                }
            }

            Spacer(minLength: 4)

            switch task.status {
            case .pendingParse:
                Button(action: onStartParse) {
                    Label("开始解析", systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(red: 0.16, green: 0.18, blue: 0.24))
                        )
                }
                .buttonStyle(.plain)

            case .parsing:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("解析中…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

            case .parsed:
                Button(action: onDownload) {
                    Label(task.mediaType == .images ? "下载图片" : "开始下载", systemImage: "arrow.down")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor)
                        )
                }
                .buttonStyle(.plain)

            case .parseFailed:
                Button(action: onReparse) {
                    Label("重新解析", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor.opacity(0.12))
                        )
                }
                .buttonStyle(.plain)

            case .failed:
                Button(action: onDownload) {
                    Label("重试下载", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 36)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor)
                        )
                }
                .buttonStyle(.plain)

            case .completed:
                Button(action: onPreview) {
                    Label(task.mediaType == .images ? "看图" : "播放", systemImage: task.mediaType == .images ? "photo" : "play.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color(.secondarySystemGroupedBackground))
                        )
                }
                .buttonStyle(.plain)

                Button(action: onSaveToPhotos) {
                    Label(task.savedToPhotos ? "再次保存" : "存相册", systemImage: "square.and.arrow.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.accentColor)
                        )
                }
                .buttonStyle(.plain)

            case .downloading, .muxing, .savingToPhotos:
                EmptyView()
            }
        }
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
