import AppKit
import AVFoundation
import SwiftUI

private struct SendableImageBox: @unchecked Sendable {
    let image: NSImage?
}

@MainActor
final class VideoCoverThumbnailStore: ObservableObject {
    private var cache: [URL: NSImage] = [:]
    private var loadingURLs: Set<URL> = []

    func thumbnail(for url: URL) -> NSImage? {
        cache[url]
    }

    func prepareIfNeeded(for item: VideoItem) {
        let url = item.url
        guard cache[url] == nil, !loadingURLs.contains(url) else { return }
        loadingURLs.insert(url)

        Task {
            if item.resolution == .zero || item.duration == 0 || item.bitrateBitsPerSecond == 0 {
                if let metadata = try? await VideoProcessingService.loadRenderMetadata(for: url) {
                    if item.duration == 0 { item.duration = metadata.duration }
                    if item.resolution == .zero { item.resolution = metadata.resolution }
                    if item.bitrateBitsPerSecond == 0 { item.bitrateBitsPerSecond = metadata.bitrateBitsPerSecond }
                    if item.videoCodec.isEmpty { item.videoCodec = metadata.videoCodec }
                    if item.audioCodecs.isEmpty { item.audioCodecs = metadata.audioCodecs }
                    item.objectWillChange.send()
                }
            }

            let duration = item.duration
            let box = await Task.detached(priority: .utility) { () -> SendableImageBox in
                let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 180, height: 120)
                generator.requestedTimeToleranceBefore = .positiveInfinity
                generator.requestedTimeToleranceAfter = .positiveInfinity
                let targetSec = duration > 2 ? min(5.0, duration * 0.1) : 0.5
                let targetTime = CMTime(seconds: targetSec, preferredTimescale: 600)

                if let cgImg = (try? generator.copyCGImage(at: targetTime, actualTime: nil)) ??
                    (try? generator.copyCGImage(at: .zero, actualTime: nil)) {
                    let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                    return SendableImageBox(image: nsImg)
                }

                #if arch(arm64)
                let archName = "arm64"
                #else
                let archName = "x86_64"
                #endif
                if let ffmpegURL = Bundle.main.resourceURL?
                    .appendingPathComponent("Tools", isDirectory: true)
                    .appendingPathComponent(archName, isDirectory: true)
                    .appendingPathComponent("ffmpeg"),
                   FileManager.default.isExecutableFile(atPath: ffmpegURL.path) {
                    let proc = Process()
                    proc.executableURL = ffmpegURL
                    let seekStr = duration > 2 ? String(format: "%.1f", min(5.0, duration * 0.1)) : "0.5"
                    proc.arguments = [
                        "-hide_banner", "-loglevel", "error",
                        "-ss", seekStr, "-i", url.path,
                        "-frames:v", "1", "-vf", "scale=220:-1",
                        "-f", "image2pipe", "-vcodec", "png", "-"
                    ]
                    let outPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = Pipe()
                    if (try? proc.run()) != nil {
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        proc.waitUntilExit()
                        if !data.isEmpty, let img = NSImage(data: data) {
                            return SendableImageBox(image: img)
                        }
                    }
                }

                return SendableImageBox(image: nil)
            }.value

            if let image = box.image {
                self.cache[url] = image
                self.objectWillChange.send()
            }
            self.loadingURLs.remove(url)
        }
    }
}

// MARK: - Native AppKit TableView with Marquee Drag Selection, Multi-Select, Cmd+A & Arrow Keys

@MainActor
private final class MarqueeSelectableTableView: NSTableView {
    var onDeleteShortcut: (() -> Void)?
    var onDropFileURLs: (([URL]) -> Void)?
    var onRevealInFinderMenu: (() -> Void)?
    var onRevealExportedMenu: (() -> Void)?
    var hasExportedInSelection: (() -> Bool)?

    private var marqueeAnchorPoint: NSPoint?
    private var marqueeBaseSelection = IndexSet()
    private var marqueeOverlayView: NSView?
    private var didDragMarquee = false

    override var acceptsFirstResponder: Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }
        onDropFileURLs?(urls)
        return true
    }

    override func keyDown(with event: NSEvent) {
        // Delete (51) or Forward Delete (117)
        if event.keyCode == 51 || event.keyCode == 117 {
            if !selectedRowIndexes.isEmpty {
                onDeleteShortcut?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        guard numberOfRows > 0 else { return }
        selectRowIndexes(IndexSet(integersIn: 0..<numberOfRows), byExtendingSelection: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        if clickedRow >= 0 && !selectedRowIndexes.contains(clickedRow) {
            selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        guard !selectedRowIndexes.isEmpty else { return nil }

        let menu = NSMenu()
        let revealItem = NSMenuItem(
            title: "在 Finder 中显示原视频",
            action: #selector(handleRevealSource),
            keyEquivalent: ""
        )
        revealItem.target = self
        menu.addItem(revealItem)

        if hasExportedInSelection?() == true {
            let revealOut = NSMenuItem(
                title: "在 Finder 中显示导出的缩略图",
                action: #selector(handleRevealExported),
                keyEquivalent: ""
            )
            revealOut.target = self
            menu.addItem(revealOut)
        }

        menu.addItem(.separator())

        let removeTitle = selectedRowIndexes.count > 1
            ? "从列表中移除选中的 \(selectedRowIndexes.count) 项"
            : "从列表中移除"
        let removeItem = NSMenuItem(
            title: removeTitle,
            action: #selector(handleRemoveSelected),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)

        return menu
    }

    @objc private func handleRevealSource() {
        onRevealInFinderMenu?()
    }

    @objc private func handleRevealExported() {
        onRevealExportedMenu?()
    }

    @objc private func handleRemoveSelected() {
        onDeleteShortcut?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let startPoint = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isCommand = flags.contains(.command)
        let isShift = flags.contains(.shift)
        let hitRow = row(at: startPoint)

        // Shift click uses native contiguous range selection immediately
        if isShift && hitRow >= 0 {
            super.mouseDown(with: event)
            return
        }

        marqueeAnchorPoint = startPoint
        didDragMarquee = false
        marqueeBaseSelection = isCommand ? selectedRowIndexes : IndexSet()

        // Single click initial feedback before potential drag
        if hitRow >= 0 {
            if isCommand {
                var toggled = selectedRowIndexes
                if toggled.contains(hitRow) {
                    toggled.remove(hitRow)
                } else {
                    toggled.insert(hitRow)
                }
                selectRowIndexes(toggled, byExtendingSelection: false)
            } else if !selectedRowIndexes.contains(hitRow) || selectedRowIndexes.count > 1 {
                selectRowIndexes(IndexSet(integer: hitRow), byExtendingSelection: false)
            }
        } else if !isCommand {
            deselectAll(nil)
        }

        // Track mouse drag for rubber-band marquee selection
        guard let win = window else { return }
        var keepTracking = true
        while keepTracking {
            guard let nextEvent = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            switch nextEvent.type {
            case .leftMouseDragged:
                autoscroll(with: nextEvent)
                let currentPoint = convert(nextEvent.locationInWindow, from: nil)
                let dx = abs(currentPoint.x - startPoint.x)
                let dy = abs(currentPoint.y - startPoint.y)

                if !didDragMarquee && (dx > 4 || dy > 4) {
                    didDragMarquee = true
                    let box = NSView(frame: .zero)
                    box.wantsLayer = true
                    box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                    box.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
                    box.layer?.borderWidth = 1.0
                    addSubview(box)
                    marqueeOverlayView = box
                }

                if didDragMarquee {
                    let selectionRect = NSRect(
                        x: min(startPoint.x, currentPoint.x),
                        y: min(startPoint.y, currentPoint.y),
                        width: max(1, abs(currentPoint.x - startPoint.x)),
                        height: max(1, abs(currentPoint.y - startPoint.y))
                    )
                    marqueeOverlayView?.frame = selectionRect

                    let coveredRows = rows(in: selectionRect)
                    var hitSet = IndexSet()
                    if coveredRows.length > 0 {
                        let lower = max(0, coveredRows.location)
                        let upper = min(numberOfRows, coveredRows.location + coveredRows.length)
                        for idx in lower..<upper {
                            if rect(ofRow: idx).intersects(selectionRect) {
                                hitSet.insert(idx)
                            }
                        }
                    }

                    let combined: IndexSet
                    if isCommand {
                        combined = marqueeBaseSelection.symmetricDifference(hitSet)
                    } else {
                        combined = hitSet
                    }
                    if selectedRowIndexes != combined {
                        selectRowIndexes(combined, byExtendingSelection: false)
                    }
                }

            case .leftMouseUp:
                keepTracking = false
            default:
                break
            }
        }

        marqueeOverlayView?.removeFromSuperview()
        marqueeOverlayView = nil
        marqueeAnchorPoint = nil
    }
}

@MainActor
private struct NativeVideoLibraryTable: NSViewRepresentable {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    @Binding var selectedIDs: Set<UUID>
    let onDeleteSelected: () -> Void
    let onRevealSource: () -> Void
    let onRevealExported: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear

        let tableView = MarqueeSelectableTableView()
        tableView.headerView = nil
        tableView.style = .inset
        tableView.intercellSpacing = .zero
        tableView.rowHeight = 58
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .clear
        tableView.gridStyleMask = []
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("VideoRowColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let coordinator = context.coordinator
        tableView.onDeleteShortcut = { [weak coordinator] in
            coordinator?.parent.onDeleteSelected()
        }
        tableView.onDropFileURLs = { [weak coordinator] urls in
            guard let vm = coordinator?.parent.viewModel else { return }
            Task {
                await vm.addVideos(from: urls)
            }
        }
        tableView.onRevealInFinderMenu = { [weak coordinator] in
            coordinator?.parent.onRevealSource()
        }
        tableView.onRevealExportedMenu = { [weak coordinator] in
            coordinator?.parent.onRevealExported()
        }
        tableView.hasExportedInSelection = { [weak coordinator] in
            guard let coordinator else { return false }
            let ids = coordinator.parent.selectedIDs
            return coordinator.parent.viewModel.videos.contains { item in
                guard ids.contains(item.id) else { return false }
                if case .exported = item.status { return true }
                return false
            }
        }

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tableView = context.coordinator.tableView else { return }

        let currentIDs = viewModel.videos.map(\.id)
        let structureChanged = (currentIDs != context.coordinator.cachedVideoIDs)
        let gridKey = "\(settings.rows)x\(settings.columns)"
        let gridChanged = (gridKey != context.coordinator.cachedGridKey)

        if structureChanged || gridChanged {
            context.coordinator.cachedVideoIDs = currentIDs
            context.coordinator.cachedGridKey = gridKey
            context.coordinator.isProgrammaticSync = true
            tableView.reloadData()
            context.coordinator.isProgrammaticSync = false
        }

        // Sync SwiftUI selection -> NSTableView selection
        var targetIndexes = IndexSet()
        for (idx, item) in viewModel.videos.enumerated() where selectedIDs.contains(item.id) {
            targetIndexes.insert(idx)
        }
        if targetIndexes.isEmpty, let primaryID = viewModel.selectedVideoID,
           let idx = viewModel.videos.firstIndex(where: { $0.id == primaryID }) {
            targetIndexes.insert(idx)
        }

        if tableView.selectedRowIndexes != targetIndexes {
            context.coordinator.isProgrammaticSync = true
            tableView.selectRowIndexes(targetIndexes, byExtendingSelection: false)
            context.coordinator.isProgrammaticSync = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: NativeVideoLibraryTable
        weak var tableView: MarqueeSelectableTableView?
        var cachedVideoIDs: [UUID] = []
        var cachedGridKey: String = ""
        var isProgrammaticSync = false

        init(parent: NativeVideoLibraryTable) {
            self.parent = parent
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.viewModel.videos.count
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            let pb = info.draggingPasteboard
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
            if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String], !paths.isEmpty {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
            return []
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            let pb = info.draggingPasteboard
            var urls: [URL] = []
            if let readURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !readURLs.isEmpty {
                urls = readURLs
            } else if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
                urls = paths.map { URL(fileURLWithPath: $0) }
            }
            guard !urls.isEmpty else { return false }
            let vm = parent.viewModel
            Task {
                await vm.addVideos(from: urls)
            }
            return true
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            58
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard parent.viewModel.videos.indices.contains(row) else { return nil }
            let item = parent.viewModel.videos[row]
            let cellID = NSUserInterfaceItemIdentifier("VideoHostingCell")

            let formattedDur = parent.viewModel.formattedDuration(for: item)
            let rootView = VideoTableRowContent(
                item: item,
                settings: parent.settings,
                thumbStore: parent.thumbStore,
                formattedDuration: formattedDur
            )

            if let existing = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSHostingView<VideoTableRowContent> {
                existing.rootView = rootView
                return existing
            } else {
                let hosting = NSHostingView(rootView: rootView)
                hosting.identifier = cellID
                return hosting
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSync, let tableView else { return }
            let indexes = tableView.selectedRowIndexes
            let videos = parent.viewModel.videos

            var newIDs = Set<UUID>()
            var orderedSelected: [UUID] = []
            for idx in indexes where videos.indices.contains(idx) {
                let id = videos[idx].id
                newIDs.insert(id)
                orderedSelected.append(id)
            }

            if parent.selectedIDs != newIDs {
                parent.selectedIDs = newIDs
            }

            if let currentPrimary = parent.viewModel.selectedVideoID, newIDs.contains(currentPrimary) && newIDs.count > 1 {
                // Keep current preview stable when extending multi-selection
            } else {
                parent.viewModel.selectedVideoID = orderedSelected.last
            }
        }
    }
}


@MainActor
private final class WindowLevelDropOverlayNSView: NSView {
    var onTargetChanged: ((Bool) -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    private static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, Self.legacyFilenamesType])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, Self.legacyFilenamesType])
    }

    // 不拦截任何正常点击、框选、滚动，仅处理 Finder 拖入事件
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func extractURLs(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls
        }
        if let paths = pb.propertyList(forType: Self.legacyFilenamesType) as? [String], !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !extractURLs(from: sender).isEmpty
        onTargetChanged?(valid)
        return valid ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !extractURLs(from: sender).isEmpty
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargetChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetChanged?(false)
        let urls = extractURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }
}

@MainActor
private struct NativeWindowDropCatcher: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDropURLs: ([URL]) -> Void

    func makeNSView(context: Context) -> WindowLevelDropOverlayNSView {
        let view = WindowLevelDropOverlayNSView()
        view.onTargetChanged = { targeted in
            DispatchQueue.main.async {
                self.isTargeted = targeted
            }
        }
        view.onDropURLs = { urls in
            DispatchQueue.main.async {
                self.onDropURLs(urls)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowLevelDropOverlayNSView, context: Context) {
        nsView.onTargetChanged = { targeted in
            DispatchQueue.main.async {
                self.isTargeted = targeted
            }
        }
        nsView.onDropURLs = { urls in
            DispatchQueue.main.async {
                self.onDropURLs(urls)
            }
        }
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var settings: AppSettings
    @StateObject private var thumbStore: VideoCoverThumbnailStore

    @State private var selectedVideoIDs: Set<UUID> = []
    @State private var isDropTargeted = false
    @State private var showExportModal = false
    @State private var showVideoInfoPopover = false

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _settings = ObservedObject(wrappedValue: viewModel.settings)
        _thumbStore = StateObject(wrappedValue: VideoCoverThumbnailStore())
    }

    var body: some View {
        ZStack {
            WindowTranslucencyConfigurator()
                .frame(width: 0, height: 0)

            HSplitView {
                // 左侧：Forel-CN 同款原生磨砂侧边栏 + 底部无边框极简工具行
                ZStack {
                    DesktopVibrancyBackground(material: .sidebar, blendingMode: .behindWindow)
                        .ignoresSafeArea()

                    VStack(spacing: 0) {
                        leftLibraryPane
                        ForelCardDivider()
                        bottomStatusBar
                    }
                }
                .frame(minWidth: 460, idealWidth: 530, maxWidth: .infinity)

                // 右侧：Forel-CN 同款浅灰干净画布 + 纯白分组卡片区
                PreviewPane(viewModel: viewModel)
                    .frame(minWidth: 400, idealWidth: 460, maxWidth: 580)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(style: StrokeStyle(lineWidth: 3, dash: [10]))
                    .foregroundStyle(Color.accentColor)
                    .padding(18)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 34, weight: .semibold))
                            Text("松开鼠标导入视频")
                                .font(.title3)
                                .fontWeight(.semibold)
                        }
                        .padding(28)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .allowsHitTesting(false)
            }

            if showExportModal {
                Color.black.opacity(0.18)
                    .ignoresSafeArea()

                ExportBatchProgressModal(
                    viewModel: viewModel,
                    settings: settings,
                    thumbStore: thumbStore,
                    onClose: { showExportModal = false }
                )
            }
        }
        .frame(minWidth: 940, idealWidth: 1060, minHeight: 620, idealHeight: 700)
        .sheet(isPresented: $viewModel.isShowingSettings) {
            SettingsView(
                settings: settings,
                backgroundColor: viewModel.backgroundColorBinding(),
                metadataTextColor: viewModel.metadataTextColorBinding()
            )
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                TopToolbarIconLabelButton(
                    title: "导入",
                    systemImage: "plus",
                    isDisabled: viewModel.isRendering || viewModel.isExporting
                ) {
                    viewModel.chooseVideos()
                }

                

                TopToolbarIconLabelButton(
                    title: "首选项",
                    systemImage: "wrench.and.screwdriver",
                    isDisabled: false
                ) {
                    viewModel.isShowingSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)

                TopToolbarIconLabelButton(
                    title: "导出",
                    systemImage: "arrow.right.doc.on.clipboard",
                    isDisabled: viewModel.videos.isEmpty || viewModel.isRendering || viewModel.isExporting
                ) {
                    startBatchExport()
                }
            }
        }
        .alert(AppStrings.errorTitle, isPresented: Binding(
            get: { viewModel.lastError != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.lastError = nil
                }
            }
        )) {
            Button(AppStrings.ok, role: .cancel) {}
        } message: {
            Text(viewModel.lastError ?? "")
        }
        .onChange(of: settings.renderKey) { _ in
            viewModel.invalidatePreviews()
        }
        .onChange(of: viewModel.videos.map(\.id)) { currentIDs in
            let validSet = Set(currentIDs)
            selectedVideoIDs = selectedVideoIDs.intersection(validSet)
            if selectedVideoIDs.isEmpty, let primary = viewModel.selectedVideoID, validSet.contains(primary) {
                selectedVideoIDs = [primary]
            }
        }
        .onDeleteCommand {
            deleteCurrentSelection()
        }
        .background(
            NativeWindowDropCatcher(isTargeted: $isDropTargeted) { urls in
                Task {
                    await viewModel.addVideos(from: urls)
                }
            }
        )
    }

    // MARK: - Left Multi-Column Table Pane

    private var leftLibraryPane: some View {
        VStack(spacing: 0) {
            // 侧边栏顶部应用信息卡（复刻图 2 左上角绿色图标 + 标题 + 绿底“就绪/运行中”徽章）
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.green.opacity(0.85), Color.teal],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 32, height: 32)
                    Image(systemName: "film.stack.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Video ThumbGrid Maker")
                        .font(.system(size: 13, weight: .bold))
                    Text("视频网格缩略图自动化")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                let active = viewModel.isRendering || viewModel.isExporting || viewModel.isImporting
                Text(active ? "处理中" : (viewModel.videos.isEmpty ? "待导入" : "已就绪"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(active ? Color.orange : Color.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule()
                            .fill((active ? Color.orange : Color.green).opacity(0.14))
                    )
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // 区块小标题 + 右侧圆形 `+` 添加按钮（1:1 复刻图 2 “监控文件夹  (+)”）
            HStack {
                Text("视频队列 (\(viewModel.videos.count))")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 6)

            // 细列头
            HStack(spacing: 0) {
                headerCell("缩略图", width: 82)
                headerCell("标题", width: nil)
                headerCell("网格", width: 54)
                headerCell("预览", width: 76)
                headerCell("媒体信息", width: 148)
            }
            .frame(height: 24)
            .padding(.horizontal, 6)

            ForelCardDivider()

            if viewModel.isImporting {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("正在扫描并导入子目录视频...")
                            .font(.caption)
                            .fontWeight(.medium)
                        Spacer()
                        Text("\(viewModel.importCompletedCount) / \(viewModel.importTotalCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: viewModel.importProgress)
                        .progressViewStyle(.linear)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                ForelCardDivider()
            }

            if viewModel.videos.isEmpty {
                emptyDropPlaceholder
            } else {
                NativeVideoLibraryTable(
                    viewModel: viewModel,
                    settings: settings,
                    thumbStore: thumbStore,
                    selectedIDs: $selectedVideoIDs,
                    onDeleteSelected: { deleteCurrentSelection() },
                    onRevealSource: { revealSelectedSourcesInFinder() },
                    onRevealExported: { revealSelectedExportsInFinder() }
                )
            }
        }
    }

    private var emptyDropPlaceholder: some View {
        VStack(spacing: 12) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
                    .foregroundStyle(Color.secondary.opacity(0.32))
                    .frame(width: 84, height: 84)
                Image(systemName: "arrow.down.doc")
                    .font(.system(size: 28, weight: .medium))
                    .foregroundStyle(Color.secondary.opacity(0.55))
            }
            VStack(spacing: 4) {
                Text("将视频或文件夹拖入此处")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("支持递归扫描子目录，或点击右上角「导入」")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var hasAnySelection: Bool {
        !effectiveSelectedIDs.isEmpty
    }

    private var effectiveSelectedIDs: Set<UUID> {
        if !selectedVideoIDs.isEmpty { return selectedVideoIDs }
        if let single = viewModel.selectedVideoID { return [single] }
        return []
    }

    // 侧边栏底部极简栏（复刻图 2 左下角 “⚙️ 设置” + 工具项 + 总时长信息）
    private var bottomStatusBar: some View {
        HStack(spacing: 10) {

            footerActionButton("minus.circle", help: "移除选中项 (Delete)", disabled: !hasAnySelection) {
                deleteCurrentSelection()
            }
            footerActionButton("trash", help: "清空全部队列", disabled: viewModel.videos.isEmpty) {
                selectedVideoIDs.removeAll()
                viewModel.clearAll()
            }
            footerActionButton("folder", help: "在 Finder 中定位", disabled: !hasAnySelection) {
                revealSelectedInFinder()
            }
            footerActionButton("info.circle", help: "查看视频详情", disabled: viewModel.selectedVideo == nil) {
                showVideoInfoPopover.toggle()
            }
            .popover(isPresented: $showVideoInfoPopover) {
                if let item = viewModel.selectedVideo {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(item.fileName).font(.headline)
                        Text("路径：\(item.url.path)").font(.caption).foregroundStyle(.secondary)
                        Text("大小：\(viewModel.formattedSize(for: item))").font(.caption)
                        if !item.videoCodec.isEmpty {
                            Text("编码：\(item.videoCodec)").font(.caption)
                        }
                        Text("状态：\(item.status.label)").font(.caption)
                    }
                    .padding(14)
                    .frame(maxWidth: 420)
                }
            }

            Spacer()

            Text(statusSummaryText)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .frame(height: 36)
    }

    private var statusSummaryText: String {
        if selectedVideoIDs.count > 1 {
            return "已选 \(selectedVideoIDs.count) / \(viewModel.videos.count) 项 · \(totalDurationFormatted)"
        }
        return "共 \(viewModel.videos.count) 项 · \(totalDurationFormatted)"
    }

    // MARK: - Selection & Export Actions

    private func deleteCurrentSelection() {
        let ids = effectiveSelectedIDs
        guard !ids.isEmpty else { return }
        viewModel.removeVideos(withIDs: ids)
        if let nextID = viewModel.selectedVideoID {
            selectedVideoIDs = [nextID]
        } else {
            selectedVideoIDs.removeAll()
        }
    }

    private func revealSelectedSourcesInFinder() {
        let ids = effectiveSelectedIDs
        let urls = viewModel.videos.filter { ids.contains($0.id) }.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func revealSelectedExportsInFinder() {
        let ids = effectiveSelectedIDs
        let urls: [URL] = viewModel.videos.compactMap { item in
            guard ids.contains(item.id) else { return nil }
            if case .exported(let url) = item.status, FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            return nil
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func revealSelectedInFinder() {
        let ids = effectiveSelectedIDs
        let urls: [URL] = viewModel.videos.compactMap { item in
            guard ids.contains(item.id) else { return nil }
            if case .exported(let outURL) = item.status, FileManager.default.fileExists(atPath: outURL.path) {
                return outURL
            }
            return item.url
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func startBatchExport() {
        guard !viewModel.videos.isEmpty, !viewModel.isRendering, !viewModel.isExporting else { return }
        showExportModal = true

        Task {
            await viewModel.startRendering()

            let exportedURLs: [URL] = viewModel.videos.compactMap { item in
                if case .exported(let url) = item.status { return url }
                return nil
            }

            let hasFailures = viewModel.videos.contains { item in
                if case .failed = item.status { return true }
                return false
            }

            if !exportedURLs.isEmpty {
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.openInPreviewKey) {
                    for url in exportedURLs {
                        NSWorkspace.shared.open(url)
                    }
                }
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.revealInFinderKey) {
                    NSWorkspace.shared.activateFileViewerSelecting(exportedURLs)
                }
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.removeAfterExportKey) {
                    selectedVideoIDs.removeAll()
                    viewModel.clearAll()
                }
            }

            if !hasFailures {
                try? await Task.sleep(nanoseconds: 650_000_000)
                showExportModal = false
            }
        }
    }

    private var totalDurationFormatted: String {
        guard !viewModel.videos.isEmpty else { return "00:00" }
        let total = Int(viewModel.videos.reduce(0.0) { $0 + max(0, $1.duration) }.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func headerCell(_ title: String, width: CGFloat?) -> some View {
        Group {
            if let width {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(width: width, alignment: .leading)
            } else {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var headerDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.22))
            .frame(width: 1, height: 16)
    }

    private func footerActionButton(_ icon: String, help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 34, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Color.primary.opacity(0.8))
        .disabled(disabled)
        .help(help)
    }

    private var footerDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.22))
            .frame(width: 1, height: 14)
    }
}

@MainActor
private struct TopToolbarIconLabelButton: View {
    let title: String
    let systemImage: String
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
        }
        .disabled(isDisabled)
        .help(title)
    }
}

@MainActor
private struct VideoTableRowContent: View {
    @ObservedObject var item: VideoItem
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    @ObservedObject private var livePreviewStore = LiveGridPreviewStore.shared
    let formattedDuration: String

    var body: some View {
        HStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                if let img = thumbStore.thumbnail(for: item.url) ?? item.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: 68, height: 42)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(.horizontal, 7)
            .frame(width: 82)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if case .exported = item.status {
                    Text("已导出")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.green)
                } else if case .failed(let message) = item.status {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text("\(settings.rows) × \(settings.columns)")
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .monospacedDigit()
                .frame(width: 54, alignment: .center)

            Group {
                if let gridImg = livePreviewStore.previewImages[item.id] ?? item.previewImage {
                    Image(nsImage: gridImg)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 62, height: 38)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.6)
                        )
                } else {
                    MiniRowGridIcon(rows: settings.rows, columns: settings.columns)
                        .frame(width: 58, height: 36)
                }
            }
            .frame(width: 76, alignment: .center)

            VStack(alignment: .leading, spacing: 2) {
                Text(resolutionLine)
                Text(bitrateLine)
                Text("时长: \(formattedDuration)")
            }
            .font(.system(size: 10.5))
            .opacity(0.82)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(width: 150, alignment: .leading)
        }
        .frame(height: 56)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.03))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
        )
        .onAppear {
            thumbStore.prepareIfNeeded(for: item)
        }
    }

    private var resolutionLine: String {
        let w = Int(item.resolution.width.rounded())
        let h = Int(item.resolution.height.rounded())
        guard w > 0, h > 0 else { return "分辨率: 读取中..." }
        return "分辨率: \(w)×\(h)"
    }

    private var bitrateLine: String {
        let bps: Double
        if item.bitrateBitsPerSecond > 0 {
            bps = Double(item.bitrateBitsPerSecond)
        } else if item.duration > 0 && item.fileSize > 0 {
            bps = (Double(item.fileSize) * 8.0) / item.duration
        } else {
            return "码率: --"
        }
        return String(format: "码率: %.1f Kbps", bps / 1000.0)
    }
}

@MainActor
private struct MiniRowGridIcon: View {
    let rows: Int
    let columns: Int

    var body: some View {
        let displayRows = min(max(1, rows), 5)
        let displayCols = min(max(1, columns), 6)

        VStack(spacing: 1.2) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.secondary.opacity(0.45))
                .frame(height: 5)

            VStack(spacing: 1.2) {
                ForEach(0..<displayRows, id: \.self) { _ in
                    HStack(spacing: 1.2) {
                        ForEach(0..<displayCols, id: \.self) { _ in
                            RoundedRectangle(cornerRadius: 1)
                                .fill(Color.secondary.opacity(0.65))
                        }
                    }
                }
            }
        }
        .padding(2.5)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }
}

// 3. 精修导出进度悬浮窗：四周留白呼吸感、严格连续大圆角包裹、隐藏突兀滚动条边并配折射高光框
@MainActor
private struct ExportBatchProgressModal: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    let onClose: () -> Void

    var body: some View {
        let framesPerVideo = max(1, settings.rows * settings.columns)
        let totalFrames = max(1, viewModel.videos.count * framesPerVideo)
        let completedFrames = computedCompletedFrames(framesPerVideo: framesPerVideo)
        let isRunning = viewModel.isRendering || viewModel.isExporting
        let outerShape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        VStack(spacing: 0) {
            HStack {
                HStack(spacing: 8) {
                    Image(systemName: isRunning ? "bolt.horizontal.circle.fill" : "checkmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(isRunning ? Color.accentColor : Color.green)
                    Text(isRunning ? "正在批量导出缩略图" : "导出任务已完成")
                        .font(.system(size: 13.5, weight: .bold))
                }
                Spacer()
                Text("\(completedFrames) / \(totalFrames) 帧")
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            ForelCardDivider()

            ScrollView {
                ForelGroupCard {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(viewModel.videos.enumerated()), id: \.element.id) { index, item in
                            ExportModalRow(
                                item: item,
                                thumb: thumbStore.thumbnail(for: item.url) ?? item.previewImage,
                                framesPerVideo: framesPerVideo
                            )
                            if index < viewModel.videos.count - 1 {
                                ForelCardDivider()
                            }
                        }
                    }
                }
                .padding(16)
            }
            .frame(height: 280)

            ForelCardDivider()

            HStack(spacing: 14) {
                ProgressView(value: Double(min(completedFrames, totalFrames)), total: Double(totalFrames))
                    .progressViewStyle(.linear)
                    .tint(.accentColor)

                Button(isRunning ? "后台运行" : "完成") {
                    onClose()
                }
                .buttonStyle(ForelCapsuleButtonStyle(prominent: !isRunning))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
        }
        .frame(width: 510)
        .background(ForelCanvasBackground())
        .clipShape(outerShape)
        .overlay(
            outerShape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 20, y: 8)
    }

    private func computedCompletedFrames(framesPerVideo: Int) -> Int {
        var sum = 0
        for item in viewModel.videos {
            switch item.status {
            case .exported, .failed:
                sum += framesPerVideo
            case .generating, .exporting:
                sum += max(1, framesPerVideo / 2)
            default:
                break
            }
        }
        return sum
    }
}

@MainActor
private struct ExportModalRow: View {
    @ObservedObject var item: VideoItem
    let thumb: NSImage?
    let framesPerVideo: Int

    var body: some View {
        let isActive: Bool = {
            if case .generating = item.status { return true }
            if case .exporting = item.status { return true }
            return false
        }()

        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 56, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(item.fileName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text(rowBadgeText)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(isActive ? Color.accentColor : rowSecondaryColor)
                }

                ProgressView(value: rowProgressValue, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(rowBarColor)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isActive ? Color.accentColor.opacity(0.06) : Color.clear)
    }

    private var rowBarColor: Color {
        switch item.status {
        case .exported: return .green
        case .failed: return .red
        default: return .accentColor
        }
    }

    private var rowProgressValue: Double {
        switch item.status {
        case .exported, .failed: return 1.0
        case .generating, .exporting: return 0.65
        default: return 0.04
        }
    }

    private var rowBadgeText: String {
        switch item.status {
        case .exported: return "已完成"
        case .generating, .exporting: return "生成中 (\(framesPerVideo) 帧)"
        case .failed(let msg): return "失败: \(msg)"
        default: return "等待中"
        }
    }

    private var rowSecondaryColor: Color {
        switch item.status {
        case .exported: return .green
        case .failed: return .red
        default: return .secondary
        }
    }
}
