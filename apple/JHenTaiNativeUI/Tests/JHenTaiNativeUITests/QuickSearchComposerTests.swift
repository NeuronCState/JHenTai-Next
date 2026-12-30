import XCTest
@testable import JHenTaiNativeUI

final class QuickSearchComposerTests: XCTestCase {
    func testSuggestionQueryExtractsLastTokenAndIgnoresBlank() {
        XCTAssertNil(SearchTagComposerHelper.suggestionQuery(from: ""))
        XCTAssertNil(SearchTagComposerHelper.suggestionQuery(from: "   \n\t  "))
        XCTAssertEqual(SearchTagComposerHelper.suggestionQuery(from: "chinese"), "chinese")
        XCTAssertEqual(SearchTagComposerHelper.suggestionQuery(from: "touhou   catgirl "), "catgirl")
    }

    func testRemoveLastTokenPreservesEarlierKeywords() {
        XCTAssertEqual(SearchTagComposerHelper.removeLastToken(from: ""), "")
        XCTAssertEqual(SearchTagComposerHelper.removeLastToken(from: "cat"), "")
        XCTAssertEqual(SearchTagComposerHelper.removeLastToken(from: "touhou maid cat"), "touhou maid")
        XCTAssertEqual(SearchTagComposerHelper.removeLastToken(from: "  alpha   beta  "), "alpha")
    }

    func testToggleTagAndExcludePrefix() {
        let chinese = SavedSearchTag(
            namespace: "language",
            key: "chinese",
            translatedNamespace: "语言",
            tagName: "中文"
        )
        let fullColor = SavedSearchTag(
            namespace: "other",
            key: "full color",
            translatedNamespace: "其他",
            tagName: "全彩"
        )

        var tags: [SavedSearchTag] = []
        tags = SearchTagComposerHelper.toggleTag(chinese, in: tags)
        XCTAssertEqual(tags, [chinese])

        tags = SearchTagComposerHelper.toggleTag(fullColor, in: tags)
        XCTAssertEqual(tags, [chinese, fullColor])

        tags = SearchTagComposerHelper.toggleExcludeTag(fullColor, in: tags)
        XCTAssertEqual(tags[1].namespace, "-other")

        tags = SearchTagComposerHelper.toggleExcludeTag(tags[1], in: tags)
        XCTAssertEqual(tags[1].namespace, "other")

        tags = SearchTagComposerHelper.toggleTag(chinese, in: tags)
        XCTAssertEqual(tags, [fullColor])
    }

    func testResolvedNameAndSearchConfigRoundTrip() {
        let chinese = SavedSearchTag(
            namespace: "language",
            key: "chinese",
            translatedNamespace: "语言",
            tagName: "中文"
        )
        let excluded = SavedSearchTag(
            namespace: "-other",
            key: "ai generated",
            translatedNamespace: "其他",
            tagName: "AI生成"
        )

        XCTAssertEqual(
            SearchTagComposerHelper.resolvedName(
                inputName: "  常用筛选  ",
                keyword: "artist",
                tags: [chinese]
            ),
            "常用筛选"
        )
        XCTAssertEqual(
            SearchTagComposerHelper.resolvedName(
                inputName: "",
                keyword: "  touhou ",
                tags: [chinese, excluded]
            ),
            "中文 −AI生成 touhou"
        )

        let config = SearchTagComposerHelper.buildSearchConfig(
            keyword: "  touhou ",
            tags: [chinese, excluded]
        )
        XCTAssertEqual(config["keyword"]?.stringValue, "touhou")

        var filter = SearchFilterState()
        filter.apply(searchConfig: config)
        XCTAssertEqual(filter.tags, [chinese, excluded])
    }
}
