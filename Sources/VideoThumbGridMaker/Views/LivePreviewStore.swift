import AppKit
import AVFoundation
import AVKit
import CoreText
import ImageIO
import SwiftUI

// MARK: - 1. 极速实时网格输出预览渲染引擎 (Swift 6 Strict Concurrency Compatible)

struct GridRenderSettingsSnapshot: Equatable, Sendable {
    let rows: Int
    let columns: Int
    let spacing: CGFloat
    let customTileWidth: CGFloat?
    let customTileHeight: CGFloat?
    let bgR: Double
    let bgG: Double
    let bgB: Double
    let textR: Double
    let textG: Double
    let textB: Double
    let showFileName: Bool
    let showFileSize: Bool
    let showResolution: Bool
    let showDuration: Bool
    let showVideoCodec: Bool
    let showAudioCodec: Bool
    let showBitrate: Bool
    let showTimestamp: Bool
    let fileNameFontSize: CGFloat
    let durationFontSize: CGFloat
    let timestampFontSize: CGFloat

    @MainActor
    static func from(_ s: AppSettings) -> GridRenderSettingsSnapshot {
        let sp = Double(s.thumbnailSpacingText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultThumbnailSpacing)
        let cw = Double(s.thumbnailWidthText.trimmingCharacters(in: .whitespaces))
        let ch = Double(s.thumbnailHeightText.trimmingCharacters(in: .whitespaces))
        let fnSize = Double(s.fileNameFontSizeText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultFileNameFontSize)
        let durSize = Double(s.durationFontSizeText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultDurationFontSize)
        let tsSize = Double(s.timestampFontSizeText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultTimestampFontSize)

        return GridRenderSettingsSnapshot(
            rows: max(1, s.rows),
            columns: max(1, s.columns),
            spacing: CGFloat(max(0, sp)),
            customTileWidth: (cw != nil && cw! > 16) ? CGFloat(cw!) : nil,
            customTileHeight: (ch != nil && ch! > 16) ? CGFloat(ch!) : nil,
            bgR: s.backgroundRed,
            bgG: s.backgroundGreen,
            bgB: s.backgroundBlue,
            textR: s.metadataTextRed,
            textG: s.metadataTextGreen,
            textB: s.metadataTextBlue,
            showFileName: s.showFileName,
            showFileSize: s.showFileSize,
            showResolution: s.showResolution,
            showDuration: s.showDuration,
            showVideoCodec: s.showVideoCodec,
            showAudioCodec: s.showAudioCodec,
            showBitrate: s.showBitrate,
            showTimestamp: s.showTimestamp,
            fileNameFontSize: CGFloat(max(10, fnSize)),
            durationFontSize: CGFloat(max(9, durSize)),
            timestampFontSize: CGFloat(max(8, tsSize))
        )
    }
}

struct VideoMetaSnapshot: Equatable, Sendable {
    let id: UUID
    let url: URL
    let fileName: String
    let duration: Double
    let width: Int
    let height: Int
    let fileSizeBytes: Int64
    let bitrateBps: Int64
    let videoCodec: String

    @MainActor
    static func from(_ item: VideoItem) -> VideoMetaSnapshot {
        VideoMetaSnapshot(
            id: item.id,
            url: item.url,
            fileName: item.fileName,
            duration: item.duration,
            width: Int(item.resolution.width.rounded()),
            height: Int(item.resolution.height.rounded()),
            fileSizeBytes: item.fileSize,
            bitrateBps: item.bitrateBitsPerSecond,
            videoCodec: item.videoCodec
        )
    }
}

struct DecodedFrameItem: @unchecked Sendable {
    let orderTime: Double
    let image: CGImage
    let timestamp: Double
}

struct DecodedVideoFramesCacheEntry: @unchecked Sendable {
    let frameCount: Int
    let frames: [DecodedFrameItem]
    let resolvedDuration: Double
    let naturalSize: CGSize
}

private struct RenderCacheKey: Equatable, Sendable {
    let spec: GridRenderSettingsSnapshot
    let meta: VideoMetaSnapshot
}

private struct SendableCGImageBox: @unchecked Sendable {
    let image: CGImage?
}

actor DecodeConcurrencyLimiter {
    private let limit: Int
    private var active: Int = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    func acquire() async {
        if active < limit {
            active += 1
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            active = max(0, active - 1)
        }
    }
}

@MainActor
final class LiveGridPreviewStore: ObservableObject {
    static let shared = LiveGridPreviewStore()
    private nonisolated static let decodeLimiter = DecodeConcurrencyLimiter(limit: 4)
    private nonisolated static let ffmpegFrameLimiter = DecodeConcurrencyLimiter(limit: 4)

    @Published private(set) var previewImages: [UUID: NSImage] = [:]
    @Published private(set) var loadingIDs: Set<UUID> = []

    private var frameCache: [UUID: DecodedVideoFramesCacheEntry] = [:]
    private var renderedKeys: [UUID: RenderCacheKey] = [:]
    private var inFlightTasks: [UUID: (frameCount: Int, task: Task<Void, Never>)] = [:]
    private var recomposeTasks: [UUID: Task<Void, Never>] = [:]
    private var latestSpec: GridRenderSettingsSnapshot?
    private var latestMetas: [UUID: VideoMetaSnapshot] = [:]

    private init() {}

    func refreshPreviews(
        videos: [VideoItem],
        prioritizedID: UUID?,
        settings: AppSettings,
        forceAll: Bool = false
    ) {
        let spec = GridRenderSettingsSnapshot.from(settings)
        latestSpec = spec
        let validIDs = Set(videos.map(\.id))

        for (id, entry) in inFlightTasks where !validIDs.contains(id) || forceAll {
            entry.task.cancel()
            inFlightTasks.removeValue(forKey: id)
        }
        for (id, task) in recomposeTasks where !validIDs.contains(id) || forceAll {
            task.cancel()
            recomposeTasks.removeValue(forKey: id)
        }

        if forceAll {
            frameCache.removeAll()
            renderedKeys.removeAll()
            loadingIDs.removeAll()
        } else {
            previewImages = previewImages.filter { validIDs.contains($0.key) }
            frameCache = frameCache.filter { validIDs.contains($0.key) }
            renderedKeys = renderedKeys.filter { validIDs.contains($0.key) }
            loadingIDs = loadingIDs.intersection(validIDs)
        }

        guard !videos.isEmpty else { return }

        var metas = videos.map { VideoMetaSnapshot.from($0) }
        if let pid = prioritizedID, let idx = metas.firstIndex(where: { $0.id == pid }), idx > 0 {
            let first = metas.remove(at: idx)
            metas.insert(first, at: 0)
        }
        latestMetas = Dictionary(uniqueKeysWithValues: metas.map { ($0.id, $0) })

        let targetFrameCount = spec.rows * spec.columns

        for meta in metas {
            let targetKey = RenderCacheKey(spec: spec, meta: meta)
            if !forceAll,
               renderedKeys[meta.id] == targetKey,
               previewImages[meta.id] != nil {
                continue
            }

            if !forceAll,
               let cached = frameCache[meta.id],
               cached.frameCount == targetFrameCount,
               !cached.frames.isEmpty {
                scheduleFastRecompose(meta: meta, cached: cached, spec: spec)
                continue
            }

            if let running = inFlightTasks[meta.id] {
                if running.frameCount == targetFrameCount && !forceAll {
                    continue
                } else {
                    running.task.cancel()
                    inFlightTasks.removeValue(forKey: meta.id)
                }
            }

            let isPrioritized = (meta.id == prioritizedID) || (prioritizedID == nil && meta.id == metas.first?.id)
            startDecodeAndComposeTask(
                meta: meta,
                targetFrameCount: targetFrameCount,
                initialSpec: spec,
                isPrioritized: isPrioritized
            )
        }
    }

    private func scheduleFastRecompose(
        meta: VideoMetaSnapshot,
        cached: DecodedVideoFramesCacheEntry,
        spec: GridRenderSettingsSnapshot
    ) {
        recomposeTasks[meta.id]?.cancel()
        let id = meta.id
        recomposeTasks[id] = Task { [weak self] in
            let box = await Self.runComposeOffMain(meta: meta, cache: cached, spec: spec)
            guard !Task.isCancelled, let self else { return }
            self.recomposeTasks.removeValue(forKey: id)
            if let cgImg = box.image {
                self.previewImages[id] = NSImage(
                    cgImage: cgImg,
                    size: NSSize(width: cgImg.width, height: cgImg.height)
                )
                self.renderedKeys[id] = RenderCacheKey(spec: spec, meta: meta)
            }
        }
    }

    private func startDecodeAndComposeTask(
        meta: VideoMetaSnapshot,
        targetFrameCount: Int,
        initialSpec: GridRenderSettingsSnapshot,
        isPrioritized: Bool
    ) {
        let id = meta.id
        loadingIDs.insert(id)

        let task = Task { [weak self] in
            let decoded = await Self.runDecodeOffMain(
                meta: meta,
                count: targetFrameCount,
                isPrioritized: isPrioritized
            )

            guard !Task.isCancelled, let self else { return }
            self.frameCache[id] = decoded

            let activeSpec = self.latestSpec ?? initialSpec
            let activeMeta = self.latestMetas[id] ?? meta
            let box = await Self.runComposeOffMain(
                meta: activeMeta,
                cache: decoded,
                spec: activeSpec
            )

            guard !Task.isCancelled else { return }
            self.inFlightTasks.removeValue(forKey: id)
            self.loadingIDs.remove(id)

            if let cgSheet = box.image {
                self.previewImages[id] = NSImage(
                    cgImage: cgSheet,
                    size: NSSize(width: cgSheet.width, height: cgSheet.height)
                )
                self.renderedKeys[id] = RenderCacheKey(spec: activeSpec, meta: activeMeta)
            }
        }

        inFlightTasks[id] = (targetFrameCount, task)
    }

    private nonisolated static func runDecodeOffMain(
        meta: VideoMetaSnapshot,
        count: Int,
        isPrioritized: Bool
    ) async -> DecodedVideoFramesCacheEntry {
        if !isPrioritized {
            await decodeLimiter.acquire()
        }
        let entry = await decodeFramesOffMain(
            url: meta.url,
            count: count,
            hintDuration: meta.duration,
            hintWidth: meta.width,
            hintHeight: meta.height
        )
        if !isPrioritized {
            await decodeLimiter.release()
        }
        return entry
    }

    private nonisolated static func runComposeOffMain(
        meta: VideoMetaSnapshot,
        cache: DecodedVideoFramesCacheEntry,
        spec: GridRenderSettingsSnapshot
    ) async -> SendableCGImageBox {
        SendableCGImageBox(image: composeContactSheetCG(meta: meta, cache: cache, spec: spec))
    }

    // MARK: - 单通道批量关键帧硬件抽帧

    private nonisolated static func decodeFramesOffMain(
        url: URL,
        count: Int,
        hintDuration: Double,
        hintWidth: Int,
        hintHeight: Int
    ) async -> DecodedVideoFramesCacheEntry {
        let safeCount = max(1, count)
        let asset = AVURLAsset(
            url: url,
            options: [AVURLAssetPreferPreciseDurationAndTimingKey: false]
        )

        var durationSec = hintDuration
        if durationSec <= 0,
           let cmDur = try? await asset.load(.duration),
           cmDur.seconds.isFinite, cmDur.seconds > 0 {
            durationSec = cmDur.seconds
        }

        var naturalSize = CGSize(
            width: hintWidth > 0 ? hintWidth : 1280,
            height: hintHeight > 0 ? hintHeight : 720
        )
        if hintWidth <= 0 || hintHeight <= 0,
           let tracks = try? await asset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let rawSize = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let tSize = rawSize.applying(transform)
            let w = abs(tSize.width)
            let h = abs(tSize.height)
            if w > 1 && h > 1 {
                naturalSize = CGSize(width: w, height: h)
            }
        }

        let effectiveDur = max(durationSec, 0.5)
        let interval = effectiveDur / Double(safeCount)
        let tolSeconds = max(2.2, interval * 0.52)
        let tol = CMTime(seconds: tolSeconds, preferredTimescale: 600)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 260, height: 260)
        generator.requestedTimeToleranceBefore = tol
        generator.requestedTimeToleranceAfter = tol

        var times: [CMTime] = []
        times.reserveCapacity(safeCount)
        for i in 0..<safeCount {
            let t = effectiveDur * (Double(i) + 0.5) / Double(safeCount)
            times.append(CMTime(seconds: t, preferredTimescale: 600))
        }

        var results: [DecodedFrameItem] = []
        results.reserveCapacity(safeCount)

        for await result in generator.images(for: times) {
            if Task.isCancelled {
                generator.cancelAllCGImageGeneration()
                break
            }
            switch result {
            case .success(let requestedTime, let cgImg, let actualTime):
                let reqSec = requestedTime.seconds
                let actSec = actualTime.seconds
                let ts = actSec.isFinite ? max(0, actSec) : reqSec
                results.append(DecodedFrameItem(orderTime: reqSec, image: cgImg, timestamp: ts))
            case .failure:
                continue
            }
        }

        results.sort { $0.orderTime < $1.orderTime }

        if results.isEmpty && !Task.isCancelled {
            generator.requestedTimeToleranceBefore = .positiveInfinity
            generator.requestedTimeToleranceAfter = .positiveInfinity
            if let first = try? await generator.image(at: .zero) {
                for i in 0..<safeCount {
                    let t = effectiveDur * (Double(i) + 0.5) / Double(safeCount)
                    results.append(DecodedFrameItem(orderTime: t, image: first.image, timestamp: t))
                }
            }
        }

        if results.isEmpty && !Task.isCancelled, let ffmpeg = findFFmpegURL() {
            let ffFrames = await extractWithFFmpegParallel(
                ffmpegURL: ffmpeg,
                videoURL: url,
                count: safeCount,
                duration: effectiveDur
            )
            results = ffFrames
            if let firstImg = results.first?.image {
                naturalSize = CGSize(width: firstImg.width, height: firstImg.height)
            }
        }

        return DecodedVideoFramesCacheEntry(
            frameCount: safeCount,
            frames: results,
            resolvedDuration: durationSec > 0 ? durationSec : effectiveDur,
            naturalSize: naturalSize
        )
    }

    private nonisolated static func findFFmpegURL() -> URL? {
        var candidates: [URL] = []
        if let res = Bundle.main.resourceURL {
            candidates.append(res.appendingPathComponent("Tools/arm64/ffmpeg"))
            candidates.append(res.appendingPathComponent("Tools/x86_64/ffmpeg"))
            candidates.append(res.appendingPathComponent("Tools/ffmpeg"))
            candidates.append(res.appendingPathComponent("ffmpeg"))
        }
        candidates.append(URL(fileURLWithPath: "Resources/Tools/ffmpeg"))
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/ffmpeg"))

        for url in candidates where FileManager.default.isExecutableFile(atPath: url.path) {
            return url
        }
        return nil
    }

    private nonisolated static func extractWithFFmpegParallel(
        ffmpegURL: URL,
        videoURL: URL,
        count: Int,
        duration: Double
    ) async -> [DecodedFrameItem] {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("vtgm_prev_\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let videoPath = videoURL.path
        return await withTaskGroup(of: DecodedFrameItem?.self) { group in
            for idx in 0..<count {
                let t = duration * (Double(idx) + 0.5) / Double(count)
                let outPath = tmpDir.appendingPathComponent("f_\(idx).jpg")
                group.addTask {
                    if Task.isCancelled { return nil }
                    await ffmpegFrameLimiter.acquire()
                    defer {
                        Task { await ffmpegFrameLimiter.release() }
                    }
                    if Task.isCancelled { return nil }
                    let proc = Process()
                    proc.executableURL = ffmpegURL
                    proc.arguments = [
                        "-nostdin", "-hide_banner", "-loglevel", "error",
                        "-ss", String(format: "%.3f", max(0, t)),
                        "-i", videoPath,
                        "-frames:v", "1",
                        "-vf", "scale=260:-1",
                        "-q:v", "5",
                        "-y", outPath.path
                    ]
                    proc.standardOutput = Pipe()
                    proc.standardError = Pipe()
                    if (try? proc.run()) != nil {
                        proc.waitUntilExit()
                        if proc.terminationStatus == 0,
                           let data = try? Data(contentsOf: outPath),
                           let src = CGImageSourceCreateWithData(data as CFData, nil),
                           let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) {
                            return DecodedFrameItem(orderTime: t, image: cg, timestamp: t)
                        }
                    }
                    return nil
                }
            }

            var collected: [DecodedFrameItem] = []
            for await item in group {
                if let item { collected.append(item) }
            }
            collected.sort { $0.orderTime < $1.orderTime }
            return collected
        }
    }

    // MARK: - 纯 CoreGraphics + CoreText 离屏高速拼图

    private nonisolated static func composeContactSheetCG(
        meta: VideoMetaSnapshot,
        cache: DecodedVideoFramesCacheEntry,
        spec: GridRenderSettingsSnapshot
    ) -> CGImage? {
        let cols = max(1, spec.columns)
        let rows = max(1, spec.rows)
        let canvasW: CGFloat = 960
        let fontScale: CGFloat = 0.42

        let gap = min(34, max(0, spec.spacing * 1.0))
        let outerPad: CGFloat = 18

        let aspect: CGFloat = {
            if let cw = spec.customTileWidth, let ch = spec.customTileHeight, cw > 10, ch > 10 {
                return cw / ch
            }
            if meta.width > 0 && meta.height > 0 {
                return CGFloat(meta.width) / CGFloat(meta.height)
            }
            if cache.naturalSize.width > 1 && cache.naturalSize.height > 1 {
                return cache.naturalSize.width / cache.naturalSize.height
            }
            return 16.0 / 9.0
        }()

        let clampedAspect = max(0.35, min(3.6, aspect))
        let gridAvailW = canvasW - outerPad * 2 - gap * CGFloat(cols - 1)
        let tileW = max(28, gridAvailW / CGFloat(cols))
        let tileH = max(18, tileW / clampedAspect)

        let titleFontPx = max(11, min(28, spec.fileNameFontSize * fontScale))
        let metaFontPx = max(9.5, min(22, spec.durationFontSize * fontScale))
        let tsFontPx = max(8, min(18, spec.timestampFontSize * fontScale * 0.85))

        var infoParts: [String] = []
        if spec.showResolution {
            let w = meta.width > 0 ? meta.width : Int(cache.naturalSize.width.rounded())
            let h = meta.height > 0 ? meta.height : Int(cache.naturalSize.height.rounded())
            if w > 0 && h > 0 { infoParts.append("分辨率: \(w)×\(h)") }
        }
        let durVal = meta.duration > 0 ? meta.duration : cache.resolvedDuration
        if spec.showDuration && durVal > 0 {
            infoParts.append("时长: \(Self.formatHMS(durVal))")
        }
        if spec.showFileSize {
            let bytes: Int64 = meta.fileSizeBytes > 0
                ? meta.fileSizeBytes
                : ((try? FileManager.default.attributesOfItem(atPath: meta.url.path)[.size] as? Int64) ?? 0)
            if bytes > 0 {
                let fmt = ByteCountFormatter()
                fmt.allowedUnits = [.useMB, .useGB, .useKB]
                fmt.countStyle = .file
                infoParts.append("大小: \(fmt.string(fromByteCount: bytes))")
            }
        }
        if spec.showBitrate {
            let bps: Double
            if meta.bitrateBps > 0 {
                bps = Double(meta.bitrateBps)
            } else if durVal > 0 && meta.fileSizeBytes > 0 {
                bps = (Double(meta.fileSizeBytes) * 8.0) / durVal
            } else {
                bps = 0
            }
            if bps > 0 {
                infoParts.append(String(format: "码率: %.0f Kbps", bps / 1000.0))
            }
        }
        if spec.showVideoCodec && !meta.videoCodec.isEmpty {
            infoParts.append("编码: \(meta.videoCodec)")
        }

        let hasTitle = spec.showFileName
        let hasInfoLine = !infoParts.isEmpty
        var headerH: CGFloat = 0
        if hasTitle { headerH += titleFontPx + 6 }
        if hasInfoLine { headerH += metaFontPx + 6 }
        if headerH > 0 { headerH += 8 }

        let gridH = CGFloat(rows) * tileH + CGFloat(max(0, rows - 1)) * gap
        let canvasH = ceil(outerPad * 2 + headerH + gridH)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: Int(canvasW),
            height: Int(canvasH),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        ctx.interpolationQuality = .medium

        let bgCG = CGColor(
            red: CGFloat(spec.bgR),
            green: CGFloat(spec.bgG),
            blue: CGFloat(spec.bgB),
            alpha: 1.0
        )
        let textNS = NSColor(
            calibratedRed: CGFloat(spec.textR),
            green: CGFloat(spec.textG),
            blue: CGFloat(spec.textB),
            alpha: 1.0
        )
        let subTextNS = NSColor(
            calibratedRed: CGFloat(spec.textR),
            green: CGFloat(spec.textG),
            blue: CGFloat(spec.textB),
            alpha: 0.85
        )

        ctx.setFillColor(bgCG)
        ctx.fill(CGRect(x: 0, y: 0, width: canvasW, height: canvasH))

        func yFromTop(_ top: CGFloat, height: CGFloat) -> CGFloat {
            canvasH - top - height
        }

        var cursorTop = outerPad
        if hasTitle {
            let h = titleFontPx + 5
            let rect = CGRect(x: outerPad, y: yFromTop(cursorTop, height: h), width: canvasW - outerPad * 2, height: h)
            drawSingleLineText(meta.fileName, in: rect, fontSize: titleFontPx, bold: true, color: textNS, in: ctx)
            cursorTop += h + 1
        }

        if hasInfoLine {
            let h = metaFontPx + 5
            let rect = CGRect(x: outerPad, y: yFromTop(cursorTop, height: h), width: canvasW - outerPad * 2, height: h)
            drawSingleLineText(infoParts.joined(separator: "    "), in: rect, fontSize: metaFontPx, bold: false, color: subTextNS, in: ctx)
            cursorTop += h + 1
        }

        let gridStartTop = outerPad + headerH
        let tsFont = NSFont.monospacedDigitSystemFont(ofSize: tsFontPx, weight: .semibold)
        let tsAttributes: [NSAttributedString.Key: Any] = [
            .font: tsFont,
            .foregroundColor: NSColor.white
        ]

        for r in 0..<rows {
            for c in 0..<cols {
                let idx = r * cols + c
                let x = outerPad + CGFloat(c) * (tileW + gap)
                let top = gridStartTop + CGFloat(r) * (tileH + gap)
                let tileRect = CGRect(x: x, y: yFromTop(top, height: tileH), width: tileW, height: tileH)

                ctx.saveGState()
                ctx.clip(to: tileRect)

                if idx < cache.frames.count {
                    let entry = cache.frames[idx]
                    let imgW = CGFloat(entry.image.width)
                    let imgH = CGFloat(entry.image.height)
                    let scale = max(tileW / max(1, imgW), tileH / max(1, imgH))
                    let drawW = imgW * scale
                    let drawH = imgH * scale
                    let drawRect = CGRect(
                        x: tileRect.midX - drawW * 0.5,
                        y: tileRect.midY - drawH * 0.5,
                        width: drawW,
                        height: drawH
                    )
                    ctx.draw(entry.image, in: drawRect)

                    if spec.showTimestamp {
                        let attrStr = NSAttributedString(
                            string: Self.formatHMS(entry.timestamp),
                            attributes: tsAttributes
                        )
                        let line = CTLineCreateWithAttributedString(attrStr as CFAttributedString)
                        var ascent: CGFloat = 0
                        var descent: CGFloat = 0
                        var leading: CGFloat = 0
                        let textW = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
                        let textH = ascent + descent

                        let padX: CGFloat = 4.5
                        let padY: CGFloat = 2.0
                        let badgeW = textW + padX * 2
                        let badgeH = textH + padY * 2
                        let badgeRect = CGRect(
                            x: tileRect.maxX - badgeW - 4,
                            y: tileRect.minY + 4,
                            width: badgeW,
                            height: badgeH
                        )

                        let pill = CGPath(roundedRect: badgeRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                        ctx.setFillColor(CGColor(gray: 0.0, alpha: 0.62))
                        ctx.addPath(pill)
                        ctx.fillPath()

                        ctx.textMatrix = .identity
                        ctx.textPosition = CGPoint(x: badgeRect.minX + padX, y: badgeRect.minY + padY + descent)
                        CTLineDraw(line, ctx)
                    }
                } else {
                    ctx.setFillColor(CGColor(gray: 0.18, alpha: 1.0))
                    ctx.fill(tileRect)
                }

                ctx.restoreGState()
            }
        }

        return ctx.makeImage()
    }

    private nonisolated static func drawSingleLineText(
        _ text: String,
        in rect: CGRect,
        fontSize: CGFloat,
        bold: Bool,
        color: NSColor,
        in ctx: CGContext
    ) {
        let font = NSFont.systemFont(ofSize: fontSize, weight: bold ? .bold : .medium)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let fullLine = CTLineCreateWithAttributedString(attrStr as CFAttributedString)

        let tokenAttr = NSAttributedString(string: "…", attributes: attrs)
        let tokenLine = CTLineCreateWithAttributedString(tokenAttr as CFAttributedString)
        let line = CTLineCreateTruncatedLine(fullLine, Double(rect.width), .middle, tokenLine) ?? fullLine

        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)

        ctx.saveGState()
        ctx.textMatrix = .identity
        let baselineY = rect.minY + max(descent, (rect.height - (ascent + descent)) * 0.5 + descent)
        ctx.textPosition = CGPoint(x: rect.minX, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    nonisolated static func formatHMS(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "00:00:00" }
        let total = Int(seconds.rounded())
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

// MARK: - 2. 预览框内嵌 AVPlayer 播放与丝滑进度条寻帧控制器

@MainActor
final class InlineVideoPlayerController: ObservableObject {
    @Published var isPlaying: Bool = false
    @Published var isVideoModeActive: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0

    let player = AVPlayer()

    private var currentURL: URL?
    private var isScrubbing: Bool = false
    private var isSeekInProgress: Bool = false
    private var chaseTime: CMTime = .zero
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        setupObservers()
    }

    private func setupObservers() {
        let interval = CMTime(seconds: 0.08, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] cmTime in
            MainActor.assumeIsolated {
                guard let self else { return }
                if !self.isScrubbing, cmTime.seconds.isFinite {
                    self.currentTime = max(0, cmTime.seconds)
                }
                if let itemDur = self.player.currentItem?.duration.seconds, itemDur.isFinite, itemDur > 0 {
                    self.duration = itemDur
                }
            }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let endedObj = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, let endedObj, endedObj === self.player.currentItem else { return }
                self.isPlaying = false
            }
        }
    }

    func bindVideo(url: URL?, fallbackDuration: Double) {
        if currentURL == url {
            if duration <= 0 && fallbackDuration > 0 {
                duration = fallbackDuration
            }
            return
        }
        player.pause()
        isPlaying = false
        isVideoModeActive = false
        isScrubbing = false
        isSeekInProgress = false
        currentTime = 0
        duration = max(0, fallbackDuration)
        currentURL = url

        if let url {
            let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
            let item = AVPlayerItem(asset: asset)
            player.replaceCurrentItem(with: item)
            Task { [weak self] in
                if let cmDur = try? await asset.load(.duration), cmDur.seconds.isFinite, cmDur.seconds > 0 {
                    self?.duration = cmDur.seconds
                }
            }
        } else {
            player.replaceCurrentItem(with: nil)
        }
    }

    func togglePlayPause() {
        guard currentURL != nil else { return }
        isVideoModeActive = true

        if isPlaying {
            player.pause()
            isPlaying = false
        } else {
            if duration > 0 && currentTime >= duration - 0.15 {
                currentTime = 0
                player.seek(to: .zero, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            player.play()
            isPlaying = true
        }
    }

    func exitVideoModeToGrid() {
        guard isVideoModeActive || isPlaying else { return }
        player.pause()
        isPlaying = false
        isVideoModeActive = false
    }

    func handleScrubEditingChanged(_ editing: Bool) {
        guard currentURL != nil else { return }
        isScrubbing = editing
        if editing {
            isVideoModeActive = true
        } else {
            smoothSeek(to: currentTime)
        }
    }

    func scrub(to seconds: Double) {
        guard currentURL != nil else { return }
        if !isVideoModeActive {
            isVideoModeActive = true
        }
        let maxDur = max(duration, 0.1)
        let clamped = max(0, min(seconds, maxDur))
        currentTime = clamped
        smoothSeek(to: clamped)
    }

    private func smoothSeek(to seconds: Double) {
        let target = CMTime(seconds: seconds, preferredTimescale: 600)
        guard CMTimeCompare(target, chaseTime) != 0 else { return }
        chaseTime = target
        if !isSeekInProgress {
            performChaseSeek()
        }
    }

    private func performChaseSeek() {
        isSeekInProgress = true
        let seekTarget = chaseTime
        player.seek(to: seekTarget, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if CMTimeCompare(seekTarget, self.chaseTime) == 0 {
                    self.isSeekInProgress = false
                } else {
                    self.performChaseSeek()
                }
            }
        }
    }

    func stopAll() {
        player.pause()
        isPlaying = false
    }
}

@MainActor
struct InlineAVPlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.black.cgColor
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }
}
