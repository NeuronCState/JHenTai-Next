import CoreGraphics
import Foundation
import Testing
@testable import JHenTaiNativeUI

struct MacInteractionTests {
    private func swipe(
        _ paging: inout ReaderScrollPaging,
        dx: CGFloat = 0,
        dy: CGFloat = 0,
        at start: TimeInterval,
        isRTL: Bool = false
    ) -> [Int] {
        var steps: [Int] = []
        for index in 0..<10 {
            if let step = paging.step(
                delta: CGSize(width: dx, height: dy),
                phase: index == 0 ? .began : .changed,
                isPrecise: true,
                time: start + Double(index) * 0.01,
                isRTL: isRTL
            ) { steps.append(step) }
        }
        _ = paging.step(delta: .zero, phase: .ended, isPrecise: true, time: start + 0.11, isRTL: isRTL)
        for index in 0..<10 {
            if let step = paging.step(
                delta: CGSize(width: dx, height: dy),
                phase: .momentum,
                isPrecise: true,
                time: start + 0.12 + Double(index) * 0.01,
                isRTL: isRTL
            ) { steps.append(step) }
        }
        return steps
    }

    @Test("A long trackpad swipe with momentum turns exactly one page")
    func swipeTurnsOnePage() {
        var paging = ReaderScrollPaging()
        #expect(swipe(&paging, dx: -30, at: 0) == [1])
        #expect(swipe(&paging, dx: 30, at: 0.5) == [-1])
        #expect(swipe(&paging, dy: -30, at: 1) == [1])
        #expect(swipe(&paging, dy: 30, at: 1.5) == [-1])
    }

    @Test("Right-to-left reading flips horizontal swipes only")
    func rightToLeft() {
        var paging = ReaderScrollPaging()
        #expect(swipe(&paging, dx: -30, at: 0, isRTL: true) == [-1])
        #expect(swipe(&paging, dy: -30, at: 1, isRTL: true) == [1])
    }

    @Test("A small trackpad movement does not turn the page")
    func smallMovement() {
        var paging = ReaderScrollPaging()
        #expect(swipe(&paging, dx: -1, at: 0).isEmpty)
    }

    @Test("Wheel notches turn one page each, limited by time")
    func wheel() {
        var paging = ReaderScrollPaging()
        func notch(_ time: TimeInterval, _ dy: CGFloat) -> Int? {
            paging.step(
                delta: CGSize(width: 0, height: dy), phase: .unphased,
                isPrecise: false, time: time, isRTL: false
            )
        }
        #expect(notch(0, -1) == 1)
        #expect(notch(0.05, -1) == nil)
        #expect(notch(0.4, -1) == 1)
        #expect(notch(1, 1) == -1)
    }

    @MainActor
    @Test("Kept list pages expire and belong to one site and account")
    func listSnapshots() {
        let nav = JHenTaiNavigationModel()
        let now = Date()
        nav.saveListSnapshot(
            GalleryListSnapshot(
                context: "EH", filterKey: "f", taskID: "f-0", galleries: [], nextGid: "9",
                pageIndex: 2, hasMore: true, ranklist: .allTime, favCat: nil,
                scrollOffset: 800, savedAt: now
            ),
            for: .popular
        )
        #expect(nav.listSnapshot(for: .popular, context: "EH", now: now)?.pageIndex == 2)
        #expect(nav.listSnapshot(for: .popular, context: "EX", now: now) == nil)
        #expect(nav.listSnapshot(for: .gallery, context: "EH", now: now) == nil)
        let later = now.addingTimeInterval(JHenTaiNavigationModel.listSnapshotLifetime + 1)
        #expect(nav.listSnapshot(for: .popular, context: "EH", now: later) == nil)
        nav.clearListSnapshots()
        #expect(nav.listSnapshot(for: .popular, context: "EH", now: now) == nil)
    }

    @Test("Saved thumbnails survive a moved app container")
    func thumbnailIdentity() {
        let old = NativeImageLoader.withoutContainerPath("/data/A/Documents/x.jpg|/data/A/Documents/x.jpg|1", home: "/data/A")
        let new = NativeImageLoader.withoutContainerPath("/data/B/Documents/x.jpg|/data/B/Documents/x.jpg|1", home: "/data/B")
        #expect(old == new)
    }

    @Test("Verifying counts as an active model download")
    func verifyingProgress() throws {
        let json = Data(#"{"id":"m","area":"ocr","progress":0.99,"status":"verifying","error":null}"#.utf8)
        let event = try JSONDecoder().decode(AIModelProgressEvent.self, from: json)
        #expect(event.isActive)
    }
}
