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

    private enum PreviewMode {
        case renderedOrSchematic
        case forceSchematic
    }

    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var settings: AppSettings

    @State private var selectedTab: InspectorTab = .general
    @State private var previewMode: PreviewMode = .renderedOrSchematic
    @State private var backgroundHexText = ""
    @State private var metadataHexText = ""

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _settings = ObservedObject(wrappedValue: viewModel.settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 顶部标题区（复刻图 2 “编辑规则 + 蓝色小图标 + 副标题说明”）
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
                            Text("调整网格行列、背景配色与元数据排版，实时预览输出效果")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()
                    }
                    .padding(.bottom, 2)

                    // 卡片 1：实时预览画布（纯白干净圆角卡片，无脏阴影）
                    ForelSectionHeader(
                        title: "实时预览",
                        trailing: AnyView(
                            HStack(spacing: 6) {
                                Button {
                                    previewMode = (previewMode == .renderedOrSchematic) ? .forceSchematic : .renderedOrSchematic
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: previewMode == .forceSchematic ? "photo" : "square.grid.3x3")
                                            .font(.system(size: 10.5))
                                        Text(previewMode == .forceSchematic ? "看实拍图" : "看示意图")
                                            .font(.system(size: 11, weight: .medium))
                                    }
                                }
                                .buttonStyle(ForelCapsuleButtonStyle())

                                if let url = viewModel.selectedVideo?.url {
                                    Button {
                                        NSWorkspace.shared.open(url)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 9.5))
                                            Text("播放")
                                                .font(.system(size: 11, weight: .medium))
                                        }
                                    }
                                    .buttonStyle(ForelCapsuleButtonStyle())
                                }
                            }
                        )
                    )

                    ForelGroupCard(padding: 12) {
                        VStack(spacing: 10) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color.primary.opacity(0.035))

                                if let item = viewModel.selectedVideo, case .generating = item.status {
                                    ProgressView("正在生成预览...")
                                        .padding(40)
                                } else if previewMode == .renderedOrSchematic, let rendered = viewModel.selectedVideo?.previewImage {
                                    Image(nsImage: rendered)
                                        .resizable()
                                        .scaledToFit()
                                        .padding(6)
                                } else {
                                    LiveGridSchematicPreview(
                                        settings: settings,
                                        selectedVideo: viewModel.selectedVideo
                                    )
                                    .padding(8)
                                }
                            }
                            .frame(minHeight: 190, maxHeight: 240)

                            HStack {
                                Text("00:00:00")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                Capsule()
                                    .fill(Color.accentColor.opacity(0.22))
                                    .frame(height: 4)
                                    .overlay(alignment: .leading) {
                                        Capsule()
                                            .fill(Color.accentColor)
                                            .frame(width: viewModel.selectedVideo != nil ? 120 : 0, height: 4)
                                    }

                                Text(formattedSelectedDuration)
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    // 卡片 2：参数编辑区（复刻图 2 蓝白胶囊分段条 + 纯白行分隔设置卡片）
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
                .padding(18)
            }

            ForelCardDivider()

            // 底部固定操作栏（1:1 复刻图 2 底部“左侧状态/预置 + 右侧白胶囊 & 蓝实心胶囊主按钮”）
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
                .background(Capsule().fill(Color.white.opacity(0.9)))
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.13), lineWidth: 1))

                Spacer()

                Button("重置预览") {
                    viewModel.invalidatePreviews()
                }
                .buttonStyle(ForelCapsuleButtonStyle())
                .disabled(viewModel.videos.isEmpty)

                Button("应用于所有文件") {
                    viewModel.invalidatePreviews()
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
        }
        .onChange(of: settings.backgroundRed) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.backgroundGreen) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.backgroundBlue) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.metadataTextRed) { _ in metadataHexText = settings.metadataTextHexCode }
        .onChange(of: settings.metadataTextGreen) { _ in metadataHexText = settings.metadataTextHexCode }
        .onChange(of: settings.metadataTextBlue) { _ in metadataHexText = settings.metadataTextHexCode }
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

    private var formattedSelectedDuration: String {
        guard let sec = viewModel.selectedVideo?.duration, sec > 0 else { return "00:00:00" }
        let total = Int(sec.rounded())
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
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

@MainActor
private struct LiveGridSchematicPreview: View {
    @ObservedObject var settings: AppSettings
    let selectedVideo: VideoItem?

    var body: some View {
        let bgColor = Color(
            red: settings.backgroundRed,
            green: settings.backgroundGreen,
            blue: settings.backgroundBlue
        )
        let textColor = Color(
            red: settings.metadataTextRed,
            green: settings.metadataTextGreen,
            blue: settings.metadataTextBlue
        )
        let rawSpacing = Double(settings.thumbnailSpacingText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultThumbnailSpacing)
        let visualSpacing = CGFloat(min(12, max(1, rawSpacing * 0.35)))

        VStack(alignment: .leading, spacing: visualSpacing) {
            if hasAnyMetadataHeader {
                VStack(alignment: .leading, spacing: 2) {
                    if settings.showFileName {
                        Text(selectedVideo?.fileName ?? "示例视频文件.mp4")
                            .font(.system(size: 10.5, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        if settings.showResolution { Text("1920×1080") }
                        if settings.showDuration { Text("00:24:30") }
                        if settings.showFileSize { Text("1.2 GB") }
                        if settings.showVideoCodec { Text("HEVC") }
                    }
                    .font(.system(size: 8.5))
                    .opacity(0.85)
                }
                .foregroundStyle(textColor)
                .padding(.horizontal, 4)
            }

            VStack(spacing: visualSpacing) {
                ForEach(0..<max(1, settings.rows), id: \.self) { _ in
                    HStack(spacing: visualSpacing) {
                        ForEach(0..<max(1, settings.columns), id: \.self) { _ in
                            ZStack(alignment: .bottomTrailing) {
                                RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                                    .fill(Color.gray.opacity(0.72))
                                    .overlay {
                                        Image(systemName: "photo")
                                            .font(.system(size: 11))
                                            .foregroundStyle(.black.opacity(0.55))
                                    }

                                if settings.showTimestamp {
                                    Text("00:05")
                                        .font(.system(size: 6.5, design: .monospaced))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 2)
                                        .background(Capsule().fill(Color.black.opacity(0.45)))
                                        .padding(2)
                                }
                            }
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        }
                    }
                }
            }
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(bgColor)
        )
    }

    private var hasAnyMetadataHeader: Bool {
        settings.showFileName || settings.showDuration || settings.showFileSize ||
        settings.showResolution || settings.showBitrate || settings.showVideoCodec || settings.showAudioCodec
    }
}
