import XCTest
import CoreGraphics
@testable import JHenTaiNativeUI

final class LiveTextOCRTests: XCTestCase {
    func testFiltersGiantUnboxedLatinSFX() {
        let pageSize = CGSize(width: 1280, height: 720)
        // Exact geometry observed on "RUMBLE..." (misread by Vision as "FUMBLE...")
        XCTAssertTrue(LiveTextOCR.isGiantHandDrawnSFX(
            "FUMBLE...",
            rect: CGRect(x: 5, y: 492, width: 503, height: 209),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 24,
            isUnboxed: true
        ))
        XCTAssertTrue(LiveTextOCR.isGiantHandDrawnSFX(
            "BOOM!",
            rect: CGRect(x: 100, y: 100, width: 220, height: 110),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 26,
            isUnboxed: true
        ))
        // Still filters huge SFX even when it is the only line on the page
        XCTAssertTrue(LiveTextOCR.isGiantHandDrawnSFX(
            "RUMBLE...",
            rect: CGRect(x: 5, y: 492, width: 503, height: 209),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 0,
            isUnboxed: true
        ))
    }

    func testKeepsDialogueAndBoxedShoutedText() {
        let pageSize = CGSize(width: 1280, height: 720)
        // Normal dialogue line inside a translucent bubble (no container)
        XCTAssertFalse(LiveTextOCR.isGiantHandDrawnSFX(
            "Hey little guys!",
            rect: CGRect(x: 582, y: 570, width: 146, height: 24),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 24,
            isUnboxed: true
        ))
        // Normal-sized shouted ALL-CAPS word
        XCTAssertFalse(LiveTextOCR.isGiantHandDrawnSFX(
            "WHAT?!",
            rect: CGRect(x: 400, y: 200, width: 95, height: 28),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 24,
            isUnboxed: true
        ))
        // Boxed giant shouted word inside an enclosed speech bubble must be kept
        XCTAssertFalse(LiveTextOCR.isGiantHandDrawnSFX(
            "STOP!!",
            rect: CGRect(x: 100, y: 100, width: 320, height: 180),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 24,
            isUnboxed: false
        ))
        // Multi-word title text must be kept
        XCTAssertFalse(LiveTextOCR.isGiantHandDrawnSFX(
            "THE GIANT GIRL",
            rect: CGRect(x: 100, y: 100, width: 600, height: 150),
            isJapanese: false,
            imageSize: pageSize,
            medianLineHeight: 24,
            isUnboxed: true
        ))
    }

    func testJapaneseGiantSFXBehaviorUnchanged() {
        XCTAssertTrue(LiveTextOCR.isGiantHandDrawnSFX(
            "ドドドドド",
            rect: CGRect(x: 0, y: 0, width: 300, height: 200),
            isJapanese: true
        ))
        XCTAssertFalse(LiveTextOCR.isGiantHandDrawnSFX(
            "ありがとう",
            rect: CGRect(x: 0, y: 0, width: 300, height: 200),
            isJapanese: true
        ))
    }
}
