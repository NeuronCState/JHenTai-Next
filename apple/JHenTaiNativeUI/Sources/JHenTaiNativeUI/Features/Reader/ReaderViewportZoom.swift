import CoreGraphics
import Observation
import SwiftUI

public enum ReaderViewportZoomAxis: Equatable, Sendable {
    case paged
    case verticalContinuous
    case horizontalContinuous
}

public enum ReaderViewportZoomMath {
    public static let minScale: CGFloat = 1.0
    public static let maxScale: CGFloat = 4.0
    public static let resetThreshold: CGFloat = 1.05

    public static func clampedScale(_ scale: CGFloat) -> CGFloat {
        min(maxScale, max(minScale, scale))
    }

    public static func clampedOffset(
        _ offset: CGSize,
        scale: CGFloat,
        viewportSize: CGSize
    ) -> CGSize {
        guard scale > 1.001, viewportSize.width > 0, viewportSize.height > 0 else {
            return .zero
        }
        let maxX = viewportSize.width * (scale - 1.0) / 2.0
        let maxY = viewportSize.height * (scale - 1.0) / 2.0
        return CGSize(
            width: min(maxX, max(-maxX, offset.width)),
            height: min(maxY, max(-maxY, offset.height))
        )
    }

    public static func anchoredOffset(
        currentOffset: CGSize,
        currentScale: CGFloat,
        nextScale: CGFloat,
        anchor: UnitPoint,
        viewportSize: CGSize
    ) -> CGSize {
        guard nextScale > 1.001, viewportSize.width > 0, viewportSize.height > 0 else {
            return .zero
        }
        let p = CGSize(
            width: (anchor.x - 0.5) * viewportSize.width,
            height: (anchor.y - 0.5) * viewportSize.height
        )
        let ratio = nextScale / max(1.0, currentScale)
        let raw = CGSize(
            width: currentOffset.width * ratio + p.width * (1.0 - ratio),
            height: currentOffset.height * ratio + p.height * (1.0 - ratio)
        )
        return clampedOffset(raw, scale: nextScale, viewportSize: viewportSize)
    }

    public static func doubleTapTargetScale(
        currentScale: CGFloat,
        configuredScale: CGFloat
    ) -> CGFloat {
        if currentScale > ReaderPageTurnGuard.zoomedScale {
            return 1.0
        }
        return min(maxScale, max(1.5, configuredScale))
    }

    public static func continuousPanDelta(
        translation: CGSize,
        axis: ReaderViewportZoomAxis,
        isAtScrollStart: Bool,
        isAtScrollEnd: Bool
    ) -> CGSize {
        switch axis {
        case .paged:
            return translation

        case .verticalContinuous:
            let dx: CGFloat = abs(translation.height) > abs(translation.width) * 1.5
                ? 0
                : translation.width
            let dy: CGFloat = ((isAtScrollStart && translation.height > 0)
                || (isAtScrollEnd && translation.height < 0))
                ? translation.height
                : 0
            return CGSize(width: dx, height: dy)

        case .horizontalContinuous:
            let dy: CGFloat = abs(translation.width) > abs(translation.height) * 1.5
                ? 0
                : translation.height
            let dx: CGFloat = ((isAtScrollStart && translation.width > 0)
                || (isAtScrollEnd && translation.width < 0))
                ? translation.width
                : 0
            return CGSize(width: dx, height: dy)
        }
    }
}

@available(iOS 17.0, macOS 14.0, *)
@MainActor
@Observable
public final class ReaderViewportZoomController {
    public var scale: CGFloat = 1.0
    public var offset: CGSize = .zero
    public var viewportSize: CGSize = .zero
    @ObservationIgnored public var onZoomedChanged: ((Bool) -> Void)?
    @ObservationIgnored private var lastReportedZoomed: Bool = false

    public var isZoomed: Bool {
        scale > ReaderPageTurnGuard.zoomedScale
    }

    public init() {}

    private func syncZoomedState() {
        let zoomed = isZoomed
        if zoomed != lastReportedZoomed {
            lastReportedZoomed = zoomed
            onZoomedChanged?(zoomed)
        }
    }

    public func updateViewportSize(_ newSize: CGSize) {
        guard viewportSize != newSize else { return }
        viewportSize = newSize
        let clamped = ReaderViewportZoomMath.clampedOffset(
            offset,
            scale: scale,
            viewportSize: newSize
        )
        if offset != clamped {
            offset = clamped
        }
    }

    public func reset(animated: Bool = true) {
        if animated {
            withAnimation(.spring(duration: 0.22)) {
                scale = 1.0
                offset = .zero
            }
        } else {
            scale = 1.0
            offset = .zero
        }
        syncZoomedState()
    }

    public func toggleDoubleTapZoom(
        configuredScale: CGFloat,
        anchor: UnitPoint = .center,
        animated: Bool = true
    ) {
        let target = ReaderViewportZoomMath.doubleTapTargetScale(
            currentScale: scale,
            configuredScale: configuredScale
        )
        let nextOffset = target > ReaderPageTurnGuard.zoomedScale
            ? ReaderViewportZoomMath.anchoredOffset(
                currentOffset: offset,
                currentScale: scale,
                nextScale: target,
                anchor: anchor,
                viewportSize: viewportSize
            )
            : .zero
        withAnimation(animated ? .spring(duration: 0.25) : nil) {
            scale = target
            offset = nextOffset
        }
        syncZoomedState()
    }

    public func applyIncrementalZoom(
        factor: CGFloat,
        location: CGPoint,
        in size: CGSize
    ) {
        let next = ReaderViewportZoomMath.clampedScale(scale * factor)
        if next <= 1.01 {
            scale = 1.0
            offset = .zero
        } else {
            let anchor = UnitPoint(
                x: min(1.0, max(0.0, location.x / max(1.0, size.width))),
                y: min(1.0, max(0.0, location.y / max(1.0, size.height)))
            )
            offset = ReaderViewportZoomMath.anchoredOffset(
                currentOffset: offset,
                currentScale: scale,
                nextScale: next,
                anchor: anchor,
                viewportSize: size
            )
            scale = next
        }
        syncZoomedState()
    }

    public func updatePinch(
        baseScale: CGFloat,
        baseOffset: CGSize,
        magnification: CGFloat,
        anchor: UnitPoint,
        in size: CGSize
    ) {
        let nextScale = ReaderViewportZoomMath.clampedScale(baseScale * magnification)
        let nextOffset = ReaderViewportZoomMath.anchoredOffset(
            currentOffset: baseOffset,
            currentScale: baseScale,
            nextScale: nextScale,
            anchor: anchor,
            viewportSize: size
        )
        scale = nextScale
        offset = nextOffset
    }

    public func finishPinch() {
        if scale <= 1.001 {
            scale = 1.0
            offset = .zero
            syncZoomedState()
        } else if scale < ReaderViewportZoomMath.resetThreshold {
            reset(animated: true)
        } else {
            syncZoomedState()
        }
    }

    public func updatePan(baseOffset: CGSize, delta: CGSize, in size: CGSize) {
        offset = ReaderViewportZoomMath.clampedOffset(
            CGSize(width: baseOffset.width + delta.width, height: baseOffset.height + delta.height),
            scale: scale,
            viewportSize: size
        )
    }

    public func commitPinch(
        magnification: CGFloat,
        anchor: UnitPoint,
        in size: CGSize
    ) {
        let next = ReaderViewportZoomMath.clampedScale(scale * magnification)
        if next <= 1.001 {
            scale = 1.0
            offset = .zero
            syncZoomedState()
        } else if next < ReaderViewportZoomMath.resetThreshold {
            reset(animated: true)
        } else {
            offset = ReaderViewportZoomMath.anchoredOffset(
                currentOffset: offset,
                currentScale: scale,
                nextScale: next,
                anchor: anchor,
                viewportSize: size
            )
            scale = next
            syncZoomedState()
        }
    }

    public func commitPan(delta: CGSize, in size: CGSize) {
        offset = ReaderViewportZoomMath.clampedOffset(
            CGSize(width: offset.width + delta.width, height: offset.height + delta.height),
            scale: scale,
            viewportSize: size
        )
    }
}

@available(iOS 26.0, macOS 26.0, *)
struct ReaderViewportZoomContainer<Content: View>: View {
    let controller: ReaderViewportZoomController
    let zoomAxis: ReaderViewportZoomAxis
    let isAtScrollStart: () -> Bool
    let isAtScrollEnd: () -> Bool
    let content: Content

    @State private var pinchStart: (scale: CGFloat, offset: CGSize)?
    @GestureState private var isPinching = false
    @State private var panStartOffset: CGSize?
    @GestureState private var isPanning = false

    init(
        controller: ReaderViewportZoomController,
        zoomAxis: ReaderViewportZoomAxis,
        isAtScrollStart: @escaping () -> Bool,
        isAtScrollEnd: @escaping () -> Bool,
        @ViewBuilder content: () -> Content
    ) {
        self.controller = controller
        self.zoomAxis = zoomAxis
        self.isAtScrollStart = isAtScrollStart
        self.isAtScrollEnd = isAtScrollEnd
        self.content = content()
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size

            content
                .frame(width: size.width, height: size.height)
                .scaleEffect(controller.scale)
                .offset(controller.offset)
                .clipped()
                .contentShape(Rectangle())
                .simultaneousGesture(magnifyGesture(in: size))
                .highPriorityGesture(
                    zoomAxis == .paged && controller.isZoomed
                        ? pagedPanGesture(in: size)
                        : nil
                )
                .simultaneousGesture(
                    zoomAxis != .paged && controller.isZoomed
                        ? continuousPanGesture(in: size)
                        : nil
                )
                .onAppear {
                    controller.updateViewportSize(size)
                }
                .onChange(of: size) { _, newSize in
                    controller.updateViewportSize(newSize)
                }
                .onChange(of: isPinching) { _, active in
                    if !active, pinchStart != nil {
                        pinchStart = nil
                        controller.finishPinch()
                    }
                }
                .onChange(of: isPanning) { _, active in
                    if !active {
                        panStartOffset = nil
                    }
                }
        }
    }

    private func magnifyGesture(in size: CGSize) -> some Gesture {
        MagnifyGesture()
            .updating($isPinching) { _, state, _ in
                state = true
            }
            .onChanged { value in
                let start: (scale: CGFloat, offset: CGSize)
                if let existing = pinchStart {
                    start = existing
                } else {
                    start = (controller.scale, controller.offset)
                    pinchStart = start
                }
                controller.updatePinch(
                    baseScale: start.scale,
                    baseOffset: start.offset,
                    magnification: value.magnification,
                    anchor: value.startAnchor,
                    in: size
                )
            }
            .onEnded { value in
                if let start = pinchStart {
                    controller.updatePinch(
                        baseScale: start.scale,
                        baseOffset: start.offset,
                        magnification: value.magnification,
                        anchor: value.startAnchor,
                        in: size
                    )
                }
                pinchStart = nil
                controller.finishPinch()
            }
    }

    private func pagedPanGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .updating($isPanning) { _, state, _ in
                state = true
            }
            .onChanged { value in
                let start = panStartOffset ?? controller.offset
                if panStartOffset == nil {
                    panStartOffset = start
                }
                controller.updatePan(
                    baseOffset: start,
                    delta: value.translation,
                    in: size
                )
            }
            .onEnded { value in
                if let start = panStartOffset {
                    controller.updatePan(
                        baseOffset: start,
                        delta: value.translation,
                        in: size
                    )
                }
                panStartOffset = nil
            }
    }

    private func continuousPanGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($isPanning) { _, state, _ in
                state = true
            }
            .onChanged { value in
                let start = panStartOffset ?? controller.offset
                if panStartOffset == nil {
                    panStartOffset = start
                }
                let filtered = ReaderViewportZoomMath.continuousPanDelta(
                    translation: value.translation,
                    axis: zoomAxis,
                    isAtScrollStart: isAtScrollStart(),
                    isAtScrollEnd: isAtScrollEnd()
                )
                controller.updatePan(
                    baseOffset: start,
                    delta: filtered,
                    in: size
                )
            }
            .onEnded { value in
                if let start = panStartOffset {
                    let filtered = ReaderViewportZoomMath.continuousPanDelta(
                        translation: value.translation,
                        axis: zoomAxis,
                        isAtScrollStart: isAtScrollStart(),
                        isAtScrollEnd: isAtScrollEnd()
                    )
                    controller.updatePan(
                        baseOffset: start,
                        delta: filtered,
                        in: size
                    )
                }
                panStartOffset = nil
            }
    }
}
