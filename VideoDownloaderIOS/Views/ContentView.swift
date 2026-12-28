import SwiftUI
import UIKit

struct ContentView: View {
    @EnvironmentObject private var manager: DownloadManager

    @State private var inputText: String = ""
    @State private var lastInputLength: Int = 0
    @AppStorage("vd_selectedFilter") private var selectedFilter: TaskFilter = .all
    @State private var playingTask: VideoTask?
    @State private var viewingImagesTask: VideoTask?
    @State private var loginPlatform: VideoPlatform?
    @State private var loggedInPlatforms: Set<VideoPlatform> = []
    @State private var showClearConfirmation = false
    @State private var showSettingsSheet = false
    @State private var showFilterSheet = false
    @FocusState private var isInputFocused: Bool

    private var detectedCount: Int {
        LinkExtractor.extractLinks(from: inputText).count
    }

    private var displayedTasks: [VideoTask] {
        manager.filteredTasks(for: selectedFilter)
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(spacing: 18) {
                        inputComposerCard
                        filterAndActionsSection
                        taskCardsSection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 48)
                }
                .background(Color(.systemGroupedBackground))
                .scrollDismissesKeyboard(.interactively)

                if let toast = manager.toastMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundColor(.green)
                        Text(toast)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(
                        Capsule()
                            .fill(.regularMaterial)
                            .shadow(color: .black.opacity(0.22), radius: 14, y: 6)
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
                    .padding(.bottom, 22)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .animation(.spring(response: 0.3, dampingFraction: 0.82), value: manager.toastMessage)
                }
            }
            .navigationTitle("媒体下载器")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        ForEach([VideoPlatform.douyin, .youtube, .x]) { platform in
                            Button {
                                loginPlatform = platform
                            } label: {
                                let loggedIn = loggedInPlatforms.contains(platform)
                                Label(
                                    loggedIn ? "\(platform.displayName)（已登录）" : "登录 \(platform.displayName)",
                                    systemImage: loggedIn ? "checkmark.circle.fill" : "person.crop.circle"
                                )
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: loggedInPlatforms.isEmpty ? "person.crop.circle" : "person.crop.circle.badge.checkmark")
                                .font(.body)
                        }
                        .accessibilityLabel("账号登录")
                    }

                    Button {
                        showFilterSheet = true
                    } label: {
                        Image(systemName: selectedFilter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .font(.body)
                    }
                    .accessibilityLabel("筛选任务")

                    Button {
                        showSettingsSheet = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                            .font(.body)
                    }
                    .accessibilityLabel("下载偏好设置")
                }
            }
            .task {
                await refreshLoginStatuses()
            }
            .sheet(item: $playingTask) { task in
                if let url = manager.localFileURL(for: task.id) {
                    VideoPlayerSheet(task: task, fileURL: url) {
                        manager.saveToPhotos(taskID: task.id)
                    }
                }
            }
            .sheet(item: $viewingImagesTask) { task in
                let urls = manager.localImageURLs(for: task.id)
                ImageGallerySheet(task: task, imageURLs: urls) {
                    manager.saveToPhotos(taskID: task.id)
                }
            }
            .sheet(item: $loginPlatform) { platform in
                InAppBrowserSheet(platform: platform) {
                    Task {
                        await refreshLoginStatuses()
                    }
                }
            }
            .sheet(isPresented: $showSettingsSheet) {
                DownloadSettingsSheet()
                    .environmentObject(manager)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showFilterSheet) {
                TaskFilterSheet(selectedFilter: $selectedFilter)
                    .environmentObject(manager)
                    .presentationDetents([.medium])
                    .presentationDragIndicator(.visible)
            }
            .alert("清空「\(selectedFilter.title)」记录？", isPresented: $showClearConfirmation) {
                Button("仅清空记录", role: .destructive) {
                    manager.clearRecords(for: selectedFilter)
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清除当前筛选下的 \(displayedTasks.count) 条软件记录。已下载的本地文件和系统相册内容不会被删除。")
            }
        }
    }

    // MARK: - Input Composer

    private var inputComposerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                HStack(spacing: 6) {
                    Image(systemName: "link.badge.plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.accentColor)
                    Text("添加链接")
                        .font(.subheadline.weight(.semibold))
                }
                Spacer()
                if detectedCount > 0 {
                    Text("已识别 \(detectedCount) 条")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.accentColor)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                } else {
                    Text("抖音 · YouTube · X · 直链")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            ZStack(alignment: .topTrailing) {
                ZStack(alignment: .topLeading) {
                    if inputText.isEmpty {
                        Text("粘贴视频/图文链接或整段分享文案，支持多行批量…")
                            .font(.subheadline)
                            .foregroundColor(Color(.tertiaryLabel))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 12)
                            .allowsHitTesting(false)
                    }

                    TextEditor(text: $inputText)
                        .font(.subheadline)
                        .frame(minHeight: 62, maxHeight: 112)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .padding(.trailing, inputText.isEmpty ? 0 : 28)
                        .scrollContentBackground(.hidden)
                        .focused($isInputFocused)
                        .onChange(of: inputText) { newValue in
                            let delta = newValue.count - lastInputLength
                            lastInputLength = newValue.count
                            if delta >= 12 && !LinkExtractor.extractLinks(from: newValue).isEmpty {
                                let count = manager.submitInput(newValue)
                                if count > 0 {
                                    isInputFocused = false
                                    inputText = ""
                                    lastInputLength = 0
                                    syncFilterAfterSubmit()
                                }
                            }
                        }
                }

                if !inputText.isEmpty {
                    Button {
                        inputText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundColor(Color(.tertiaryLabel))
                            .padding(10)
                    }
                    .accessibilityLabel("清空输入")
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )

            HStack(spacing: 10) {
                Button {
                    pasteAndAdd()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.subheadline.weight(.semibold))
                        Text(manager.autoParseOnAdd ? "粘贴并解析" : "粘贴添加")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    submitCurrentText()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: manager.autoParseOnAdd ? "play.fill" : "plus")
                            .font(.subheadline.weight(.semibold))
                        Text(manager.autoParseOnAdd ? "立即解析" : "加入队列")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundColor(detectedCount > 0 ? .accentColor : Color(.tertiaryLabel))
                    .frame(maxWidth: .infinity)
                    .frame(height: 44)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(detectedCount > 0 ? Color.accentColor.opacity(0.12) : Color(.secondarySystemGroupedBackground))
                    )
                }
                .buttonStyle(.plain)
                .disabled(detectedCount == 0)
            }
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.systemBackground))
                .shadow(color: Color.black.opacity(0.04), radius: 10, y: 4)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(.separator).opacity(0.25), lineWidth: 0.5)
        )
    }

    // MARK: - Pending Parse CTA

    @ViewBuilder
    private var filterAndActionsSection: some View {
        // 待解析批量启动横幅（独立卡片，精致渐变，大点击区域）
        if manager.pendingParseCount > 0 {
            Button {
                manager.startParsingAllPending()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        Circle()
                            .fill(Color.white.opacity(0.2))
                            .frame(width: 34, height: 34)
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("有 \(manager.pendingParseCount) 条任务等待解析")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                        Text("点击一键批量解析队列中的链接")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.82))
                    }

                    Spacer()

                    Text("开始解析")
                        .font(.footnote.weight(.bold))
                        .foregroundColor(Color(red: 0.12, green: 0.14, blue: 0.18))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(Color.white))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.14, green: 0.16, blue: 0.22),
                                    Color(red: 0.22, green: 0.26, blue: 0.35)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .shadow(color: Color.black.opacity(0.12), radius: 10, y: 4)
                )
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Task List Section

    private var taskCardsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                // 展示当前筛选状态，点击打开与「下载偏好」同样大小的半屏筛选弹窗
                Button {
                    showFilterSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: filterIcon(for: selectedFilter))
                            .font(.caption.weight(.semibold))
                            .foregroundColor(filterTint(for: selectedFilter))
                        Text("当前筛选：\(selectedFilter.title)")
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.primary)
                        Text("\(displayedTasks.count)")
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color(.tertiarySystemFill)))
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(
                        Capsule()
                            .fill(Color(.systemBackground))
                            .shadow(color: Color.black.opacity(0.03), radius: 4, y: 2)
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color(.separator).opacity(0.25), lineWidth: 0.5)
                    )
                }
                .buttonStyle(.plain)

                Spacer()

                if !displayedTasks.isEmpty {
                    Button(role: .destructive) {
                        showClearConfirmation = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "trash")
                                .font(.caption)
                            Text("清空记录")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundColor(.red.opacity(0.85))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(Color.red.opacity(0.08))
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)

            if displayedTasks.isEmpty {
                VStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color(.secondarySystemGroupedBackground))
                            .frame(width: 56, height: 56)
                        Image(systemName: selectedFilter == .all ? "arrow.down.circle" : filterIcon(for: selectedFilter))
                            .font(.title2)
                            .foregroundColor(Color(.tertiaryLabel))
                    }
                    Text(emptyStateTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    Text(emptyStateSubtitle)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 36)
                .background(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(Color(.systemBackground))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(Color(.separator).opacity(0.2), lineWidth: 0.5)
                )
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(displayedTasks) { task in
                        TaskCardView(
                            task: task,
                            onStartParse: { manager.startParsing(taskID: task.id) },
                            onPreview: {
                                if task.mediaType == .images {
                                    viewingImagesTask = task
                                } else {
                                    playingTask = task
                                }
                            },
                            onDownload: { manager.startDownload(taskID: task.id) },
                            onReparse: { manager.startParsing(taskID: task.id) },
                            onSaveToPhotos: { manager.saveToPhotos(taskID: task.id) },
                            onSelectFormat: { formatID in
                                manager.selectFormat(taskID: task.id, formatID: formatID)
                            },
                            onDelete: { manager.deleteTask(taskID: task.id) },
                            onOpenLogin: { loginPlatform = task.platform }
                        )
                    }
                }
            }
        }
    }

    // MARK: - Styling Helpers

    private func filterIcon(for filter: TaskFilter) -> String {
        switch filter {
        case .all: return "square.grid.2x2"
        case .pendingParse: return "clock"
        case .parsed: return "arrow.down.circle"
        case .succeeded: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        }
    }

    private func filterTint(for filter: TaskFilter) -> Color {
        switch filter {
        case .all: return .accentColor
        case .pendingParse: return Color(red: 0.88, green: 0.50, blue: 0.12)
        case .parsed: return Color(red: 0.18, green: 0.48, blue: 0.92)
        case .succeeded: return Color(red: 0.16, green: 0.65, blue: 0.40)
        case .failed: return Color(red: 0.85, green: 0.25, blue: 0.25)
        }
    }

    private var emptyStateTitle: String {
        switch selectedFilter {
        case .all: return "还没有下载任务"
        case .pendingParse: return "没有待解析任务"
        case .parsed: return "没有进行中的任务"
        case .succeeded: return "还没有已完成的任务"
        case .failed: return "没有失败的任务"
        }
    }

    private var emptyStateSubtitle: String {
        if selectedFilter == .all {
            return "复制抖音、YouTube 或 X 的链接后，点击上方「粘贴添加」即可开始。"
        }
        return "可切换其他状态查看已有任务。"
    }

    private func refreshLoginStatuses() async {
        var result = Set<VideoPlatform>()
        for platform in [VideoPlatform.douyin, .youtube, .x] {
            if await WebViewSniffer.shared.isLoggedIn(platform: platform) {
                result.insert(platform)
            }
        }
        loggedInPlatforms = result
    }

    private func pasteAndAdd() {
        isInputFocused = false
        guard let pasted = UIPasteboard.general.string, !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            manager.showToast("剪贴板里没有文本")
            return
        }
        let count = manager.submitInput(pasted)
        if count > 0 {
            inputText = ""
            lastInputLength = 0
            syncFilterAfterSubmit()
        } else {
            lastInputLength = pasted.count
            inputText = pasted
        }
    }

    private func submitCurrentText() {
        isInputFocused = false
        let count = manager.submitInput(inputText)
        if count > 0 {
            inputText = ""
            lastInputLength = 0
            syncFilterAfterSubmit()
        }
    }

    private func syncFilterAfterSubmit() {
        if !manager.autoParseOnAdd && selectedFilter != .all && selectedFilter != .pendingParse {
            selectedFilter = .pendingParse
        } else if manager.autoParseOnAdd && selectedFilter != .all {
            selectedFilter = .all
        }
    }
}

/// 偏好设置弹窗：将 3 个自动化开关收进顶部设置入口，让主界面更清爽聚焦。
private struct DownloadSettingsSheet: View {
    @EnvironmentObject private var manager: DownloadManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle(isOn: $manager.autoParseOnAdd) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("粘贴后立即解析")
                                .font(.body)
                            Text("开启后添加链接立即解析；关闭则先进入待解析队列")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Toggle(isOn: $manager.autoDownloadAfterParse) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("解析后自动下载最高画质 / 原图")
                                .font(.body)
                            Text("关闭后可先选择清晰度再手动下载")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    Toggle(isOn: $manager.autoSaveToPhotos) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("下载完成后自动保存到相册")
                                .font(.body)
                            Text("视频和图片/图集自动写入系统「照片」")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("自动化流程")
                }
            }
            .navigationTitle("下载偏好")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

/// 任务筛选半屏弹窗：与「下载偏好」保持一致的大面板交互，避免小下拉菜单误触。
private struct TaskFilterSheet: View {
    @EnvironmentObject private var manager: DownloadManager
    @Binding var selectedFilter: TaskFilter
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(TaskFilter.allCases) { filter in
                        let count = manager.count(for: filter)
                        let isSelected = selectedFilter == filter

                        Button {
                            selectedFilter = filter
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: iconName(for: filter))
                                    .font(.body.weight(.semibold))
                                    .foregroundColor(tintColor(for: filter))
                                    .frame(width: 24)

                                Text(filter.title)
                                    .font(.body)
                                    .foregroundColor(.primary)

                                Spacer()

                                Text("\(count) 项")
                                    .font(.subheadline.monospacedDigit())
                                    .foregroundColor(.secondary)

                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.accentColor)
                                    .opacity(isSelected ? 1 : 0)
                            }
                            .contentShape(Rectangle())
                        }
                    }
                } header: {
                    Text("按任务状态筛选")
                }
            }
            .navigationTitle("筛选任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func iconName(for filter: TaskFilter) -> String {
        switch filter {
        case .all: return "square.grid.2x2"
        case .pendingParse: return "clock"
        case .parsed: return "arrow.down.circle"
        case .succeeded: return "checkmark.circle"
        case .failed: return "exclamationmark.circle"
        }
    }

    private func tintColor(for filter: TaskFilter) -> Color {
        switch filter {
        case .all: return .accentColor
        case .pendingParse: return Color(red: 0.88, green: 0.50, blue: 0.12)
        case .parsed: return Color(red: 0.18, green: 0.48, blue: 0.92)
        case .succeeded: return Color(red: 0.16, green: 0.65, blue: 0.40)
        case .failed: return Color(red: 0.85, green: 0.25, blue: 0.25)
        }
    }
}
