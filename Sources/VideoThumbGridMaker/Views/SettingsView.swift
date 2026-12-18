import AppKit
import SwiftUI

@MainActor
struct SettingsView: View {
    private enum SettingsSection: String, CaseIterable, Identifiable {
        case general = "通用"
        case postAction = "任务完成"
        case typography = "排版字号"
        case about = "关于"

        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .general: return "gearshape.fill"
            case .postAction: return "checkmark.circle.fill"
            case .typography: return "textformat.size"
            case .about: return "info.circle.fill"
            }
        }

        var badgeColor: Color {
            switch self {
            case .general: return .blue
            case .postAction: return .green
            case .typography: return .orange
            case .about: return .cyan
            }
        }
    }

    @ObservedObject var settings: AppSettings
    let backgroundColor: Binding<Color>
    let metadataTextColor: Binding<Color>
    @Environment(\.dismiss) private var dismiss

    @AppStorage(ExportPreferenceStore.sameAsSourceKey) private var sameAsSource = true
    @AppStorage(ExportPreferenceStore.customOutputPathKey) private var customOutputPath = ""
    @AppStorage(ExportPreferenceStore.appendGridSizeKey) private var appendGridSizeToName = true
    @AppStorage(ExportPreferenceStore.openInPreviewKey) private var openInPreviewAfterExport = false
    @AppStorage(ExportPreferenceStore.revealInFinderKey) private var revealInFinderAfterExport = false
    @AppStorage(ExportPreferenceStore.removeAfterExportKey) private var removeAfterExport = false

    @State private var selectedSection: SettingsSection = .general

    var body: some View {
        VStack(spacing: 0) {
            // 顶部居中标题栏（复刻图 1 “设置” 顶栏）
            ZStack {
                Text("设置")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)

                HStack {
                    Spacer()
                    Button("完成") {
                        dismiss()
                    }
                    .buttonStyle(ForelCapsuleButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 16)
            }
            .frame(height: 44)
            .background(ForelCanvasBackground())

            ForelCardDivider()

            // 左右分栏主体：左侧磨砂导航栏 + 1px 分割线 + 右侧分组白卡片
            HStack(spacing: 0) {
                // 左侧导航栏（复刻图 1 蓝色高亮圆角条 + 彩色圆角图标）
                ZStack {
                    DesktopVibrancyBackground(material: .sidebar, blendingMode: .behindWindow)

                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(SettingsSection.allCases) { section in
                            let isSelected = (selectedSection == section)
                            Button {
                                selectedSection = section
                            } label: {
                                HStack(spacing: 10) {
                                    ForelSidebarIconBadge(
                                        systemName: section.iconName,
                                        color: section.badgeColor,
                                        isSelected: isSelected
                                    )
                                    Text(section.rawValue)
                                        .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .fill(isSelected ? Color.accentColor : Color.clear)
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    .padding(12)
                }
                .frame(width: 185)

                // 1px 垂直分割线
                Rectangle()
                    .fill(Color.primary.opacity(0.10))
                    .frame(width: 1)

                // 右侧内容区
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        switch selectedSection {
                        case .general:
                            generalSettingsCards
                        case .postAction:
                            postActionSettingsCards
                        case .typography:
                            typographySettingsCards
                        case .about:
                            aboutSettingsCards
                        }
                    }
                    .padding(24)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ForelCanvasBackground())
            }
        }
        .frame(width: 680, height: 500)
    }

    // MARK: - 1. 通用设置页

    private var generalSettingsCards: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                ForelSectionHeader(title: "导出位置")

                ForelGroupCard {
                    VStack(spacing: 0) {
                        ForelSettingRow(
                            title: "保存到原视频所在文件夹",
                            subtitle: "开启后支持多层子文件夹批量导出，缩略图将自动落回每个视频各自的目录。"
                        ) {
                            Toggle("", isOn: $sameAsSource)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }

                        if !sameAsSource {
                            ForelCardDivider()

                            HStack(spacing: 8) {
                                Image(systemName: "folder")
                                    .foregroundStyle(.secondary)
                                TextField(
                                    "自定义导出文件夹路径",
                                    text: Binding(
                                        get: {
                                            customOutputPath.isEmpty
                                                ? (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? "")
                                                : customOutputPath
                                        },
                                        set: { customOutputPath = $0 }
                                    )
                                )
                                .textFieldStyle(.plain)
                                .font(.system(size: 12))

                                Button("打开") {
                                    openCustomDirectory()
                                }
                                .buttonStyle(ForelCapsuleButtonStyle())

                                Button("选择...") {
                                    chooseCustomDirectory()
                                }
                                .buttonStyle(ForelCapsuleButtonStyle())
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                ForelSectionHeader(title: "渲染与命名")

                ForelGroupCard {
                    VStack(spacing: 0) {
                        ForelSettingRow(
                            title: "最大同时导出任务数",
                            subtitle: "并行调用硬件解码引擎处理多个视频，推荐保持最优 (4)。"
                        ) {
                            Picker("", selection: $settings.renderConcurrency) {
                                Text("1 线程").tag(1)
                                Text("2 线程").tag(2)
                                Text("3 线程").tag(3)
                                Text("最优 (4)").tag(4)
                                Text("6 线程").tag(6)
                                Text("8 线程").tag(8)
                            }
                            .labelsHidden()
                            .frame(width: 120)
                        }

                        ForelCardDivider()

                        ForelSettingRow(
                            title: "默认输出图片格式",
                            subtitle: "JPEG 体积更小适合归档，PNG 支持无损画质。"
                        ) {
                            ForelSegmentedPicker(
                                options: ExportFormat.allCases.map { ($0.displayName, $0) },
                                selection: $settings.exportFormat,
                                fullWidth: false
                            )
                        }

                        ForelCardDivider()

                        ForelSettingRow(
                            title: "附加网格尺寸后缀",
                            subtitle: "在文件名末尾添加 _grid_\(settings.rows)x\(settings.columns)，防止覆盖原视频同名海报。"
                        ) {
                            Toggle("", isOn: $appendGridSizeToName)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }

                        ForelCardDivider()

                        ForelSettingRow(
                            title: "同时导出单帧原图",
                            subtitle: "除网格大图外，单独将每一帧原始分辨率截图保存到同目录子文件夹。"
                        ) {
                            Toggle("", isOn: $settings.exportSeparateThumbnails)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. 任务完成后

    private var postActionSettingsCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForelSectionHeader(title: "自动化动作")

            ForelGroupCard {
                VStack(spacing: 0) {
                    ForelSettingRow(
                        title: "在“预览”中打开缩略图",
                        subtitle: "批量生成结束后自动使用 macOS 预览打开导出的缩略图。"
                    ) {
                        Toggle("", isOn: $openInPreviewAfterExport)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    ForelCardDivider()

                    ForelSettingRow(
                        title: "在 Finder 中高亮显示",
                        subtitle: "导出完成后自动打开访达并选中刚刚生成的图片文件。"
                    ) {
                        Toggle("", isOn: $revealInFinderAfterExport)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }

                    ForelCardDivider()

                    ForelSettingRow(
                        title: "自动清空已完成列表",
                        subtitle: "导出全部成功后自动清空左侧视频队列（不会删除原视频文件）。"
                    ) {
                        Toggle("", isOn: $removeAfterExport)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }
        }
    }

    // MARK: - 3. 排版字号设置

    private var typographySettingsCards: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForelSectionHeader(title: "元数据与时间戳字号（像素 px，留空为自动适配）")

            ForelGroupCard {
                VStack(spacing: 0) {
                    fontSettingRow("视频文件名", text: $settings.fileNameFontSizeText, def: Int(AppSettings.defaultFileNameFontSize))
                    ForelCardDivider()
                    fontSettingRow("视频总时长", text: $settings.durationFontSizeText, def: Int(AppSettings.defaultDurationFontSize))
                    ForelCardDivider()
                    fontSettingRow("分辨率尺寸", text: $settings.resolutionFontSizeText, def: Int(AppSettings.defaultResolutionFontSize))
                    ForelCardDivider()
                    fontSettingRow("文件大小", text: $settings.fileSizeFontSizeText, def: Int(AppSettings.defaultFileSizeFontSize))
                    ForelCardDivider()
                    fontSettingRow("码率 / 编码信息", text: $settings.bitrateFontSizeText, def: Int(AppSettings.defaultBitrateFontSize))
                    ForelCardDivider()
                    fontSettingRow("单帧右下角时间戳", text: $settings.timestampFontSizeText, def: Int(AppSettings.defaultTimestampFontSize))
                }
            }
        }
    }

    // MARK: - 4. 关于页

    private var aboutSettingsCards: some View {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        return VStack(alignment: .leading, spacing: 8) {
            ForelSectionHeader(title: "应用信息")

            ForelGroupCard {
                VStack(spacing: 0) {
                    ForelSettingRow(
                        title: "Video ThumbGrid Maker",
                        subtitle: "简体中文定制版 · 支持递归子文件夹拖拽、原生框选与同目录网格导出"
                    ) {
                        Text("v\(ver)")
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }

                    ForelCardDivider()

                    ForelSettingRow(
                        title: "GitHub 仓库",
                        subtitle: "harion2yyy/Video ThumbGrid Maker"
                    ) {
                        Button("打开主页") {
                            if let url = URL(string: "https://github.com/harion2yyy/Video ThumbGrid Maker") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(ForelCapsuleButtonStyle())
                    }
                }
            }
        }
    }

    private func fontSettingRow(_ title: String, text: Binding<String>, def: Int) -> some View {
        ForelSettingRow(title: title, subtitle: "默认参考值：\(def) px") {
            HStack(spacing: 6) {
                ForelRoundedTextField(placeholder: "\(def)", text: text, width: 72)
                Text("px")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func chooseCustomDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            customOutputPath = url.path
        }
    }

    private func openCustomDirectory() {
        let targetPath = customOutputPath.isEmpty
            ? (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? "")
            : customOutputPath
        guard !targetPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: targetPath, isDirectory: true))
    }
}
