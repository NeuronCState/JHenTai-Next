import XCTest
@testable import JHenTaiNativeUI

@MainActor
final class NewFeaturesTests: XCTestCase {
    func testMultiTabSearchLifecycle() {
        let nav = JHenTaiNavigationModel()
        XCTAssertEqual(nav.searchSessions.count, 1)
        let first = nav.searchSession
        first.queryText = "touhou"
        XCTAssertEqual(first.tabTitle, "touhou")

        let second = nav.addSearchTab(activate: true)
        XCTAssertEqual(nav.searchSessions.count, 2)
        XCTAssertEqual(nav.activeSearchSessionID, second.id)
        XCTAssertTrue(nav.searchSession === second)
        XCTAssertNil(second.tabTitle)

        second.fileSearchRedirectURL = "https://e-hentai.org/?f_shash=abc"
        second.fileSearchLabel = "cover.png"
        XCTAssertEqual(second.tabTitle, "cover.png")

        nav.selectSearchTab(first.id)
        XCTAssertTrue(nav.searchSession === first)

        let third = nav.addSearchTab(activate: true)
        XCTAssertEqual(nav.searchSessions.count, 3)

        nav.closeSearchTab(third.id)
        XCTAssertEqual(nav.searchSessions.count, 2)
        XCTAssertEqual(nav.activeSearchSessionID, second.id)

        nav.closeOtherSearchTabs(keeping: first.id)
        XCTAssertEqual(nav.searchSessions.count, 1)
        XCTAssertEqual(nav.activeSearchSessionID, first.id)

        // Closing the last remaining tab replaces it with a fresh session.
        nav.closeSearchTab(first.id)
        XCTAssertEqual(nav.searchSessions.count, 1)
        XCTAssertFalse(nav.searchSession === first)
        XCTAssertEqual(nav.searchSession.queryText, "")
    }

    func testReaderPerformanceGovernorEscalationAndRecovery() {
        let gov = ReaderPerformanceGovernor()
        XCTAssertEqual(gov.tier, .normal)
        XCTAssertEqual(gov.prefetchRadius, 3)
        XCTAssertEqual(gov.maxConcurrentPrefetches, 2)
        XCTAssertEqual(gov.warmPageCount, 3)

        for _ in 0..<ReaderPerformanceGovernor.slowFramesToDegrade {
            gov.recordFrameDuration(ms: 30.0)
        }
        XCTAssertEqual(gov.tier, .degraded)
        XCTAssertEqual(gov.prefetchRadius, 1)
        XCTAssertEqual(gov.maxConcurrentPrefetches, 1)
        XCTAssertEqual(gov.warmPageCount, 1)

        for _ in 0..<ReaderPerformanceGovernor.slowFramesToSevere {
            gov.recordFrameDuration(ms: 35.0)
        }
        XCTAssertEqual(gov.tier, .severe)
        XCTAssertEqual(gov.prefetchRadius, 0)
        XCTAssertEqual(gov.maxConcurrentPrefetches, 1)
        XCTAssertEqual(gov.warmPageCount, 0)

        for _ in 0..<ReaderPerformanceGovernor.smoothFramesToRecover {
            gov.recordFrameDuration(ms: 16.0)
        }
        XCTAssertEqual(gov.tier, .degraded)

        for _ in 0..<ReaderPerformanceGovernor.smoothFramesToRecover {
            gov.recordFrameDuration(ms: 16.0)
        }
        XCTAssertEqual(gov.tier, .normal)
    }

    func testReaderSettingsDTODefaults() throws {
        let json = Data("{}".utf8)
        let dto = try JSONDecoder().decode(ReaderSettingsDTO.self, from: json)
        XCTAssertTrue(dto.enableReaderEngine2)
        XCTAssertFalse(dto.enablePerformanceGovernor)
        XCTAssertTrue(dto.enableProgressiveImagePipeline)
    }

    func testFileSearchAndHHDTODecoding() throws {
        let fileSearchData = Data(#"{"redirectUrl":"https://e-hentai.org/?f_shash=1234"}"#.utf8)
        let fileSearch = try JSONDecoder().decode(FileSearchResponse.self, from: fileSearchData)
        XCTAssertEqual(fileSearch.redirectUrl, "https://e-hentai.org/?f_shash=1234")

        let hhInfoData = Data(#"""
        {
          "archivePageUrl": "https://e-hentai.org/archiver.php?gid=1&token=abc",
          "gpCount": 5000,
          "creditCount": 12000,
          "archives": [
            { "resolutionDesc": "780x", "resolution": "780", "size": "12 MB", "cost": "Free" },
            { "resolutionDesc": "Original", "resolution": null, "size": "120 MB", "cost": "N/A" }
          ]
        }
        """#.utf8)
        let hhInfo = try JSONDecoder().decode(GalleryHHInfoDTO.self, from: hhInfoData)
        XCTAssertEqual(hhInfo.gpCount, 5000)
        XCTAssertEqual(hhInfo.creditCount, 12000)
        XCTAssertEqual(hhInfo.archives.count, 2)
        XCTAssertEqual(hhInfo.archives[0].resolution, "780")
        XCTAssertNil(hhInfo.archives[1].resolution)

        let hhResultData = Data(#"{"ok":true,"message":"Queued on H@H"}"#.utf8)
        let hhResult = try JSONDecoder().decode(HHDownloadResultDTO.self, from: hhResultData)
        XCTAssertTrue(hhResult.ok)
        XCTAssertEqual(hhResult.message, "Queued on H@H")
    }

    func testListFilterResponseAndScopeActiveFilters() throws {
        let json = Data(#"""
        {
          "source": "watched",
          "searchConfig": {
            "minimumRating": 3,
            "includeDoujinshi": false
          }
        }
        """#.utf8)
        let res = try JSONDecoder().decode(ListFilterResponse.self, from: json)
        XCTAssertEqual(res.source, "watched")
        XCTAssertEqual(res.searchConfig["minimumRating"]?.intValue, 3)

        var filter = SearchFilterState()
        XCTAssertFalse(filter.hasActiveFilters(forScope: "watched"))
        filter.searchType = "watched"
        XCTAssertFalse(filter.hasActiveFilters(forScope: "watched"))
        filter.minimumRating = 3
        XCTAssertTrue(filter.hasActiveFilters(forScope: "watched"))
        filter.reset()
        filter.searchFavoriteCategoryIndex = 2
        XCTAssertFalse(filter.hasActiveFilters(forScope: "gallery"))
        XCTAssertTrue(filter.hasActiveFilters(forScope: "favorite"))
    }

    func testTorrentAndAria2DTODecoding() throws {
        let torrentsJSON = Data(#"""
        {
          "aria2Available": true,
          "torrents": [
            {
              "title": "Sample [C105]",
              "postTime": "2026-12-01 12:00",
              "size": "120.5 MiB",
              "seeds": 12,
              "peers": 3,
              "downloads": 45,
              "uploader": "Alice",
              "torrentUrl": "https://exhentai.org/torrent/123/abc.torrent",
              "magnetUrl": "magnet:?xt=urn:btih:0123456789abcdef",
              "outdated": false
            }
          ]
        }
        """#.utf8)
        let res = try JSONDecoder().decode(GalleryTorrentsResponse.self, from: torrentsJSON)
        XCTAssertTrue(res.aria2Available)
        XCTAssertEqual(res.torrents.count, 1)
        XCTAssertEqual(res.torrents[0].normalizedTorrentUrl, "https://ehtracker.org/get/123/abc.torrent")

        let fileJSON = Data(#"{"ok":true,"filePath":"/tmp/torrents/sample.torrent"}"#.utf8)
        let fileRes = try JSONDecoder().decode(TorrentFileDownloadResponse.self, from: fileJSON)
        XCTAssertTrue(fileRes.ok)
        XCTAssertEqual(fileRes.filePath, "/tmp/torrents/sample.torrent")

        let taskJSON = Data(#"""
        {
          "gid": "2089b05ecca3d829",
          "title": "Sample [C105]",
          "status": "active",
          "completedBytes": 250,
          "totalBytes": 1000,
          "downloadSpeed": 50,
          "saveDir": "/tmp/torrents/sample",
          "files": ["/tmp/torrents/sample/01.zip"]
        }
        """#.utf8)
        let task = try JSONDecoder().decode(Aria2TorrentTaskDTO.self, from: taskJSON)
        XCTAssertEqual(task.progress, 0.25, accuracy: 0.0001)
        XCTAssertNil(task.errorMessage)
    }
}
