import CoreGraphics
import Foundation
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
}
