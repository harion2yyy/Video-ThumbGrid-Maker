import AppKit
import SwiftUI

// MARK: - Forel-CN / macOS System Settings 原生设计系统组件库

/// 窗口级配置：还原干净原生 Unified 工具栏与侧边栏材质基础
@MainActor
struct WindowTranslucencyConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowHookView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? WindowHookView)?.configureWindow()
    }

    private final class WindowHookView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureWindow()
            DispatchQueue.main.async { [weak self] in
                self?.configureWindow()
            }
        }

        func configureWindow() {
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .windowBackgroundColor
            window.titlebarAppearsTransparent = false
            window.titleVisibility = .visible
            if #available(macOS 11.0, *) {
                window.toolbarStyle = .unified
            }
        }
    }
}

/// 原生侧边栏毛玻璃背景（仅用于左侧栏，提供温润克制的原生磨砂透光）
@MainActor
struct DesktopVibrancyBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Forel-CN 右侧画布底色（浅色模式为清爽浅灰 #F3F4F6，深色模式自动切换为原生深灰）
struct ForelCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Color(nsColor: colorScheme == .dark ? .windowBackgroundColor : NSColor(calibratedWhite: 0.955, alpha: 1.0))
    }
}

/// Forel-CN 纯净分组卡片（纯白底 + 12pt 连续圆角 + 1px 极细浅灰描边，零脏阴影）
struct ForelGroupCard<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    var padding: CGFloat = 0
    @ViewBuilder let content: Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                shape.fill(
                    colorScheme == .dark
                        ? Color.white.opacity(0.06)
                        : Color.white
                )
            )
            .overlay(
                shape.strokeBorder(
                    Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08),
                    lineWidth: 1
                )
            )
    }
}

/// Forel-CN 卡片内标准极细分割线
struct ForelCardDivider: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.07))
            .frame(height: 1)
    }
}

/// Forel-CN 分组小标题（如“外观”、“通用”、“基本信息”）
struct ForelSectionHeader: View {
    let title: String
    var trailing: AnyView? = nil

    var body: some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if let trailing {
                trailing
            }
        }
        .padding(.horizontal, 4)
    }
}

/// Forel-CN 标准设置行：左侧标题 + 可选灰色说明文字，右侧控件
struct ForelSettingRow<Accessory: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

/// Forel-CN 蓝白胶囊分段选择器（完全复刻图 2 “当前文件夹 / 子文件夹”、“满足以下任一条件”）
struct ForelSegmentedPicker<T: Hashable>: View {
    @Environment(\.colorScheme) private var colorScheme
    let options: [(label: String, value: T)]
    @Binding var selection: T
    var fullWidth: Bool = true

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, item in
                let active = (selection == item.value)
                Text(item.label)
                    .font(.system(size: 12, weight: active ? .semibold : .medium))
                    .foregroundStyle(active ? Color.white : Color.primary.opacity(0.85))
                    .frame(maxWidth: fullWidth ? .infinity : nil)
                    .padding(.horizontal, fullWidth ? 8 : 16)
                    .padding(.vertical, 6)
                    .background(
                        Capsule()
                            .fill(active ? Color.accentColor : Color.clear)
                    )
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.snappy(duration: 0.18)) {
                            selection = item.value
                        }
                    }
                    .accessibilityAddTraits(active ? [.isButton, .isSelected] : [.isButton])
            }
        }
        .padding(2)
        .background(
            Capsule()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color(nsColor: NSColor(calibratedWhite: 0.96, alpha: 1.0)))
        )
        .overlay(
            Capsule()
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }
}

/// Forel-CN 纯净胶囊按钮（普通态：纯白胶囊+细灰边；主操作态：实心系统蓝胶囊）
struct ForelCapsuleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    var prominent: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: prominent ? .semibold : .medium))
            .foregroundStyle(prominent ? Color.white : Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(
                        prominent
                            ? Color.accentColor.opacity(configuration.isPressed ? 0.85 : 1.0)
                            : (colorScheme == .dark
                                ? Color.white.opacity(configuration.isPressed ? 0.16 : 0.10)
                                : Color.white.opacity(configuration.isPressed ? 0.80 : 1.0))
                    )
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        prominent ? Color.clear : Color.primary.opacity(0.13),
                        lineWidth: 1
                    )
            )
            .opacity(isEnabled ? 1.0 : 0.45)
    }
}

/// Forel-CN 圆形微操作按钮（如图 2 右侧的 `+`、`-` 小圆钮）
struct ForelCircleIconButton: View {
    @Environment(\.colorScheme) private var colorScheme
    let systemName: String
    var tint: Color = .primary
    var disabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : tint)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color.white)
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

/// Forel-CN 干净圆角输入框（纯白内底 + 8pt 圆角 + 1px 细灰边，复刻图 2 输入框）
struct ForelRoundedTextField: View {
    @Environment(\.colorScheme) private var colorScheme
    let placeholder: String
    @Binding var text: String
    var width: CGFloat? = 76
    var alignment: TextAlignment = .center

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .multilineTextAlignment(alignment)
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .frame(width: width)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color(nsColor: NSColor(calibratedWhite: 0.985, alpha: 1.0)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.13), lineWidth: 1)
            )
    }
}

/// Forel-CN 侧边栏彩色圆角方形图标徽章（复刻图 1 左侧彩色小方块图标）
struct ForelSidebarIconBadge: View {
    let systemName: String
    let color: Color
    var isSelected: Bool = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isSelected ? Color.white.opacity(0.24) : color)
                .frame(width: 24, height: 24)
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white)
        }
    }
}

// 兼容旧修饰符调用的轻量桥接
extension View {
    func modernGlassButton(prominent: Bool = false, isDisabled: Bool = false) -> some View {
        self.buttonStyle(ForelCapsuleButtonStyle(prominent: prominent))
    }
}
