import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import JHenTaiNativeUI

@Suite("Reader session bugfixes")
struct ReaderSessionBugfixTests {
    @Test("Double-page jumps normalize to the spread lead")
    func spreadLeadNormalization() {
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 2, totalPages: 5, displayFirstPageAlone: true, isRTL: false
        ) == 1)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 1, totalPages: 5, displayFirstPageAlone: true, isRTL: false
        ) == 1)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 0, totalPages: 5, displayFirstPageAlone: true, isRTL: false
        ) == 0)
        // Five pages with the cover alone leaves [3, 4] as the last spread.
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 4, totalPages: 5, displayFirstPageAlone: true, isRTL: false
        ) == 3)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 3, totalPages: 4, displayFirstPageAlone: true, isRTL: false
        ) == 3)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 2, totalPages: 5, displayFirstPageAlone: true, isRTL: true
        ) == 1)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 1, totalPages: 4, displayFirstPageAlone: false, isRTL: false
        ) == 0)
        #expect(ReaderSpreadLayout.normalizedLeadPage(
            pageIndex: 3, totalPages: 4, displayFirstPageAlone: false, isRTL: true
        ) == 2)
    }

    @Test("Continuous visible pages come from frames, not only the current page")
    func continuousVisiblePagesUseFrames() {
        let frames: [Int: CGRect] = [
            3: CGRect(x: 0, y: -100, width: 400, height: 500),
            4: CGRect(x: 0, y: 400, width: 400, height: 500),
            5: CGRect(x: 0, y: 900, width: 400, height: 500),
        ]
        let visible = ReaderVisiblePageResolver.visiblePages(
            currentPage: 3,
            mode: .vertical,
            totalPages: 10,
            displayFirstPageAlone: true,
            continuousFrames: frames,
            viewportLength: 800
        )
        #expect(visible == [3, 4])
        let withoutFrames = ReaderVisiblePageResolver.visiblePages(
            currentPage: 3,
            mode: .vertical,
            totalPages: 10,
            displayFirstPageAlone: true
        )
        #expect(withoutFrames == [3])
    }

    @Test("A fully visible final page wins over the page that covers the midpoint")
    func lastPageFullyVisible() {
        let shortFinal: [Int: CGRect] = [
            8: CGRect(x: 0, y: -200, width: 400, height: 900),
            9: CGRect(x: 0, y: 700, width: 400, height: 80),
        ]
        #expect(ReaderVisiblePageResolver.dominantPage(
            frames: shortFinal,
            viewportLength: 800,
            isVertical: true,
            isAtEnd: false,
            totalPages: 10
        ) == 9)

        let tallFinal: [Int: CGRect] = [
            6: CGRect(x: 0, y: -100, width: 400, height: 900),
            7: CGRect(x: 0, y: 700, width: 400, height: 1200),
        ]
        #expect(ReaderVisiblePageResolver.dominantPage(
            frames: tallFinal,
            viewportLength: 800,
            isVertical: true,
            isAtEnd: false,
            totalPages: 8
        ) == 6)

        let horizontalShortFinal: [Int: CGRect] = [
            2: CGRect(x: -300, y: 0, width: 900, height: 800),
            3: CGRect(x: 600, y: 0, width: 180, height: 800),
        ]
        #expect(ReaderVisiblePageResolver.dominantPage(
            frames: horizontalShortFinal,
            viewportLength: 800,
            isVertical: false,
            isAtEnd: false,
            totalPages: 4
        ) == 3)
    }

    @Test("Zoomed scale on any visible page blocks a page turn")
    func zoomGuard() {
        #expect(!ReaderPageTurnGuard.shouldBlockPageTurn(visibleScales: [1, 1]))
        #expect(!ReaderPageTurnGuard.shouldBlockPageTurn(visibleScales: [1, ReaderPageTurnGuard.zoomedScale]))
        #expect(ReaderPageTurnGuard.shouldBlockPageTurn(visibleScales: [1, 1.06]))
        #expect(ReaderPageTurnGuard.shouldBlockPageTurn(visibleScales: [2.5]))
        #expect(!ReaderPageTurnGuard.shouldBlockPageTurn(visibleScales: []))
    }

    @Test("FitWidth and sub-second auto-turn values are not written back as their display fallback")
    func normalizedReadSettingsAreNotPersisted() {
        #expect(!ReaderReadSettingWriteback.shouldPersistReadDirection(
            stored: "right2leftSinglePageFitWidth",
            candidate: "right2leftSinglePage"
        ))
        #expect(!ReaderReadSettingWriteback.shouldPersistReadDirection(
            stored: "left2rightSinglePageFitWidth",
            candidate: "left2rightSinglePage"
        ))
        #expect(ReaderReadSettingWriteback.shouldPersistReadDirection(
            stored: "right2leftSinglePageFitWidth",
            candidate: "top2bottomList"
        ))
        #expect(ReaderReadSettingWriteback.shouldPersistReadDirection(
            stored: "left2rightSinglePage",
            candidate: "right2leftSinglePage"
        ))
        #expect(!ReaderReadSettingWriteback.shouldPersistAutoModeInterval(stored: 0.5, candidate: 1))
        #expect(ReaderReadSettingWriteback.shouldPersistAutoModeInterval(stored: 0.5, candidate: 1.5))
        #expect(ReaderReadSettingWriteback.shouldPersistAutoModeInterval(stored: 2, candidate: 2))
    }

    @Test("Pointer x selects the page actually under the cursor in a spread")
    func spreadPointerHitTesting() {
        let ltr = ReaderSpreadHitTesting.leftToRightPages(hstackOrder: [1, 2], placesFirstItemOnRight: false)
        #expect(ReaderSpreadHitTesting.pageIndex(x: 10, width: 200, pagesLeftToRight: ltr) == 1)
        #expect(ReaderSpreadHitTesting.pageIndex(x: 150, width: 200, pagesLeftToRight: ltr) == 2)

        let rtl = ReaderSpreadHitTesting.visualPages(
            hstackOrder: [5, 4], forcedLeftToRight: false, ambientIsRightToLeft: true
        )
        #expect(rtl == [4, 5])
        #expect(ReaderSpreadHitTesting.pageIndex(x: 10, width: 200, pagesLeftToRight: rtl) == 4)
        #expect(ReaderSpreadHitTesting.pageIndex(x: 150, width: 200, pagesLeftToRight: rtl) == 5)
    }

    @Test("Super-resolution refetch keeps translation fields when the new DTO is untranslated")
    func preserveTranslationAcrossSuperResolution() {
        let translated = ReaderPageImageDTO(
            pageIndex: 2,
            filePath: "/original.jpg",
            isTranslated: true,
            translatedBlocks: [TranslatedTextBlockDTO(x: 0.1, y: 0.2, width: 0.3, height: 0.1, text: "hello")],
            translatedImagePath: "/translated.png"
        )
        let superResolved = ReaderPageImageDTO(
            pageIndex: 2,
            filePath: "/sr.jpg",
            isSuperResolved: true
        )
        let merged = ReaderPageTranslationMerge.merged(superResolved, preserving: translated)
        #expect(merged.isSuperResolved)
        #expect(merged.isTranslated)
        #expect(merged.filePath == "/sr.jpg")
        #expect(merged.translatedImagePath == "/translated.png")
        #expect(merged.translatedBlocks?.first?.text == "hello")

        let alreadyTranslated = ReaderPageImageDTO(pageIndex: 2, filePath: "/sr-tr.jpg", isTranslated: true)
        #expect(ReaderPageTranslationMerge.merged(alreadyTranslated, preserving: translated).filePath == "/sr-tr.jpg")
    }

    @Test("iOS paged spreads are forced LTR so an RTL spread array keeps its visual order")
    func rtlSpreadVisualOrderIsNotReversed() {
        // On iOS the spread HStack is wrapped in `.environment(\.layoutDirection, .leftToRight)`,
        // so the RTL spread [2, 1] really does draw page 2 on the left and page 1 on the right.
        let iosVisual = ReaderSpreadHitTesting.visualPages(
            hstackOrder: [2, 1], forcedLeftToRight: true, ambientIsRightToLeft: true
        )
        #expect(iosVisual == [2, 1])
        #expect(ReaderSpreadHitTesting.pageIndex(x: 10, width: 200, pagesLeftToRight: iosVisual) == 2)
        #expect(ReaderSpreadHitTesting.pageIndex(x: 190, width: 200, pagesLeftToRight: iosVisual) == 1)

        // macOS follows the ambient layout direction: an RTL HStack puts the first item on the right.
        let macVisual = ReaderSpreadHitTesting.visualPages(
            hstackOrder: [2, 1], forcedLeftToRight: false, ambientIsRightToLeft: true
        )
        #expect(macVisual == [1, 2])
        let macLTR = ReaderSpreadHitTesting.visualPages(
            hstackOrder: [2, 1], forcedLeftToRight: false, ambientIsRightToLeft: false
        )
        #expect(macLTR == [2, 1])
        let ltrSpread = ReaderSpreadHitTesting.visualPages(
            hstackOrder: [1, 2], forcedLeftToRight: true, ambientIsRightToLeft: true
        )
        #expect(ltrSpread == [1, 2])
    }

    @Test("Retranslation bypasses the loaded-translation short-circuit while normal loads reuse it")
    func retranslateBypassesLoadedTranslationReuse() {
        // Normal request for an already translated page: reuse, no RPC.
        #expect(ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: false,
            forceRefresh: false, useTranslation: true, useSuperRes: false
        ))
        // After an image-translation config change we must re-request even though the old
        // DTO is still translated; otherwise retranslateAfterImageSettingsChange is a no-op.
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: false,
            forceRefresh: false, useTranslation: true, useSuperRes: false, retranslate: true
        ))
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: false, isSuperResolved: false,
            forceRefresh: false, useTranslation: true, useSuperRes: false
        ))
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: false,
            forceRefresh: false, useTranslation: false, useSuperRes: true
        ))
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: false, isTranslated: true, isSuperResolved: true,
            forceRefresh: false, useTranslation: false, useSuperRes: false
        ))
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: true,
            forceRefresh: true, useTranslation: false, useSuperRes: false
        ))
        #expect(ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: true,
            forceRefresh: false, useTranslation: false, useSuperRes: true
        ))
    }

    @Test("A failed retranslation keeps the old translation but reports the new error")
    func translationMergePreservesNewError() {
        let translated = ReaderPageImageDTO(
            pageIndex: 2,
            filePath: "/original.jpg",
            isTranslated: true,
            translatedBlocks: [TranslatedTextBlockDTO(x: 0.1, y: 0.2, width: 0.3, height: 0.1, text: "hello")],
            translatedImagePath: "/translated.png"
        )
        let failed = ReaderPageImageDTO(
            pageIndex: 2, filePath: "/sr.jpg", isSuperResolved: true,
            isTranslated: false, translationError: "NO_TEXT"
        )
        let merged = ReaderPageTranslationMerge.merged(failed, preserving: translated)
        #expect(merged.isTranslated)
        #expect(merged.isSuperResolved)
        #expect(merged.translationError == "NO_TEXT")
        #expect(merged.translatedBlocks?.first?.text == "hello")
        #expect(merged.translatedImagePath == "/translated.png")
    }

    @Test("forceRetranslate is forwarded from ReaderView through the bridge without forceRefresh")
    func forceRetranslateBridgeForwarding() throws {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let bridge = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Bridge/JHenTaiBridgeClient+V2.swift"),
            encoding: .utf8
        )
        #expect(bridge.contains("forceRetranslate: Bool = false"))
        #expect(bridge.contains("args[\"forceRetranslate\"] = true"))

        let reader = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
        #expect(reader.contains("forceRetranslate: retranslate"))
        #expect(reader.contains("where index >= startPage"))
        #expect(reader.contains("where page >= startPage"))
    }

    @Test("Adaptive 3D LUT cube builder and Core Image EDR switches are wired")
    func adaptive3DLUTAndCoreImageEDR() throws {
        let dim = ReaderColorEnhancer.lutDimension
        let entries = dim * dim * dim
        let basis = [Float](repeating: 0.5, count: 3 * 3 * entries)
        let cubeData = try #require(
            ReaderColorEnhancer.buildColorCubeData(basisLuts: basis, weights: [1.0, 0.0, 0.0])
        )
        #expect(cubeData.count == entries * 4 * MemoryLayout<Float>.stride)

        let decoded = try JSONDecoder().decode(
            Adaptive3DLUTPredictionDTO.self,
            from: Data(#"{"ready":true,"weights":[0.6,0.3,0.1],"lutsPath":"/tmp/luts.bin"}"#.utf8)
        )
        #expect(decoded.ready)
        #expect(decoded.weights == [0.6, 0.3, 0.1])

        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let reader = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Reader/ReaderView.swift"),
            encoding: .utf8
        )
        #expect(reader.contains("Toggle(isOn: $enableAdaptive3DLUT)"))
        #expect(reader.contains("Toggle(isOn: $enableCoreImageEDR)"))

        let pageView = try String(
            contentsOf: package.appendingPathComponent("Sources/JHenTaiNativeUI/Features/Reader/ZoomableReaderPageView.swift"),
            encoding: .utf8
        )
        #expect(pageView.contains(".allowedDynamicRange(enableCoreImageEDR ? .high : .standard)"))
    }

    @Test("Auto-turn stops on the final two-page spread instead of spinning forever")
    func autoTurnStopsOnFinalTwoPageSpread() {
        // totalPages 9 with cover-alone: last spread is [7, 8] (lead 7). A raw
        // `currentPage + 1 < totalPages` check would loop forever there.
        #expect(!ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 7, totalPages: 9, mode: .doublePageLTR, displayFirstPageAlone: true
        ))
        #expect(ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 5, totalPages: 9, mode: .doublePageLTR, displayFirstPageAlone: true
        ))
        // totalPages 10 with cover-alone: last spread is the single page [9].
        #expect(!ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 9, totalPages: 10, mode: .doublePageLTR, displayFirstPageAlone: true
        ))
        #expect(ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 7, totalPages: 10, mode: .doublePageLTR, displayFirstPageAlone: true
        ))
        // displayFirstPageAlone=false, totalPages 10: last spread is [8, 9].
        #expect(!ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 8, totalPages: 10, mode: .doublePageRTL, displayFirstPageAlone: false
        ))
        // Single-page / continuous modes compare against the page count.
        #expect(ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 8, totalPages: 10, mode: .horizontalLTR, displayFirstPageAlone: false
        ))
        #expect(!ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 9, totalPages: 10, mode: .horizontalLTR, displayFirstPageAlone: true
        ))
        #expect(!ReaderAutoTurnAdvance.hasForwardTarget(
            pageIndex: 0, totalPages: 1, mode: .vertical, displayFirstPageAlone: true
        ))
    }

    @Test("Viewport zoom math clamps scale and offset to viewport bounds")
    func viewportZoomClamping() {
        #expect(ReaderViewportZoomMath.clampedScale(0.5) == 1.0)
        #expect(ReaderViewportZoomMath.clampedScale(2.2) == 2.2)
        #expect(ReaderViewportZoomMath.clampedScale(6.0) == 4.0)

        let size = CGSize(width: 400, height: 800)
        #expect(ReaderViewportZoomMath.clampedOffset(
            CGSize(width: 120, height: -80), scale: 1.0, viewportSize: size
        ) == .zero)
        #expect(ReaderViewportZoomMath.clampedOffset(
            CGSize(width: 120, height: -80), scale: 1.0005, viewportSize: size
        ) == .zero)

        let clamped = ReaderViewportZoomMath.clampedOffset(
            CGSize(width: 300, height: -600), scale: 2.0, viewportSize: size
        )
        #expect(clamped == CGSize(width: 200, height: -400))
    }

    @Test("Viewport zoom preserves focal point when zooming from non-center anchor")
    func viewportZoomAnchoredOffset() {
        let size = CGSize(width: 400, height: 800)
        let anchor = UnitPoint(x: 0.75, y: 0.25)
        // Center-relative anchor point p = (100, -200).
        // Zooming 1.0 -> 2.0: o2 = 0 * 2 + p * (1 - 2) = (-100, 200), within bounds (±200, ±400).
        let next = ReaderViewportZoomMath.anchoredOffset(
            currentOffset: .zero,
            currentScale: 1.0,
            nextScale: 2.0,
            anchor: anchor,
            viewportSize: size
        )
        #expect(abs(next.width - (-100)) < 0.001)
        #expect(abs(next.height - 200) < 0.001)

        // Zooming 1.0 -> 2.0 from corner (1, 1): raw (-200, -400), right on bounds.
        let corner = ReaderViewportZoomMath.anchoredOffset(
            currentOffset: .zero,
            currentScale: 1.0,
            nextScale: 2.0,
            anchor: UnitPoint(x: 1.0, y: 1.0),
            viewportSize: size
        )
        #expect(abs(corner.width - (-200)) < 0.001)
        #expect(abs(corner.height - (-400)) < 0.001)

        // Extreme offset is clamped to max bounds.
        let overshot = ReaderViewportZoomMath.anchoredOffset(
            currentOffset: CGSize(width: 500, height: -900),
            currentScale: 2.0,
            nextScale: 3.0,
            anchor: UnitPoint(x: 0.0, y: 1.0),
            viewportSize: size
        )
        #expect(overshot == CGSize(width: 400, height: -800))
    }

    @Test("Double-tap zoom respects configured scale up to max and resets when zoomed")
    func viewportDoubleTapTargetScale() {
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 1.0, configuredScale: 2.5) == 2.5)
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 1.0, configuredScale: 3.0) == 3.0)
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 1.0, configuredScale: 5.5) == 4.0)
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 1.0, configuredScale: 1.1) == 1.5)
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 1.2, configuredScale: 2.5) == 1.0)
        #expect(ReaderViewportZoomMath.doubleTapTargetScale(currentScale: 2.5, configuredScale: 2.5) == 1.0)
    }

    @Test("Continuous pan delta lets ScrollView own primary axis except at edges")
    func viewportContinuousPanFiltering() {
        // Paged mode passes full translation.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 30, height: 80),
            axis: .paged,
            isAtScrollStart: false,
            isAtScrollEnd: false
        ) == CGSize(width: 30, height: 80))

        // Vertical continuous: mostly vertical drag mid-scroll produces zero pan.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 10, height: -60),
            axis: .verticalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: false
        ) == .zero)

        // Vertical continuous: horizontal drag pans X only mid-scroll.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: -50, height: 20),
            axis: .verticalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: false
        ) == CGSize(width: -50, height: 0))

        // Vertical continuous: at start edge dragging down allows Y reveal; dragging up does not.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 5, height: 40),
            axis: .verticalContinuous,
            isAtScrollStart: true,
            isAtScrollEnd: false
        ) == CGSize(width: 0, height: 40))
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 5, height: -40),
            axis: .verticalContinuous,
            isAtScrollStart: true,
            isAtScrollEnd: false
        ) == .zero)

        // Vertical continuous: at end edge dragging up allows Y reveal.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 5, height: -40),
            axis: .verticalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: true
        ) == CGSize(width: 0, height: -40))

        // Horizontal continuous: mostly horizontal drag mid-scroll produces zero pan.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: -60, height: 10),
            axis: .horizontalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: false
        ) == .zero)

        // Horizontal continuous: vertical drag pans Y only mid-scroll.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 15, height: -45),
            axis: .horizontalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: false
        ) == CGSize(width: 0, height: -45))

        // Horizontal continuous: edge reveal at start/end.
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: 35, height: 5),
            axis: .horizontalContinuous,
            isAtScrollStart: true,
            isAtScrollEnd: false
        ) == CGSize(width: 35, height: 0))
        #expect(ReaderViewportZoomMath.continuousPanDelta(
            translation: CGSize(width: -35, height: 5),
            axis: .horizontalContinuous,
            isAtScrollStart: false,
            isAtScrollEnd: true
        ) == CGSize(width: -35, height: 0))
    }

    @MainActor
    @Test("Viewport zoom controller emits onZoomedChanged only on zoomed state transitions")
    func viewportZoomControllerTransitions() {
        let controller = ReaderViewportZoomController()
        let size = CGSize(width: 400, height: 800)
        var events: [Bool] = []
        controller.onZoomedChanged = { events.append($0) }

        controller.applyIncrementalZoom(factor: 1.5, location: CGPoint(x: 200, y: 400), in: size)
        controller.applyIncrementalZoom(factor: 1.2, location: CGPoint(x: 200, y: 400), in: size)
        controller.commitPinch(magnification: 1.1, anchor: .center, in: size)
        #expect(events == [true])
        #expect(controller.isZoomed)

        controller.reset(animated: false)
        controller.reset(animated: false)
        #expect(events == [true, false])
        #expect(!controller.isZoomed)
    }

    @MainActor
    @Test("Live pinch shrink from 2.5x to 1.0x finishes cleanly without snapping back to 2.5x")
    func viewportLivePinchShrinkFinishesCleanly() {
        let controller = ReaderViewportZoomController()
        let size = CGSize(width: 400, height: 800)
        var events: [Bool] = []
        controller.onZoomedChanged = { events.append($0) }

        // Zoom in to 2.5x from an off-center anchor and finish.
        controller.updatePinch(
            baseScale: 1.0,
            baseOffset: .zero,
            magnification: 2.5,
            anchor: UnitPoint(x: 0.75, y: 0.25),
            in: size
        )
        #expect(controller.scale == 2.5)
        #expect(events.isEmpty) // Mid-pinch must not emit zoomed transitions.
        controller.finishPinch()
        #expect(events == [true])
        #expect(controller.isZoomed)

        // Pinch down from 2.5x to 1.0x.
        let baseScale = controller.scale
        let baseOffset = controller.offset
        controller.updatePinch(
            baseScale: baseScale,
            baseOffset: baseOffset,
            magnification: 0.4,
            anchor: .center,
            in: size
        )
        #expect(controller.scale == 1.0)
        #expect(controller.offset == .zero)
        #expect(events == [true])

        controller.finishPinch()
        #expect(controller.scale == 1.0)
        #expect(controller.offset == .zero)
        #expect(!controller.isZoomed)
        #expect(events == [true, false])
    }

    @Test("Turning super resolution off reloads an upscaled page without forcing a refresh")
    func discardingSuperResolutionSkipsOnlyUpscaledPages() {
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: true, isSuperResolved: true,
            forceRefresh: false, useTranslation: true, useSuperRes: false,
            discardSuperResolution: true
        ))
        #expect(!ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: false, isSuperResolved: true,
            forceRefresh: false, useTranslation: false, useSuperRes: false,
            discardSuperResolution: true
        ))
        #expect(ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: false, isSuperResolved: false,
            forceRefresh: false, useTranslation: false, useSuperRes: false,
            discardSuperResolution: true
        ))
        // Without the flag an upscaled page is still kept as is.
        #expect(ReaderPageLoadPolicy.shouldReuseLoaded(
            fileExists: true, isTranslated: false, isSuperResolved: true,
            forceRefresh: false, useTranslation: false, useSuperRes: false
        ))
    }

    @Test("Overlay translations carry over to the original image, repaired images do not")
    func overlayTranslationReuse() {
        let block = TranslatedTextBlockDTO(x: 0.1, y: 0.2, width: 0.3, height: 0.1, text: "译文")
        let overlay = ReaderPageImageDTO(
            pageIndex: 0, filePath: "/sr.png", isSuperResolved: true, isTranslated: true, translatedBlocks: [block]
        )
        let repaired = ReaderPageImageDTO(
            pageIndex: 0, filePath: "/sr.png", isSuperResolved: true, isTranslated: true,
            translatedBlocks: [block], translatedImagePath: "/sr-translated.png"
        )
        #expect(ReaderPageTranslationMerge.canReuseOnOtherImage(overlay))
        #expect(!ReaderPageTranslationMerge.canReuseOnOtherImage(repaired))

        let merged = ReaderPageTranslationMerge.merged(
            ReaderPageImageDTO(pageIndex: 0, filePath: "/original.jpg"), preserving: overlay
        )
        #expect(merged.filePath == "/original.jpg")
        #expect(!merged.isSuperResolved)
        #expect(merged.translatedBlocks == [block])
    }

    @Test("Continuous translation gives up on pages and stops when nothing can translate")
    func continuousTranslationAttempts() {
        var attempts = ReaderTranslationAttempts()
        #expect(attempts.record(page: 0, translated: false, error: "NO_TEXT") == .proceed)
        #expect(attempts.settledPages == [0])
        // A cancelled page is tried again.
        #expect(attempts.record(page: 1, translated: false, error: "CANCELED") == .proceed)
        #expect(attempts.settledPages == [0])
        #expect(attempts.record(page: 1, translated: false, error: "OCR_NOT_CONFIGURED") == .setupRequired)

        #expect(attempts.record(page: 2, translated: false, error: "OCR_FAILED") == .proceed)
        #expect(attempts.record(page: 3, translated: false, error: "OCR_FAILED") == .proceed)
        #expect(attempts.record(page: 4, translated: true, error: nil) == .proceed)
        #expect(attempts.record(page: 5, translated: false, error: "OCR_FAILED") == .proceed)
        #expect(attempts.record(page: 6, translated: false, error: "OCR_FAILED") == .proceed)
        #expect(attempts.record(page: 7, translated: false, error: "OCR_FAILED") == .repeatedFailure)
        #expect(attempts.settledPages == [0, 2, 3, 5, 6, 7])
    }

    @Test("Continuous resize anchor detects viewport size changes and skips cross-axis compensation")
    func continuousResizeDetectionAndCompensationGuard() {
        #expect(!ReaderContinuousResizeAnchor.sizeChanged(
            from: .zero, to: CGSize(width: 800, height: 600)
        ))
        #expect(!ReaderContinuousResizeAnchor.sizeChanged(
            from: CGSize(width: 800, height: 600), to: CGSize(width: 800.5, height: 600.4)
        ))
        #expect(ReaderContinuousResizeAnchor.sizeChanged(
            from: CGSize(width: 393, height: 852), to: CGSize(width: 852, height: 393)
        ))
        #expect(ReaderContinuousResizeAnchor.sizeChanged(
            from: CGSize(width: 800, height: 600), to: CGSize(width: 1000, height: 600)
        ))

        // Active resize always skips single-item compensation.
        #expect(ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
            isViewportResizing: true,
            previousCrossAxisLength: 800,
            currentCrossAxisLength: 800,
            expectedViewportCrossAxisLength: 800
        ))
        // Cross-axis changed (width grew in vertical mode) -> resize, not image aspect ratio change.
        #expect(ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
            isViewportResizing: false,
            previousCrossAxisLength: 800,
            currentCrossAxisLength: 1000,
            expectedViewportCrossAxisLength: 1000
        ))
        // Stale frame whose width does not yet match viewport width.
        #expect(ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
            isViewportResizing: false,
            previousCrossAxisLength: 800,
            currentCrossAxisLength: 800,
            expectedViewportCrossAxisLength: 1000
        ))
        // Genuine single-item aspect ratio change at constant viewport width still compensates.
        #expect(!ReaderContinuousResizeAnchor.shouldSkipSingleItemCompensation(
            isViewportResizing: false,
            previousCrossAxisLength: 800,
            currentCrossAxisLength: 800,
            expectedViewportCrossAxisLength: 800
        ))
    }

    @Test("Continuous resize anchor preserves relative page position across vertical and horizontal resizes")
    func continuousResizeAnchorRestoresRelativePosition() {
        // Vertical: page 9 scrolled 30% past top (minY = -300, height = 1000).
        let verticalAnchor = ReaderContinuousResizeAnchor.capture(
            pageIndex: 9,
            frame: CGRect(x: 0, y: -300, width: 600, height: 1000),
            viewportLength: 800,
            isVertical: true,
            isAtStart: false,
            isAtEnd: false
        )
        #expect(verticalAnchor.pageIndex == 9)
        #expect(abs((verticalAnchor.leadingFraction ?? -1) - 0.3) < 0.001)

        // After doubling width, page 9 height doubles to 2000; stale offset leaves it at minY = +200.
        // Desired minY = -0.3 * 2000 = -600 -> delta = +800 -> target = 9000 + 800 = 9800.
        let verticalTarget = verticalAnchor.targetOffset(
            currentOffset: 9000,
            contentLength: 30000,
            viewportLength: 800,
            itemFrame: CGRect(x: 0, y: 200, width: 1200, height: 2000),
            isVertical: true
        )
        #expect(verticalTarget == 9800)

        // When already aligned within tolerance, no redundant scroll adjustment is issued.
        #expect(verticalAnchor.targetOffset(
            currentOffset: 9800,
            contentLength: 30000,
            viewportLength: 800,
            itemFrame: CGRect(x: 0, y: -601, width: 1200, height: 2000),
            isVertical: true
        ) == nil)

        // Horizontal LTR: page 4 begins 25% into the viewport (minX = 200 in 800pt wide viewport).
        let horizontalAnchor = ReaderContinuousResizeAnchor.capture(
            pageIndex: 4,
            frame: CGRect(x: 200, y: 0, width: 500, height: 700),
            viewportLength: 800,
            isVertical: false,
            isAtStart: false,
            isAtEnd: false
        )
        #expect(abs((horizontalAnchor.viewportFraction ?? -1) - 0.25) < 0.001)

        // Resized to 1200pt wide: desired minX = 0.25 * 1200 = 300.
        // Item drifted to minX = 100 -> delta = -200 -> target = 2000 - 200 = 1800.
        let horizontalTarget = horizontalAnchor.targetOffset(
            currentOffset: 2000,
            contentLength: 10000,
            viewportLength: 1200,
            itemFrame: CGRect(x: 100, y: 0, width: 650, height: 900),
            isVertical: false
        )
        #expect(horizontalTarget == 1800)

        // Start and end boundaries clamp cleanly even when content fits in the resized viewport.
        let startAnchor = ReaderContinuousResizeAnchor.capture(
            pageIndex: 0, frame: nil, viewportLength: 800, isVertical: true, isAtStart: true, isAtEnd: false
        )
        #expect(startAnchor.targetOffset(
            currentOffset: 120,
            contentLength: 2000,
            viewportLength: 800,
            leadingInset: 50,
            itemFrame: .zero,
            isVertical: true
        ) == -50)

        let endAnchor = ReaderContinuousResizeAnchor.capture(
            pageIndex: 5, frame: nil, viewportLength: 800, isVertical: true, isAtStart: false, isAtEnd: true
        )
        #expect(endAnchor.targetOffset(
            currentOffset: 1000,
            contentLength: 2500,
            viewportLength: 800,
            itemFrame: .zero,
            isVertical: true
        ) == 1700)
        #expect(endAnchor.targetOffset(
            currentOffset: 100,
            contentLength: 600,
            viewportLength: 800,
            itemFrame: .zero,
            isVertical: true
        ) == 0)
    }

    @MainActor
    @Test("Viewport zoom controller clamps offset when window shrinks or rotates")
    func viewportZoomClampsOffsetOnResize() {
        let controller = ReaderViewportZoomController()
        controller.updateViewportSize(CGSize(width: 1000, height: 800))
        controller.scale = 2.0
        controller.offset = CGSize(width: 480, height: 380)

        controller.updateViewportSize(CGSize(width: 400, height: 600))
        #expect(controller.viewportSize == CGSize(width: 400, height: 600))
        #expect(controller.offset == CGSize(width: 200, height: 300))
    }

    @Test("ReaderColorEnhancer parses IAD3DLUT header and preserves color channels")
    func readerColorEnhancerParsesHeaderAndPreservesColors() throws {
        // 1. Test header parsing with known floats.
        let dim = 2
        let basisCount = 3
        let entries = dim * dim * dim
        let floatCount = basisCount * 3 * entries
        let payload = (0..<floatCount).map { Float($0) * 0.01 }

        var headered = Data("IAD3DLUT".utf8)
        for field: UInt32 in [1, UInt32(dim), UInt32(basisCount), 0] {
            var le = field.littleEndian
            withUnsafeBytes(of: &le) { headered.append(contentsOf: $0) }
        }
        payload.withUnsafeBytes { headered.append(contentsOf: $0) }

        let parsedHeadered = ReaderColorEnhancer.parseBasisLuts(
            from: headered,
            expectedDimension: dim,
            expectedBasisCount: basisCount
        )
        #expect(parsedHeadered == payload)

        // Headerless fallback
        let rawOnly = payload.withUnsafeBytes { Data($0) }
        let parsedRaw = ReaderColorEnhancer.parseBasisLuts(
            from: rawOnly,
            expectedDimension: dim,
            expectedBasisCount: basisCount
        )
        #expect(parsedRaw == payload)

        // Bad dimension rejection
        let rejected = ReaderColorEnhancer.parseBasisLuts(
            from: headered,
            expectedDimension: 33,
            expectedBasisCount: basisCount
        )
        #expect(rejected == nil)

        // Non-finite weights rejection
        #expect(ReaderColorEnhancer.buildColorCubeData(
            basisLuts: payload,
            weights: [Double.nan, 0.0, 0.0],
            dimension: dim
        ) == nil)

        // 2. Test enhance() with an IAD3DLUT-headered 33^3 identity LUT on a 5x1 image.
        let fullDim = ReaderColorEnhancer.lutDimension
        let fullEntries = fullDim * fullDim * fullDim
        let lutStride = 3 * fullEntries
        var identityBasis = [Float](repeating: 0, count: basisCount * lutStride)
        let denom = Float(fullDim - 1)
        for b in 0..<fullDim {
            let fb = Float(b) / denom
            let bOffset = b * fullDim * fullDim
            for g in 0..<fullDim {
                let fg = Float(g) / denom
                let gOffset = bOffset + g * fullDim
                for r in 0..<fullDim {
                    let fr = Float(r) / denom
                    let idx = gOffset + r
                    identityBasis[idx] = fr
                    identityBasis[fullEntries + idx] = fg
                    identityBasis[fullEntries * 2 + idx] = fb
                }
            }
        }
        var idFileData = Data("IAD3DLUT".utf8)
        for field: UInt32 in [1, UInt32(fullDim), UInt32(basisCount), 0] {
            var le = field.littleEndian
            withUnsafeBytes(of: &le) { idFileData.append(contentsOf: $0) }
        }
        identityBasis.withUnsafeBytes { idFileData.append(contentsOf: $0) }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("test_identity_\(UUID().uuidString).bin")
        try idFileData.write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        // Create 5x1 sRGB image: black, white, red, green, blue
        let pixels: [UInt8] = [
            0, 0, 0, 255,
            255, 255, 255, 255,
            255, 0, 0, 255,
            0, 255, 0, 255,
            0, 0, 255, 255,
        ]
        let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
        let inputContext = CGContext(
            data: nil,
            width: 5,
            height: 1,
            bitsPerComponent: 8,
            bytesPerRow: 5 * 4,
            space: sRGB,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        inputContext.data!.copyMemory(from: pixels, byteCount: pixels.count)
        let inputImage = inputContext.makeImage()!

        func readPixels(_ image: CGImage) -> [UInt8] {
            var out = [UInt8](repeating: 0, count: 5 * 4)
            let ctx = CGContext(
                data: &out,
                width: 5,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 5 * 4,
                space: sRGB,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )!
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: 5, height: 1))
            return out
        }

        let idPred = Adaptive3DLUTPredictionDTO(
            ready: true,
            weights: [1.0, 0.0, 0.0],
            lutsPath: tempURL.path,
            modelId: "test-identity"
        )
        let idOut = ReaderColorEnhancer.shared.enhance(
            cgImage: inputImage,
            cacheKey: "test-id-\(UUID().uuidString)",
            apply3DLUT: true,
            lutPrediction: idPred,
            applyCoreImageEDR: false
        )
        let idPx = readPixels(idOut)
        // Black stays dark, white stays bright, primaries stay dominant.
        #expect(idPx[0] <= 2 && idPx[1] <= 2 && idPx[2] <= 2)
        #expect(idPx[4] >= 253 && idPx[5] >= 253 && idPx[6] >= 253)
        #expect(idPx[8] >= 250 && idPx[9] <= 5 && idPx[10] <= 5)
        #expect(idPx[12] <= 5 && idPx[13] >= 250 && idPx[14] <= 5)
        #expect(idPx[16] <= 5 && idPx[17] <= 5 && idPx[18] >= 250)

        // 3. If the real downloaded LUT exists on disk, verify no inversion/swap.
        let realPath = "/Users/zhangxuanning/Documents/JHTData/OCRmodel/onnx/image-adaptive-3dlut/image_adaptive_3dlut_luts_srgb.bin"
        if FileManager.default.fileExists(atPath: realPath) {
            let realPred = Adaptive3DLUTPredictionDTO(
                ready: true,
                weights: [1.0, 0.0, 0.0],
                lutsPath: realPath,
                modelId: "image-adaptive-3dlut"
            )
            let realOut = ReaderColorEnhancer.shared.enhance(
                cgImage: inputImage,
                cacheKey: "test-real-\(UUID().uuidString)",
                apply3DLUT: true,
                lutPrediction: realPred,
                applyCoreImageEDR: false
            )
            let rp = readPixels(realOut)
            // Black must stay darker than white; each primary must remain dominant.
            #expect(rp[0] < 40 && rp[1] < 40 && rp[2] < 40)
            #expect(rp[4] > 180 && rp[5] > 180 && rp[6] > 180)
            #expect(rp[8] > rp[9] + 80 && rp[8] > rp[10] + 80)
            #expect(rp[13] > rp[12] + 80 && rp[13] > rp[14] + 80)
            #expect(rp[18] > rp[16] + 80 && rp[18] > rp[17] + 80)
        }
    }
}
