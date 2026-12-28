import AppKit
import SwiftUI

@MainActor
struct PreviewPane: View {
    private enum InspectorTab: String, CaseIterable, Identifiable {
        case general = "常用"
        case grid = "网格"
        case gridText = "网格文本"
        case metadata = "元数据"

        var id: String { rawValue }
    }

    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var settings: AppSettings
    @ObservedObject private var livePreviewStore = LiveGridPreviewStore.shared
    @StateObject private var playerController = InlineVideoPlayerController()

    @State private var selectedTab: InspectorTab = .general
    @State private var backgroundHexText = ""
    @State private var metadataHexText = ""
    @State private var appliedToastVisible = false

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _settings = ObservedObject(wrappedValue: viewModel.settings)
    }

    private var currentSpec: GridRenderSettingsSnapshot {
        GridRenderSettingsSnapshot.from(settings)
    }

    private var videoIDs: [UUID] {
        viewModel.videos.map(\.id)
    }

    private var videosMetaSignature: Int {
        var hasher = Hasher()
        for v in viewModel.videos {
            hasher.combine(v.id)
            hasher.combine(Int(v.duration * 10))
            hasher.combine(Int(v.resolution.width))
            hasher.combine(v.fileSize)
            hasher.combine(v.videoCodec)
        }
        return hasher.finalize()
    }

    private var effectiveDuration: Double {
        if playerController.duration > 0 {
            return playerController.duration
        }
        return max(0, viewModel.selectedVideo?.duration ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部固定区：当前视频标题 + 实时预览画布（网格输出成片 / 内嵌视频播放 + 进度条）
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                            .frame(width: 32, height: 32)
                        Image(systemName: "square.grid.3x3.square")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(viewModel.selectedVideo?.fileName ?? "缩略图网格配置")
                            .font(.system(size: 14, weight: .bold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("导入即自动生成真实网格输出预览，也可直接在下方播放与拖动视频进度")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()
                }

                ForelSectionHeader(
                    title: "实时预览",
                    trailing: playerController.isVideoModeActive ? AnyView(
                        Button {
                            playerController.exitVideoModeToGrid()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "square.grid.3x3")
                                    .font(.system(size: 10.5))
                                Text("返回网格图")
                                    .font(.system(size: 11, weight: .medium))
                            }
                        }
                        .buttonStyle(ForelCapsuleButtonStyle())
                    ) : nil
                )

                ForelGroupCard(padding: 12) {
                    VStack(spacing: 10) {
                        // 实时预览主画布：默认显示当前视频真实网格成片；按播放或拖进度条时原地播放视频
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(
                                    playerController.isVideoModeActive
                                        ? Color.black
                                        : Color.primary.opacity(0.04)
                                )

                            if let selected = viewModel.selectedVideo {
                                if playerController.isVideoModeActive {
                                    InlineAVPlayerView(player: playerController.player)
                                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .onTapGesture {
                                            playerController.togglePlayPause()
                                        }
                                } else if let liveImg = livePreviewStore.previewImages[selected.id] ?? selected.previewImage {
                                    ZStack(alignment: .topTrailing) {
                                        Image(nsImage: liveImg)
                                            .resizable()
                                            .scaledToFit()
                                            .padding(4)

                                        if livePreviewStore.loadingIDs.contains(selected.id) {
                                            ProgressView()
                                                .controlSize(.small)
                                                .padding(8)
                                        }
                                    }
                                } else {
                                    VStack(spacing: 8) {
                                        ProgressView()
                                            .controlSize(.regular)
                                        Text("正在生成实时输出预览...")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            } else {
                                VStack(spacing: 8) {
                                    Image(systemName: "film.stack")
                                        .font(.system(size: 28, weight: .medium))
                                        .foregroundStyle(.secondary.opacity(0.5))
                                    Text("导入视频后自动在此显示实时输出预览")
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary.opacity(0.75))
                                }
                            }
                        }
                        .frame(height: 220)

                        // 原地播放 / 暂停 + 可拖拽视频进度条
                        HStack(spacing: 10) {
                            Button {
                                playerController.togglePlayPause()
                            } label: {
                                Image(systemName: playerController.isPlaying ? "pause.fill" : "play.fill")
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundStyle(viewModel.selectedVideo == nil ? Color.secondary : Color.white)
                                    .frame(width: 26, height: 26)
                                    .background(
                                        Circle()
                                            .fill(viewModel.selectedVideo == nil ? Color.primary.opacity(0.08) : Color.accentColor)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(viewModel.selectedVideo == nil)
                            .help(playerController.isPlaying ? "暂停播放" : "在预览框内播放视频")

                            Text(LiveGridPreviewStore.formatHMS(playerController.currentTime))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .leading)

                            Slider(
                                value: Binding(
                                    get: {
                                        min(playerController.currentTime, max(effectiveDuration, 0.1))
                                    },
                                    set: { newSec in
                                        playerController.scrub(to: newSec)
                                    }
                                ),
                                in: 0...max(effectiveDuration, 0.1),
                                onEditingChanged: { editing in
                                    playerController.handleScrubEditingChanged(editing)
                                }
                            )
                            .tint(.accentColor)
                            .disabled(viewModel.selectedVideo == nil)

                            Text(LiveGridPreviewStore.formatHMS(effectiveDuration))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 56, alignment: .trailing)
                        }
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)
            .padding(.bottom, 10)

            // 下半部分：参数规则滚动区（预览框固定在上方，调参数时始终可见）
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForelSectionHeader(title: "参数规则")

                    ForelSegmentedPicker(
                        options: InspectorTab.allCases.map { ($0.rawValue, $0) },
                        selection: $selectedTab,
                        fullWidth: true
                    )

                    ForelGroupCard {
                        switch selectedTab {
                        case .general:
                            generalRows
                        case .grid:
                            gridRows
                        case .gridText:
                            gridTextRows
                        case .metadata:
                            metadataRows
                        }
                    }
                }
                .padding(.horizontal, 18)
                .padding(.bottom, 14)
            }

            ForelCardDivider()

            // 底部预置与批量同步栏
            HStack(spacing: 10) {
                Menu {
                    Button("3 × 4 紧凑 (12 帧)") { applyPreset(rows: 3, columns: 4) }
                    Button("4 × 4 标准 (16 帧)") { applyPreset(rows: 4, columns: 4) }
                    Button("4 × 5 均衡 (20 帧)") { applyPreset(rows: 4, columns: 5) }
                    Button("5 × 6 经典 (30 帧)") { applyPreset(rows: 5, columns: 6) }
                    Button("6 × 6 密集 (36 帧)") { applyPreset(rows: 6, columns: 6) }
                } label: {
                    Text("预置：\(currentPresetLabel)")
                        .font(.system(size: 12, weight: .medium))
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color.primary.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))

                Spacer()

                if appliedToastVisible {
                    Text("✓ 已同步全部预览")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.green)
                }

                Button("应用于所有文件") {
                    playerController.exitVideoModeToGrid()
                    livePreviewStore.refreshPreviews(
                        videos: viewModel.videos,
                        prioritizedID: viewModel.selectedVideoID,
                        settings: settings,
                        forceAll: true
                    )
                    appliedToastVisible = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_500_000_000)
                        appliedToastVisible = false
                    }
                }
                .buttonStyle(ForelCapsuleButtonStyle(prominent: true))
                .disabled(viewModel.videos.isEmpty)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
        }
        .background(ForelCanvasBackground())
        .onAppear {
            backgroundHexText = settings.backgroundHexCode
            metadataHexText = settings.metadataTextHexCode
            syncSelectionAndPreviews()
        }
        .onDisappear {
            playerController.stopAll()
        }
        // 监听导入/删除队列变化：自动选中首个视频并为每个视频生成真实输出预览
        .task(id: videosMetaSignature) {
            syncSelectionAndPreviews()
        }
        // 监听当前选中视频切换：切换播放器源并置顶生成该视频预览
        .task(id: viewModel.selectedVideoID) {
            let item = viewModel.selectedVideo
            playerController.bindVideo(url: item?.url, fallbackDuration: item?.duration ?? 0)
            livePreviewStore.refreshPreviews(
                videos: viewModel.videos,
                prioritizedID: viewModel.selectedVideoID,
                settings: settings
            )
        }
        // 监听任意网格参数修改：若处于视频播放态则自动切回网格图，并实时重绘成片
        .task(id: currentSpec) {
            backgroundHexText = settings.backgroundHexCode
            metadataHexText = settings.metadataTextHexCode
            playerController.exitVideoModeToGrid()
            try? await Task.sleep(nanoseconds: 25_000_000)
            if !Task.isCancelled {
                livePreviewStore.refreshPreviews(
                    videos: viewModel.videos,
                    prioritizedID: viewModel.selectedVideoID,
                    settings: settings
                )
            }
        }
    }

    private func syncSelectionAndPreviews() {
        if !viewModel.videos.isEmpty {
            let hasValidSelection = viewModel.selectedVideoID != nil &&
                viewModel.videos.contains(where: { $0.id == viewModel.selectedVideoID })
            if !hasValidSelection {
                viewModel.selectedVideoID = viewModel.videos.first?.id
            }
        } else {
            playerController.bindVideo(url: nil, fallbackDuration: 0)
        }
        let item = viewModel.selectedVideo
        playerController.bindVideo(url: item?.url, fallbackDuration: item?.duration ?? 0)
        livePreviewStore.refreshPreviews(
            videos: viewModel.videos,
            prioritizedID: viewModel.selectedVideoID,
            settings: settings
        )
    }

    // MARK: - 四组干净分隔行内容

    private var generalRows: some View {
        VStack(spacing: 0) {
            ForelSettingRow(title: "画布背景色", subtitle: "缩略图四周留白与顶部信息区底色") {
                HStack(spacing: 8) {
                    ColorPicker("", selection: viewModel.backgroundColorBinding(), supportsOpacity: false)
                        .labelsHidden()
                    ForelRoundedTextField(placeholder: "BCC2CD", text: $backgroundHexText, width: 82)
                        .onChange(of: backgroundHexText) { newValue in
                            let filtered = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                            if filtered != newValue { backgroundHexText = filtered }
                            if filtered.count == 6 { _ = settings.updateBackgroundColorHex(filtered) }
                        }
                }
            }

            ForelCardDivider()

            ForelSettingRow(title: "边框与间距", subtitle: "画面之间的像素缝隙宽度") {
                HStack(spacing: 10) {
                    Slider(value: spacingSliderBinding, in: 0...40, step: 1)
                        .tint(.accentColor)
                        .frame(width: 110)
                    ForelRoundedTextField(
                        placeholder: "\(Int(AppSettings.defaultThumbnailSpacing))",
                        text: $settings.thumbnailSpacingText,
                        width: 52
                    )
                }
            }

            ForelCardDivider()

            ForelSettingRow(title: "输出格式") {
                ForelSegmentedPicker(
                    options: ExportFormat.allCases.map { ($0.displayName, $0) },
                    selection: $settings.exportFormat,
                    fullWidth: false
                )
            }

            ForelCardDivider()

            ForelSettingRow(title: "同时单独导出单帧图片", subtitle: "将每一格原尺寸截图另存至同级子文件夹") {
                Toggle("", isOn: $settings.exportSeparateThumbnails)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
        }
    }

    private var gridRows: some View {
        VStack(spacing: 0) {
            ForelSettingRow(title: "网格行数 × 列数", subtitle: "当前共截取 \(settings.rows * settings.columns) 帧视频画面") {
                HStack(spacing: 8) {
                    ForelCircleIconButton(systemName: "minus", disabled: settings.rows <= 1) {
                        if settings.rows > 1 { settings.rows -= 1 }
                    }
                    Text("\(settings.rows) 行")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 38)
                    ForelCircleIconButton(systemName: "plus", disabled: settings.rows >= 10) {
                        if settings.rows < 10 { settings.rows += 1 }
                    }

                    Text("×")
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 2)

                    ForelCircleIconButton(systemName: "minus", disabled: settings.columns <= 1) {
                        if settings.columns > 1 { settings.columns -= 1 }
                    }
                    Text("\(settings.columns) 列")
                        .font(.system(size: 12.5, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 38)
                    ForelCircleIconButton(systemName: "plus", disabled: settings.columns >= 10) {
                        if settings.columns < 10 { settings.columns += 1 }
                    }
                }
            }

            ForelCardDivider()

            ForelSettingRow(title: "自动计算单帧尺寸", subtitle: "关闭后可手动指定每一小格的宽高像素") {
                Toggle("", isOn: autoSizeBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            if !autoSizeBinding.wrappedValue {
                ForelCardDivider()

                ForelSettingRow(title: "自定义单帧宽高 (px)") {
                    HStack(spacing: 6) {
                        ForelRoundedTextField(placeholder: "480", text: $settings.thumbnailWidthText, width: 68)
                        Text("×").foregroundStyle(.secondary)
                        ForelRoundedTextField(placeholder: "270", text: $settings.thumbnailHeightText, width: 68)
                    }
                }
            }
        }
    }

    private var gridTextRows: some View {
        VStack(spacing: 0) {
            ForelSettingRow(title: "显示画面时间戳", subtitle: "在每一帧缩略图右下角标注对应时间点") {
                Toggle("", isOn: $settings.showTimestamp)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            ForelCardDivider()

            ForelSettingRow(title: "顶部信息文字颜色") {
                HStack(spacing: 8) {
                    ColorPicker("", selection: viewModel.metadataTextColorBinding(), supportsOpacity: false)
                        .labelsHidden()
                    ForelRoundedTextField(placeholder: "1E242B", text: $metadataHexText, width: 82)
                        .onChange(of: metadataHexText) { newValue in
                            let filtered = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                            if filtered != newValue { metadataHexText = filtered }
                            if filtered.count == 6 { _ = settings.updateMetadataTextColorHex(filtered) }
                        }
                }
            }

            ForelCardDivider()

            ForelSettingRow(title: "时间戳字号 (px)", subtitle: "留空则根据网格分辨率自动缩放") {
                ForelRoundedTextField(
                    placeholder: "自动",
                    text: $settings.timestampFontSizeText,
                    width: 72
                )
            }
        }
    }

    private var metadataRows: some View {
        VStack(spacing: 0) {
            HStack {
                Text("勾选需要在图片顶部展示的媒体字段")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("全选") { setAllMetadata(true) }
                    .buttonStyle(ForelCapsuleButtonStyle())
                Button("清空") { setAllMetadata(false) }
                    .buttonStyle(ForelCapsuleButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            ForelCardDivider()

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 0) {
                compactSwitchCell("视频文件名", isOn: $settings.showFileName)
                compactSwitchCell("文件大小", isOn: $settings.showFileSize)
                compactSwitchCell("分辨率清晰度", isOn: $settings.showResolution)
                compactSwitchCell("视频总时长", isOn: $settings.showDuration)
                compactSwitchCell("视频编码格式", isOn: $settings.showVideoCodec)
                compactSwitchCell("音频编码格式", isOn: $settings.showAudioCodec)
                compactSwitchCell("平均码率", isOn: $settings.showBitrate)
                compactSwitchCell("画面时间戳", isOn: $settings.showTimestamp)
            }
            .padding(.vertical, 4)
        }
    }

    private func compactSwitchCell(_ label: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
            Spacer()
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
    }

    // MARK: - Helpers

    private var spacingSliderBinding: Binding<Double> {
        Binding<Double>(
            get: {
                Double(settings.thumbnailSpacingText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultThumbnailSpacing)
            },
            set: { newValue in
                settings.thumbnailSpacingText = "\(Int(newValue.rounded()))"
            }
        )
    }

    private var autoSizeBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.thumbnailWidthText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                settings.thumbnailHeightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            },
            set: { isAuto in
                if isAuto {
                    settings.thumbnailWidthText = ""
                    settings.thumbnailHeightText = ""
                } else {
                    settings.thumbnailWidthText = "\(Int(AppSettings.defaultThumbnailWidth))"
                    settings.thumbnailHeightText = "\(Int(AppSettings.defaultThumbnailHeight))"
                }
            }
        )
    }

    private var currentPresetLabel: String {
        switch (settings.rows, settings.columns) {
        case (3, 4): return "3 × 4 紧凑"
        case (4, 4): return "4 × 4 标准"
        case (4, 5): return "4 × 5 均衡"
        case (5, 6): return "5 × 6 经典"
        case (6, 6): return "6 × 6 密集"
        default: return "\(settings.rows) × \(settings.columns)"
        }
    }

    private func applyPreset(rows: Int, columns: Int) {
        settings.rows = rows
        settings.columns = columns
    }

    private func setAllMetadata(_ enabled: Bool) {
        settings.showFileName = enabled
        settings.showFileSize = enabled
        settings.showResolution = enabled
        settings.showDuration = enabled
        settings.showVideoCodec = enabled
        settings.showAudioCodec = enabled
        settings.showBitrate = enabled
        settings.showTimestamp = enabled
    }
}
