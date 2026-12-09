import Foundation

/// Supported built-in fallback language families for `JHenTaiNativeUI`.
public enum JHLanguage: String, Sendable, Equatable {
    case zhHans
    case zhHant
    case en

    /// Resolves language from Dart's `bootstrap.locale` (e.g. `"zh_CN"`, `"zh_TW"`, `"en_US"`)
    /// with fallback to `Locale.current`.
    public static func resolve(from localeIdentifier: String?) -> JHLanguage {
        let raw = (localeIdentifier?.isEmpty == false ? localeIdentifier! : Locale.current.identifier)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
        if raw.hasPrefix("zh") {
            if raw.contains("hant") || raw.contains("tw") || raw.contains("hk") || raw.contains("mo") {
                return .zhHant
            }
            return .zhHans
        }
        return .en
    }
}

/// Centralized localization helper backed by Dart's `app.getLocalizedStrings` dictionary
/// plus complete built-in `zh-Hans`, `zh-Hant`, and `en` tables for zero untranslated UI.
public struct JHL10n: Sendable, Equatable {
    public let language: JHLanguage
    public let overrides: [String: String]

    public init(locale: String? = nil, overrides: [String: String] = [:]) {
        self.language = JHLanguage.resolve(from: locale)
        self.overrides = overrides
    }

    public func t(_ key: String) -> String {
        if let dartValue = overrides[key], !dartValue.isEmpty {
            return dartValue
        }
        if let entry = Self.table[key] {
            switch language {
            case .zhHans: return entry.zhHans
            case .zhHant: return entry.zhHant
            case .en: return entry.en
            }
        }
        return key
    }

    public func lanDownloadSent(to name: String) -> String {
        t("lanDownloadSent").replacingOccurrences(of: "{name}", with: name)
    }

    public func lanCacheMoved(_ count: Int) -> String {
        t("lanCacheMoved").replacingOccurrences(of: "{count}", with: String(count))
    }

    public func pageLabel(_ zeroBasedIndex: Int) -> String {
        t("bookmarkPage").replacingOccurrences(of: "{page}", with: String(zeroBasedIndex + 1))
    }

    public func bookBookmarks(_ count: Int) -> String {
        t("bookBookmarks").replacingOccurrences(of: "{count}", with: String(count))
    }

    /// Formats a dynamic setting key (from `settings.getDetailedSection` / `ai.getStatus`),
    /// preferring localized translations before falling back to humanized text.
    public func settingKey(_ key: String) -> String {
        let direct = t(key)
        if direct != key {
            return direct
        }
        var out = ""
        for (i, ch) in key.enumerated() {
            if i == 0 {
                out.append(ch.uppercased())
            } else if ch.isUppercase {
                out.append(" ")
                out.append(ch)
            } else {
                out.append(ch)
            }
        }
        return out
    }

    public func destinationTitle(_ destination: JHenTaiDestination) -> String {
        switch destination {
        case .home: return t("home")
        case .popular: return t("popular")
        case .ranklist: return t("ranklist")
        case .watched: return t("watched")
        case .favorite: return t("favorite")
        case .history: return t("history")
        case .search: return t("search")
        case .downloads: return t("download")
        case .settings: return t("setting")
        }
    }

    public func sourceTitle(_ source: GallerySource) -> String {
        switch source {
        case .gallery: return t("home")
        case .popular: return t("popular")
        case .ranklist: return t("ranklist")
        case .watched: return t("watched")
        case .favorite: return t("favorite")
        case .history: return t("history")
        case .search: return t("search")
        }
    }

    public func ranklistTitle(_ type: RanklistType) -> String {
        switch type {
        case .allTime: return t("ranklistAllTime")
        case .year: return t("ranklistYear")
        case .month: return t("ranklistMonth")
        case .yesterday: return t("ranklistYesterday")
        }
    }

    public func readerModeTitle(_ mode: ReaderMode) -> String {
        switch mode {
        case .horizontalLTR: return t("modeHorizontalLTR")
        case .horizontalRTL: return t("modeHorizontalRTL")
        case .horizontalContinuousLTR: return t("left2rightList")
        case .horizontalContinuousRTL: return t("right2leftList")
        case .vertical: return t("modeVertical")
        case .doublePageLTR: return t("modeDoubleLTR")
        case .doublePageRTL: return t("modeDoubleRTL")
        }
    }

    private struct Entry: Sendable {
        let zhHans: String
        let zhHant: String
        let en: String
    }

    private static let table: [String: Entry] = [
        "bookmarks": Entry(zhHans: "书签", zhHant: "書籤", en: "Bookmarks"),
        "bookBookmarks": Entry(zhHans: "本书书签 ({count})", zhHant: "本書書籤 ({count})", en: "Book bookmarks ({count})"),
        "bookmarkPage": Entry(zhHans: "第 {page} 页", zhHant: "第 {page} 頁", en: "Page {page}"),
        "bookmarkCount": Entry(zhHans: "{count} 个书签", zhHant: "{count} 個書籤", en: "{count} bookmarks"),
        "noBookmarks": Entry(zhHans: "暂无书签", zhHant: "尚無書籤", en: "No bookmarks yet"),
        "bookmarkUnavailable": Entry(zhHans: "找不到画廊来源", zhHant: "找不到畫廊來源", en: "Gallery source unavailable"),
        "localDeviceGalleries": Entry(zhHans: "本机画廊", zhHant: "本機畫廊", en: "On this device"),
        "lanNoSharedGalleries": Entry(zhHans: "可信设备暂无共享画廊", zhHant: "可信裝置尚無共享畫廊", en: "No galleries are shared by trusted devices."),
        "lanSharedGalleries": Entry(zhHans: "局域网共享", zhHant: "區域網路共享", en: "LAN shared galleries"),
        "lanNoConnectedPeers": Entry(zhHans: "局域网共享已开启，暂无已连接的可信设备", zhHant: "區域網路共享已開啟，尚無已連線的可信裝置", en: "LAN sharing is on. No trusted devices are connected."),
        "thumbnailLoadFailed": Entry(zhHans: "缩略图加载失败", zhHant: "縮圖載入失敗", en: "Unable to load thumbnails"),
        // Navigation & Tabs
        "mainSite": Entry(zhHans: "主站", zhHant: "主站", en: "Main Site"),
        "home": Entry(zhHans: "主页", zhHant: "主頁", en: "Home"),
        "popular": Entry(zhHans: "热门", zhHant: "熱門", en: "Popular"),
        "ranklist": Entry(zhHans: "排行榜", zhHant: "排行榜", en: "Ranklist"),
        "watched": Entry(zhHans: "关注", zhHant: "關注", en: "Watched"),
        "favorite": Entry(zhHans: "收藏", zhHant: "收藏", en: "Favorite"),
        "history": Entry(zhHans: "历史", zhHant: "歷史", en: "History"),
        "search": Entry(zhHans: "搜索", zhHant: "搜尋", en: "Search"),
        "download": Entry(zhHans: "下载", zhHant: "下載", en: "Downloads"),
        "setting": Entry(zhHans: "设置", zhHant: "設定", en: "Settings"),
        "browse": Entry(zhHans: "浏览", zhHant: "瀏覽", en: "Browse"),
        "library": Entry(zhHans: "个人", zhHant: "個人", en: "Library"),
        "shortcuts": Entry(zhHans: "快捷", zhHant: "快捷", en: "Shortcuts"),
        "channels": Entry(zhHans: "频道", zhHant: "頻道", en: "Channels"),
        "quickSearch": Entry(zhHans: "快速搜索", zhHant: "快速搜尋", en: "Quick Search"),
        "searchPlaceholder": Entry(zhHans: "搜索…", zhHant: "搜尋…", en: "Search…"),
        "startingEngine": Entry(zhHans: "正在启动引擎…", zhHant: "正在啟動引擎…", en: "Starting engine…"),
        "requiresOS26": Entry(zhHans: "Apple 原生 Liquid Glass 界面需要 iOS 26 / macOS 26 或更高版本。", zhHant: "Apple 原生 Liquid Glass 介面需要 iOS 26 / macOS 26 或更高版本。", en: "Native Apple Liquid Glass UI requires iOS 26 / macOS 26 or later."),

        // Ranklist
        "ranklistAllTime": Entry(zhHans: "总榜", zhHant: "總榜", en: "All-Time"),
        "ranklistYear": Entry(zhHans: "年榜", zhHant: "年榜", en: "Past Year"),
        "ranklistMonth": Entry(zhHans: "月榜", zhHant: "月榜", en: "Past Month"),
        "ranklistYesterday": Entry(zhHans: "日榜", zhHant: "日榜", en: "Yesterday"),

        // Common Actions & States
        "done": Entry(zhHans: "完成", zhHant: "完成", en: "Done"),
        "cancel": Entry(zhHans: "取消", zhHant: "取消", en: "Cancel"),
        "close": Entry(zhHans: "关闭", zhHant: "關閉", en: "Close"),
        "retry": Entry(zhHans: "重试", zhHant: "重試", en: "Retry"),
        "refresh": Entry(zhHans: "刷新", zhHant: "重新整理", en: "Refresh"),
        "save": Entry(zhHans: "保存", zhHant: "儲存", en: "Save"),
        "add": Entry(zhHans: "添加", zhHant: "新增", en: "Add"),
        "delete": Entry(zhHans: "删除", zhHant: "刪除", en: "Delete"),
        "remove": Entry(zhHans: "移除", zhHant: "移除", en: "Remove"),
        "open": Entry(zhHans: "打开", zhHant: "開啟", en: "Open"),
        "back": Entry(zhHans: "返回", zhHant: "返回", en: "Back"),
        "yes": Entry(zhHans: "是", zhHant: "是", en: "Yes"),
        "no": Entry(zhHans: "否", zhHant: "否", en: "No"),
        "all": Entry(zhHans: "全部", zhHant: "全部", en: "All"),
        "status": Entry(zhHans: "状态", zhHant: "狀態", en: "Status"),
        "configured": Entry(zhHans: "已配置", zhHant: "已配置", en: "Configured"),
        "managedByEngine": Entry(zhHans: "由引擎自动管理。", zhHant: "由引擎自動管理。", en: "Managed by engine."),
        "layout": Entry(zhHans: "布局", zhHant: "佈局", en: "Layout"),
        "gridView": Entry(zhHans: "网格视图", zhHant: "網格視圖", en: "Grid View"),
        "listView": Entry(zhHans: "列表视图", zhHant: "列表視圖", en: "List View"),
        "loading": Entry(zhHans: "加载中…", zhHant: "載入中…", en: "Loading…"),
        "unableToLoad": Entry(zhHans: "加载失败", zhHant: "載入失敗", en: "Unable to Load"),
        "noGalleries": Entry(zhHans: "暂无画廊", zhHant: "暫無畫廊", en: "No Galleries"),
        "pullToRefresh": Entry(zhHans: "下拉刷新或调整筛选条件", zhHant: "下拉重新整理或調整篩選條件", en: "Pull to refresh or adjust your filters."),
        "itemsUnit": Entry(zhHans: "项", zhHant: "項", en: "items"),

        // Search
        "searchPrompt": Entry(zhHans: "输入关键词或标签", zhHant: "輸入關鍵詞或標籤", en: "Keywords or tag:value"),
        "searching": Entry(zhHans: "正在搜索…", zhHant: "正在搜尋…", en: "Searching…"),
        "tagSuggestions": Entry(zhHans: "标签建议", zhHant: "標籤建議", en: "Tag Suggestions"),
        "recentSearches": Entry(zhHans: "最近搜索", zhHant: "最近搜尋", en: "Recent Searches"),
        "searchGalleries": Entry(zhHans: "搜索画廊", zhHant: "搜尋畫廊", en: "Search Galleries"),
        "searchHint": Entry(zhHans: "输入关键词、标签或选择快速搜索", zhHant: "輸入關鍵詞、標籤或選擇快速搜尋", en: "Enter keywords, tags, or pick a saved Quick Search."),
        "noQuickSearches": Entry(zhHans: "暂无快速搜索", zhHant: "暫無快速搜尋", en: "No Quick Searches"),
        "openDetectedGallery": Entry(zhHans: "打开该画廊", zhHant: "開啟該畫廊", en: "Open Gallery Link"),
        "detectedGalleryUrlHint": Entry(zhHans: "检测到画廊链接，轻点直接打开", zhHant: "偵測到畫廊連結，輕點直接開啟", en: "Gallery link detected — tap to open directly"),
        "clear": Entry(zhHans: "清空", zhHant: "清空", en: "Clear"),
        "saveQuickSearch": Entry(zhHans: "存为快速搜索", zhHant: "存為快速搜尋", en: "Save as Quick Search"),
        "quickSearchName": Entry(zhHans: "快速搜索名称", zhHant: "快速搜尋名稱", en: "Quick Search Name"),
        "searchFilters": Entry(zhHans: "搜索筛选", zhHant: "搜尋篩選", en: "Search Filters"),
        "searchScope": Entry(zhHans: "搜索范围", zhHant: "搜尋範圍", en: "Search Scope"),
        "categories": Entry(zhHans: "分类筛选", zhHant: "分類篩選", en: "Categories"),
        "minimumRating": Entry(zhHans: "最低评分", zhHant: "最低評分", en: "Minimum Rating"),
        "noLimit": Entry(zhHans: "不限", zhHant: "不限", en: "Any"),
        "pageCountRange": Entry(zhHans: "页数范围", zhHant: "頁數範圍", en: "Page Count Range"),
        "minPages": Entry(zhHans: "最少页数", zhHant: "最少頁數", en: "Min Pages"),
        "maxPages": Entry(zhHans: "最多页数", zhHant: "最多頁數", en: "Max Pages"),
        "resetFilters": Entry(zhHans: "重置筛选", zhHant: "重設篩選", en: "Reset Filters"),
        "applyFilters": Entry(zhHans: "应用筛选", zhHant: "套用篩選", en: "Apply"),
        "totalResults": Entry(zhHans: "共找到结果", zhHant: "共找到結果", en: "Total Results"),
        "savedTags": Entry(zhHans: "常用标签", zhHant: "常用標籤", en: "Saved Tags"),
        "selectedTags": Entry(zhHans: "已选标签", zhHant: "已選標籤", en: "Selected Tags"),
        "searchWithTags": Entry(zhHans: "搜索标签", zhHant: "搜尋標籤", en: "Search Tags"),
        "tagsUnit": Entry(zhHans: "个标签", zhHant: "個標籤", en: "tags"),
        "saveTag": Entry(zhHans: "收藏标签", zhHant: "收藏標籤", en: "Save Tag"),
        "removeSavedTag": Entry(zhHans: "移除常用标签", zhHant: "移除常用標籤", en: "Remove Saved Tag"),
        "accentColor": Entry(zhHans: "主题色", zhHant: "主題色", en: "Accent Color"),
        "colorSystem": Entry(zhHans: "系统蓝", zhHant: "系統藍", en: "System Blue"),
        "colorIndigo": Entry(zhHans: "靛蓝", zhHant: "靛藍", en: "Indigo"),
        "colorPurple": Entry(zhHans: "紫色", zhHant: "紫色", en: "Purple"),
        "colorPink": Entry(zhHans: "樱粉", zhHant: "櫻粉", en: "Pink"),
        "colorOrange": Entry(zhHans: "橙色", zhHant: "橙色", en: "Orange"),
        "colorGreen": Entry(zhHans: "翠绿", zhHant: "翠綠", en: "Green"),
        "colorMono": Entry(zhHans: "极简黑白", zhHant: "極簡黑白", en: "Monochrome"),

        // Gallery Detail
        "read": Entry(zhHans: "阅读", zhHant: "閱讀", en: "Read"),
        "favorited": Entry(zhHans: "已收藏", zhHant: "已收藏", en: "Favorited"),
        "comments": Entry(zhHans: "评论", zhHant: "評論", en: "Comments"),
        "tags": Entry(zhHans: "标签", zhHant: "標籤", en: "Tags"),
        "thumbnails": Entry(zhHans: "缩略图", zhHant: "縮圖", en: "Thumbnails"),
        "loadMoreThumbnails": Entry(zhHans: "加载更多缩略图", zhHant: "載入更多縮圖", en: "Load More Thumbnails"),
        "loadingDetails": Entry(zhHans: "正在加载画廊详情…", zhHant: "正在載入畫廊詳情…", en: "Loading gallery details…"),
        "rateGallery": Entry(zhHans: "评分", zhHant: "評分", en: "Rate Gallery"),
        "submitRating": Entry(zhHans: "提交评分", zhHant: "提交評分", en: "Submit Rating"),
        "chooseFavoriteCategory": Entry(zhHans: "选择收藏夹", zhHant: "選擇收藏夾", en: "Choose Favorite Category"),
        "favoriteSlot": Entry(zhHans: "收藏夹", zhHant: "收藏夾", en: "Favorite"),
        "removeFromFavorites": Entry(zhHans: "取消收藏", zhHant: "取消收藏", en: "Remove from Favorites"),
        "downloadGallery": Entry(zhHans: "下载画廊", zhHant: "下載畫廊", en: "Download Gallery"),
        "downloadOriginalImages": Entry(zhHans: "下载原图", zhHant: "下載原圖", en: "Download Original Images"),
        "downloadArchiveOriginal": Entry(zhHans: "下载归档（原图）", zhHant: "下載歸檔（原圖）", en: "Download Archive (Original)"),
        "downloadArchiveResample": Entry(zhHans: "下载归档（重采样）", zhHant: "下載歸檔（重採樣）", en: "Download Archive (Resample)"),
        "writeComment": Entry(zhHans: "写一条评论…", zhHant: "寫一條評論…", en: "Write a comment…"),
        "noComments": Entry(zhHans: "暂无评论", zhHant: "暫無評論", en: "No Comments"),
        "noCommentsHint": Entry(zhHans: "来发表第一条评论吧。", zhHant: "來發表第一條評論吧。", en: "Be the first to share a comment."),
        "anonymous": Entry(zhHans: "匿名用户", zhHant: "匿名用戶", en: "Anonymous"),
        "loadingComments": Entry(zhHans: "正在加载评论…", zhHant: "正在載入評論…", en: "Loading comments…"),

        // Downloads
        "galleries": Entry(zhHans: "画廊", zhHant: "畫廊", en: "Galleries"),
        "archives": Entry(zhHans: "归档", zhHant: "歸檔", en: "Archives"),
        "local": Entry(zhHans: "本地", zhHant: "本地", en: "Local"),
        "allGroups": Entry(zhHans: "全部分组", zhHant: "全部分組", en: "All Groups"),
        "filter": Entry(zhHans: "筛选", zhHant: "篩選", en: "Filter"),
        "group": Entry(zhHans: "分组", zhHant: "分組", en: "Group"),
        "existingGroups": Entry(zhHans: "已有分组", zhHant: "已有分組", en: "Existing Groups"),
        "newGroup": Entry(zhHans: "新建分组", zhHant: "新增分組", en: "New Group"),
        "groupName": Entry(zhHans: "分组名称", zhHant: "分組名稱", en: "Group name"),
        "searchDownloads": Entry(zhHans: "搜索下载", zhHant: "搜尋下載", en: "Search Downloads"),
        "searchDownloadsHint": Entry(zhHans: "按标题、分组或路径筛选本地与已下载内容。", zhHant: "按標題、分組或路徑篩選本地與已下載內容。", en: "Filter downloaded galleries, archives, and local folders."),
        "searchDownloadsPrompt": Entry(zhHans: "标题、分组或路径", zhHant: "標題、分組或路徑", en: "Title, group, or path"),
        "kind": Entry(zhHans: "类型", zhHant: "類型", en: "Kind"),
        "noDownloadedGalleries": Entry(zhHans: "暂无已下载画廊", zhHant: "暫無已下載畫廊", en: "No Downloaded Galleries"),
        "noDownloadedGalleriesHint": Entry(zhHans: "下载后的画廊会显示在这里。", zhHant: "下載後的畫廊會顯示在這裡。", en: "Downloaded galleries will appear here."),
        "noDownloadedArchives": Entry(zhHans: "暂无已下载归档", zhHant: "暫無已下載歸檔", en: "No Downloaded Archives"),
        "noDownloadedArchivesHint": Entry(zhHans: "下载后的归档会显示在这里。", zhHant: "下載後的歸檔會顯示在這裡。", en: "Downloaded gallery archives will appear here."),
        "noLocalGalleries": Entry(zhHans: "暂无本地画廊", zhHant: "暫無本地畫廊", en: "No Local Galleries"),
        "noLocalGalleriesHint": Entry(zhHans: "导入的本地文件夹会显示在这里。", zhHant: "匯入的本地資料夾會顯示在這裡。", en: "Imported local folders appear here."),
        "pause": Entry(zhHans: "暂停", zhHant: "暫停", en: "Pause"),
        "resume": Entry(zhHans: "继续", zhHant: "繼續", en: "Resume"),
        "reDownload": Entry(zhHans: "重新下载", zhHant: "重新下載", en: "Re-Download"),
        "moveToGroup": Entry(zhHans: "移至分组", zhHant: "移至分組", en: "Move to Group"),
        "readNow": Entry(zhHans: "立即阅读", zhHant: "立即閱讀", en: "Read Now"),
        "readArchive": Entry(zhHans: "阅读归档", zhHant: "閱讀歸檔", en: "Read Archive"),
        "deleteArchive": Entry(zhHans: "删除归档", zhHant: "刪除歸檔", en: "Delete Archive"),
        "galleryDetails": Entry(zhHans: "画廊详情", zhHant: "畫廊詳情", en: "Gallery Details"),
        "pagesUnit": Entry(zhHans: "页", zhHant: "頁", en: "pages"),

        // Reader
        "pagePrefix": Entry(zhHans: "第", zhHant: "第", en: "Page"),
        "retryPage": Entry(zhHans: "重试加载第", zhHant: "重試載入第", en: "Retry Page"),
        "opening": Entry(zhHans: "正在打开", zhHant: "正在開啟", en: "Opening"),
        "superResolution": Entry(zhHans: "超分辨率", zhHant: "超解析度", en: "Super-Resolution"),
        "aiImageTranslation": Entry(zhHans: "AI 图片翻译", zhHant: "AI 圖片翻譯", en: "AI Image Translation"),
        "aiTranslationSettings": Entry(zhHans: "AI 翻译设置…", zhHant: "AI 翻譯設定…", en: "AI Translation Settings…"),
        "liveTextOCR": Entry(zhHans: "实况文本 OCR", zhHant: "原況文字 OCR", en: "LiveText OCR"),
        "noTextRecognized": Entry(zhHans: "（当前页面未识别到文字）", zhHant: "（目前頁面未識別到文字）", en: "(No text recognized on this page)"),
        "toggleFullScreen": Entry(zhHans: "切换全屏", zhHant: "切換全螢幕", en: "Toggle Full Screen"),
        "readingMode": Entry(zhHans: "阅读模式", zhHant: "閱讀模式", en: "Reading Mode"),
        "modeHorizontalLTR": Entry(zhHans: "从左到右", zhHant: "由左至右", en: "Left to Right"),
        "modeHorizontalRTL": Entry(zhHans: "从右到左（漫画）", zhHant: "由右至左（漫畫）", en: "Right to Left (Manga)"),
        "modeVertical": Entry(zhHans: "垂直连续滚动", zhHant: "垂直連續捲動", en: "Vertical Continuous"),
        "modeDoubleLTR": Entry(zhHans: "双页（从左到右）", zhHant: "雙頁（由左至右）", en: "Double Page (LTR)"),
        "modeDoubleRTL": Entry(zhHans: "双页（从右到左）", zhHant: "雙頁（由右至左）", en: "Double Page (RTL)"),
        "smartAutoSpread": Entry(zhHans: "智能双页（Duo / 宽屏）", zhHant: "智慧雙頁（Duo / 寬螢幕）", en: "Smart Auto-Spread (Duo / Wide)"),
        "displayFirstPageAlone": Entry(zhHans: "首页单独显示", zhHant: "首頁單獨顯示", en: "Display First Page Alone"),
        "autoTurnPages": Entry(zhHans: "自动翻页", zhHant: "自動翻頁", en: "Auto-Turn Pages"),
        "keepScreenAwake": Entry(zhHans: "保持屏幕常亮", zhHant: "保持螢幕恆亮", en: "Keep Screen Awake"),
        "doubleTapZoom": Entry(zhHans: "双击缩放", zhHant: "雙擊縮放", en: "Double-Tap Zoom"),
        "volumeButtonPaging": Entry(zhHans: "音量键翻页", zhHant: "音量鍵翻頁", en: "Volume Button Paging"),

        // Account & Profile Sheet
        "signIn": Entry(zhHans: "登录", zhHant: "登入", en: "Sign In"),
        "signInTitle": Entry(zhHans: "登录 JHenTai-Next", zhHant: "登入 JHenTai-Next", en: "Sign In to JHenTai-Next"),
        "signInHint": Entry(zhHans: "通过 E-Hentai 论坛或 Cookie 登录以同步收藏、关注标签与 ExHentai 访问权限。", zhHant: "透過 E-Hentai 論壇或 Cookie 登入以同步收藏、關注標籤與 ExHentai 存取權限。", en: "Sign in with E-Hentai Forums or cookies to sync favorites, watched tags, and ExHentai access."),
        "signedIn": Entry(zhHans: "已登录", zhHant: "已登入", en: "Signed In"),
        "guest": Entry(zhHans: "未登录", zhHant: "未登入", en: "Guest"),
        "account": Entry(zhHans: "账号", zhHant: "帳號", en: "Account"),
        "username": Entry(zhHans: "用户名", zhHant: "用戶名", en: "Username"),
        "nickname": Entry(zhHans: "昵称", zhHant: "暱稱", en: "Nickname"),
        "memberId": Entry(zhHans: "会员 ID", zhHant: "會員 ID", en: "Member ID"),
        "storedCookies": Entry(zhHans: "已保存 Cookie", zhHant: "已儲存 Cookie", en: "Stored Cookies"),
        "authentication": Entry(zhHans: "身份认证", zhHant: "身份認證", en: "Authentication"),
        "webLogin": Entry(zhHans: "网页登录", zhHant: "網頁登入", en: "Web Login"),
        "webLoginTitle": Entry(zhHans: "E-Hentai 网页登录", zhHant: "E-Hentai 網頁登入", en: "E-Hentai Web Login"),
        "webLoginBanner": Entry(zhHans: "在 E-Hentai 论坛完成登录后，Cookie 将自动同步。", zhHant: "在 E-Hentai 論壇完成登入後，Cookie 將自動同步。", en: "Sign in on E-Hentai Forums; cookies are captured automatically."),
        "cookieLogin": Entry(zhHans: "Cookie 登录", zhHant: "Cookie 登入", en: "Cookie Login"),
        "importCookies": Entry(zhHans: "手动导入 Cookie", zhHant: "手動匯入 Cookie", en: "Import Cookies"),
        "pasteCookieHeader": Entry(zhHans: "粘贴 Cookie 字符串", zhHant: "貼上 Cookie 字串", en: "Paste Cookie Header"),
        "importAndSignIn": Entry(zhHans: "导入并登录", zhHant: "匯入並登入", en: "Import & Sign In"),
        "manageCookies": Entry(zhHans: "管理 Cookie", zhHant: "管理 Cookie", en: "Manage Cookies"),
        "noCookies": Entry(zhHans: "暂无 Cookie", zhHant: "暫無 Cookie", en: "No Cookies"),
        "noCookiesHint": Entry(zhHans: "登录后将自动保存 E-Hentai / ExHentai Cookie。", zhHant: "登入後將自動儲存 E-Hentai / ExHentai Cookie。", en: "Sign in to store E-Hentai / ExHentai cookies."),
        "myTagSets": Entry(zhHans: "我的标签集", zhHant: "我的標籤集", en: "My Tag Sets"),
        "signOut": Entry(zhHans: "退出登录", zhHant: "登出", en: "Sign Out"),
        "site": Entry(zhHans: "站点", zhHant: "站點", en: "Site"),
        "activeSite": Entry(zhHans: "当前站点", zhHant: "目前站點", en: "Active Site"),

        // Settings Hub & Subpages
        "appearanceAndAccount": Entry(zhHans: "外观与账号", zhHant: "外觀與帳號", en: "Appearance & Account"),
        "styleAndAppearance": Entry(zhHans: "样式与外观", zhHant: "樣式與外觀", en: "Style & Appearance"),
        "readingAndContent": Entry(zhHans: "阅读与内容", zhHant: "閱讀與內容", en: "Reading & Content"),
        "ehAndTagSets": Entry(zhHans: "EH 与标签集", zhHant: "EH 與標籤集", en: "EH & Tag Sets"),
        "ehSettings": Entry(zhHans: "EH 设置", zhHant: "EH 設定", en: "EH Settings"),
        "ehConfig": Entry(zhHans: "EH 配置", zhHant: "EH 配置", en: "EH Configuration"),
        "redirectToEH": Entry(zhHans: "不可用时自动回退至 E-Hentai", zhHant: "不可用時自動回退至 E-Hentai", en: "Fallback to E-Hentai Automatically"),
        "enableTagTranslation": Entry(zhHans: "启用标签翻译", zhHant: "啟用標籤翻譯", en: "Enable Tag Translation"),
        "enableLogging": Entry(zhHans: "启用日志记录", zhHant: "啟用日誌記錄", en: "Enable Logging"),
        "tagSet": Entry(zhHans: "标签集", zhHant: "標籤集", en: "Tag Set"),
        "activeSet": Entry(zhHans: "当前标签集", zhHant: "目前標籤集", en: "Active Set"),
        "enableTagSet": Entry(zhHans: "启用此标签集", zhHant: "啟用此標籤集", en: "Enable Tag Set"),
        "noTagsInSet": Entry(zhHans: "此标签集中暂无标签。", zhHant: "此標籤集中暫無標籤。", en: "No tags in this tag set."),
        "weight": Entry(zhHans: "权重", zhHant: "權重", en: "Weight"),
        "hidden": Entry(zhHans: "已隐藏", zhHant: "已隱藏", en: "Hidden"),
        "readSettings": Entry(zhHans: "阅读设置", zhHant: "閱讀設定", en: "Read"),
        "preferenceAndBlocking": Entry(zhHans: "偏好与屏蔽规则", zhHant: "偏好與封鎖規則", en: "Preference & Blocking Rules"),
        "connectivityDownloadsAI": Entry(zhHans: "网络、下载与 AI", zhHant: "網路、下載與 AI", en: "Connectivity, Downloads & AI"),
        "networkProxyLan": Entry(zhHans: "网络、代理与局域网共享", zhHant: "網路、代理與區域網路共享", en: "Network, Proxy & LAN Sharing"),
        "downloadAndArchiveBot": Entry(zhHans: "下载与归档机器人", zhHant: "下載與歸檔機器人", en: "Download & Archive Bot"),
        "aiTranslationSuperRes": Entry(zhHans: "AI 推理、翻译与超分", zhHant: "AI 推理、翻譯與超分", en: "AI, Translation & Super-Res"),
        "systemAndDiagnostics": Entry(zhHans: "系统与诊断", zhHant: "系統與診斷", en: "System & Diagnostics"),
        "performance": Entry(zhHans: "性能", zhHant: "效能", en: "Performance"),
        "cloudSync": Entry(zhHans: "云端同步", zhHant: "雲端同步", en: "Cloud Sync"),
        "securityAndLock": Entry(zhHans: "安全与应用锁", zhHant: "安全與應用程式鎖", en: "Security & Lock"),
        "advancedAndLogs": Entry(zhHans: "高级与日志", zhHant: "進階與日誌", en: "Advanced & Logs"),
        "aboutJHenTai": Entry(zhHans: "关于 JHenTai-Next", zhHant: "關於 JHenTai-Next", en: "About JHenTai-Next"),
        "language": Entry(zhHans: "语言", zhHant: "語言", en: "Language"),
        "themeMode": Entry(zhHans: "主题模式", zhHant: "主題模式", en: "Theme Mode"),
        "themeSystem": Entry(zhHans: "跟随系统", zhHant: "跟隨系統", en: "System"),
        "themeLight": Entry(zhHans: "浅色", zhHant: "淺色", en: "Light"),
        "themeDark": Entry(zhHans: "深色", zhHant: "深色", en: "Dark"),
        "appleVisualStyle": Entry(zhHans: "Apple 原生视觉风格 (SwiftUI)", zhHant: "Apple 原生視覺風格 (SwiftUI)", en: "Apple Visual Style (Native SwiftUI)"),
        "uiStyleMode": Entry(zhHans: "界面风格", zhHant: "介面風格", en: "UI Style"),
        "uiStyleDefaultFlutter": Entry(zhHans: "默认 Flutter", zhHant: "預設 Flutter", en: "Default Flutter"),
        "uiStyleAppleFlutter": Entry(zhHans: "Apple 风格 Flutter", zhHant: "Apple 風格 Flutter", en: "Apple Style Flutter"),
        "uiStyleAppleSwiftUI": Entry(zhHans: "SwiftUI 原生", zhHant: "SwiftUI 原生", en: "Native SwiftUI"),
        "switchToFlutterUI": Entry(zhHans: "切换回 Flutter 界面", zhHant: "切換回 Flutter 介面", en: "Switch to Flutter UI"),
        "switchToAppleFlutterUI": Entry(zhHans: "切换到 Apple Flutter 界面", zhHant: "切換到 Apple Flutter 介面", en: "Switch to Apple Flutter UI"),
        "duoTrailingBack": Entry(zhHans: "iPhone Duo 右侧返回按钮", zhHant: "iPhone Duo 右側返回按鈕", en: "Trailing Back Button on Duo Vertical Bar"),
        "pageListStyle": Entry(zhHans: "画廊列表样式", zhHant: "畫廊列表樣式", en: "Page List Style"),
        "defaultGalleryListMode": Entry(zhHans: "默认画廊列表模式", zhHant: "預設畫廊列表模式", en: "Default Gallery List Mode"),
        "global": Entry(zhHans: "跟随全局", zhHant: "跟隨全域", en: "Use Global Default"),
        "flat": Entry(zhHans: "平铺列表（含标签）", zhHant: "平鋪列表（含標籤）", en: "Flat List with Tags"),
        "flatWithoutTags": Entry(zhHans: "平铺列表（无标签）", zhHant: "平鋪列表（無標籤）", en: "Flat List without Tags"),
        "listWithoutTags": Entry(zhHans: "列表（无标签）", zhHant: "列表（無標籤）", en: "List without Tags"),
        "top2bottomList": Entry(zhHans: "从上到下（连续）", zhHant: "由上至下（連續）", en: "Vertical Continuous"),
        "left2rightList": Entry(zhHans: "从左到右（连续）", zhHant: "由左至右（連續）", en: "Left to Right (Continuous)"),
        "right2leftList": Entry(zhHans: "从右到左（连续）", zhHant: "由右至左（連續）", en: "Right to Left (Continuous)"),
        "left2rightSinglePage": Entry(zhHans: "从左到右（单页）", zhHant: "由左至右（單頁）", en: "Left to Right (Single Page)"),
        "right2leftSinglePage": Entry(zhHans: "从右到左（单页）", zhHant: "由右至左（單頁）", en: "Right to Left (Single Page)"),
        "left2rightSinglePageFitWidth": Entry(zhHans: "从左到右（单页适应宽度）", zhHant: "由左至右（單頁符合寬度）", en: "Left to Right (Fit Width)"),
        "right2leftSinglePageFitWidth": Entry(zhHans: "从右到左（单页适应宽度）", zhHant: "由右至左（單頁符合寬度）", en: "Right to Left (Fit Width)"),
        "left2rightDoubleColumn": Entry(zhHans: "从左到右（双页）", zhHant: "由左至右（雙頁）", en: "Left to Right (Double Page)"),
        "right2leftDoubleColumn": Entry(zhHans: "从右到左（双页）", zhHant: "由右至左（雙頁）", en: "Right to Left (Double Page)"),
        "waterfallLarge": Entry(zhHans: "瀑布流（大图）", zhHant: "瀑布流（大圖）", en: "Waterfall Grid (Large)"),
        "waterfallMedium": Entry(zhHans: "瀑布流（中图）", zhHant: "瀑布流（中圖）", en: "Waterfall Grid (Medium)"),
        "waterfallSmall": Entry(zhHans: "瀑布流（紧凑）", zhHant: "瀑布流（緊湊）", en: "Waterfall Grid (Compact)"),
        "listWithTags": Entry(zhHans: "列表（含标签）", zhHant: "列表（含標籤）", en: "List with Tags"),
        "listCompact": Entry(zhHans: "紧凑列表", zhHant: "緊湊列表", en: "Compact List"),

        // Blocking Rules
        "blockingRules": Entry(zhHans: "屏蔽规则", zhHant: "封鎖規則", en: "Blocking Rules"),
        "noBlockingRules": Entry(zhHans: "暂无屏蔽规则", zhHant: "暫無封鎖規則", en: "No Blocking Rules"),
        "noBlockingRulesHint": Entry(zhHans: "添加规则可在本地隐藏不想看到的画廊或评论。", zhHant: "新增規則可在本地隱藏不想看到的畫廊或評論。", en: "Add rules to hide unwanted galleries or comments locally."),
        "addRule": Entry(zhHans: "添加规则", zhHant: "新增規則", en: "Add Rule"),
        "newBlockingRule": Entry(zhHans: "新建屏蔽规则", zhHant: "新增封鎖規則", en: "New Blocking Rule"),
        "target": Entry(zhHans: "作用对象", zhHant: "作用對象", en: "Target"),
        "gallery": Entry(zhHans: "画廊", zhHant: "畫廊", en: "Gallery"),
        "comment": Entry(zhHans: "评论", zhHant: "評論", en: "Comment"),
        "attribute": Entry(zhHans: "匹配属性", zhHant: "匹配屬性", en: "Attribute"),
        "title": Entry(zhHans: "标题", zhHant: "標題", en: "Title"),
        "uploader": Entry(zhHans: "上传者", zhHant: "上傳者", en: "Uploader"),
        "tag": Entry(zhHans: "标签", zhHant: "標籤", en: "Tag"),
        "category": Entry(zhHans: "分类", zhHant: "分類", en: "Category"),
        "commentText": Entry(zhHans: "评论内容", zhHant: "評論內容", en: "Comment Text"),
        "matchPattern": Entry(zhHans: "匹配方式", zhHant: "匹配方式", en: "Match Pattern"),
        "patternContains": Entry(zhHans: "包含", zhHant: "包含", en: "Contains"),
        "patternNotContains": Entry(zhHans: "不包含", zhHant: "不包含", en: "Not Contains"),
        "patternExact": Entry(zhHans: "完全匹配", zhHant: "完全匹配", en: "Exact"),
        "patternRegex": Entry(zhHans: "正则表达式", zhHant: "正規表達式", en: "Regex"),
        "expression": Entry(zhHans: "匹配表达式", zhHant: "匹配表達式", en: "Expression"),

        // Network, Proxy & LAN
        "network": Entry(zhHans: "网络", zhHant: "網路", en: "Network"),
        "connectivity": Entry(zhHans: "网络连接", zhHant: "網路連線", en: "Connectivity"),
        "proxy": Entry(zhHans: "代理", zhHant: "代理", en: "Proxy"),
        "proxyType": Entry(zhHans: "代理类型", zhHant: "代理類型", en: "Proxy Type"),
        "proxyDirect": Entry(zhHans: "直连", zhHant: "直連", en: "Direct"),
        "server": Entry(zhHans: "服务器", zhHant: "伺服器", en: "Server"),
        "proxyAddressHint": Entry(zhHans: "地址:端口（例如 127.0.0.1:7890）", zhHant: "位址:連接埠（例如 127.0.0.1:7890）", en: "Host:Port (e.g. 127.0.0.1:7890)"),
        "usernameOptional": Entry(zhHans: "用户名（可选）", zhHant: "用戶名（可選）", en: "Username (optional)"),
        "passwordOptional": Entry(zhHans: "密码（可选）", zhHant: "密碼（可選）", en: "Password (optional)"),
        "passwordSavedHint": Entry(zhHans: "已保存密码（留空则保持不变）", zhHant: "已儲存密碼（留空則保持不變）", en: "Password (saved — leave blank to keep)"),
        "saveProxySettings": Entry(zhHans: "保存代理设置", zhHant: "儲存代理設定", en: "Save Proxy Settings"),
        "domainFrontingAndCache": Entry(zhHans: "域名前置与缓存", zhHant: "網域前置與快取", en: "Domain Fronting & Cache"),
        "enableDomainFronting": Entry(zhHans: "启用域名前置", zhHant: "啟用網域前置", en: "Enable Domain Fronting"),
        "enableSmartCache": Entry(zhHans: "启用智能图片缓存", zhHant: "啟用智慧圖片快取", en: "Enable Smart Image Cache"),
        "smartCacheMax": Entry(zhHans: "智能缓存上限", zhHant: "智慧快取上限", en: "Smart Cache Max"),
        "timeouts": Entry(zhHans: "超时设置", zhHant: "逾時設定", en: "Timeouts"),
        "connectTimeout": Entry(zhHans: "连接超时", zhHant: "連線逾時", en: "Connect Timeout"),
        "receiveTimeout": Entry(zhHans: "接收超时", zhHant: "接收逾時", en: "Receive Timeout"),
        "lanSharing": Entry(zhHans: "局域网共享", zhHant: "區域網路共享", en: "LAN Sharing"),
        "thisDevice": Entry(zhHans: "本机", zhHant: "本機", en: "This Device"),
        "enableLanSharing": Entry(zhHans: "启用局域网共享", zhHant: "啟用區域網路共享", en: "Enable LAN Sharing"),
        "deviceName": Entry(zhHans: "设备名称", zhHant: "裝置名稱", en: "Device Name"),
        "running": Entry(zhHans: "运行中", zhHant: "執行中", en: "Running"),
        "stopped": Entry(zhHans: "已停止", zhHant: "已停止", en: "Stopped"),
        "discoveredPeers": Entry(zhHans: "已发现设备", zhHant: "已發現裝置", en: "Discovered Peers"),
        "noPeers": Entry(zhHans: "局域网内未发现其他设备。", zhHant: "區域網路內未發現其他裝置。", en: "No peers discovered on local network."),
        "trust": Entry(zhHans: "信任", zhHant: "信任", en: "Trust"),
        "trustedDevices": Entry(zhHans: "已信任设备", zhHant: "已信任裝置", en: "Trusted Devices"),
        "revoke": Entry(zhHans: "撤销", zhHant: "撤銷", en: "Revoke"),
        "unableToReachPeer": Entry(zhHans: "无法连接设备", zhHant: "無法連線裝置", en: "Unable to Reach Peer"),
        "noSharedGalleries": Entry(zhHans: "暂无共享画廊", zhHant: "暫無共享畫廊", en: "No Shared Galleries"),

        // Download & ArchiveBot
        "downloadOriginalImageByDefault": Entry(zhHans: "默认下载原图", zhHant: "預設下載原圖", en: "Download Original Images by Default"),
        "downloadTaskConcurrency": Entry(zhHans: "同时下载任务数", zhHant: "同時下載任務數", en: "Download Concurrency"),
        "downloadAllSamePriority": Entry(zhHans: "同时下载同优先级画廊", zhHant: "同時下載同優先級畫廊", en: "Download Same-Priority Galleries Together"),
        "restoreTasksAutomatically": Entry(zhHans: "启动时自动恢复下载任务", zhHant: "啟動時自動恢復下載任務", en: "Auto-Restore Tasks on Startup"),
        "deleteArchiveAfterDownload": Entry(zhHans: "解压后删除归档文件", zhHant: "解壓後刪除歸檔檔案", en: "Delete Archive After Extract"),
        "extraScanPaths": Entry(zhHans: "额外本地扫描路径", zhHant: "額外本地掃描路徑", en: "Extra Local Scan Paths"),
        "addDirectoryPath": Entry(zhHans: "添加目录路径", zhHant: "新增目錄路徑", en: "Add Directory Path"),
        "configuredPaths": Entry(zhHans: "已配置路径", zhHant: "已配置路徑", en: "Configured Paths"),
        "noExtraScanPaths": Entry(zhHans: "未配置额外扫描路径。", zhHant: "未配置額外掃描路徑。", en: "No extra scan paths configured."),
        "archiveBot": Entry(zhHans: "归档机器人", zhHant: "歸檔機器人", en: "Archive Bot"),
        "configuration": Entry(zhHans: "配置", zhHant: "配置", en: "Configuration"),
        "botType": Entry(zhHans: "机器人类型", zhHant: "機器人類型", en: "Bot Type"),
        "apiAddress": Entry(zhHans: "API 地址", zhHant: "API 位址", en: "API Address"),
        "apiKeySavedHint": Entry(zhHans: "API Key（已保存，留空保持不变）", zhHant: "API Key（已儲存，留空保持不變）", en: "API Key (saved — leave blank to keep)"),
        "useProxyServer": Entry(zhHans: "使用代理服务器", zhHant: "使用代理伺服器", en: "Use Proxy Server"),
        "ready": Entry(zhHans: "已就绪", zhHant: "已就緒", en: "Ready"),
        "notConfigured": Entry(zhHans: "未配置", zhHant: "未配置", en: "Not Configured"),
        "saveConfiguration": Entry(zhHans: "保存配置", zhHant: "儲存配置", en: "Save Configuration"),
        "dailyGPCheckIn": Entry(zhHans: "每日 GP 签到", zhHant: "每日 GP 簽到", en: "Daily GP Check-In"),

        // Read Subpages
        "readDirection": Entry(zhHans: "阅读方向", zhHant: "閱讀方向", en: "Reading Direction"),
        "preloadPageCount": Entry(zhHans: "预加载页数", zhHant: "預載入頁數", en: "Preload Page Count"),
        "showThumbnails": Entry(zhHans: "显示底部缩略图", zhHant: "顯示底部縮圖", en: "Show Bottom Thumbnails"),
        "showStatusInfo": Entry(zhHans: "显示状态信息", zhHant: "顯示狀態資訊", en: "Show Status Info"),
        "enableImmersiveMode": Entry(zhHans: "沉浸式阅读模式", zhHant: "沉浸式閱讀模式", en: "Immersive Mode"),
        "tapZones": Entry(zhHans: "点击翻页区域", zhHant: "點擊翻頁區域", en: "Tap Zones"),
        "interactivePreview": Entry(zhHans: "区域预览", zhHant: "區域預覽", en: "Interactive Preview"),
        "prev": Entry(zhHans: "上一页", zhHant: "上一頁", en: "Prev"),
        "hud": Entry(zhHans: "菜单", zhHant: "選單", en: "HUD"),
        "next": Entry(zhHans: "下一页", zhHant: "下一頁", en: "Next"),
        "behavior": Entry(zhHans: "行为设置", zhHant: "行為設定", en: "Behavior"),
        "enableTapZoneTurn": Entry(zhHans: "启用点击区域翻页", zhHant: "啟用點擊區域翻頁", en: "Enable Tap-Zone Page Turn"),
        "reverseTapZonesRTL": Entry(zhHans: "漫画模式反转点击方向", zhHant: "漫畫模式反轉點擊方向", en: "Reverse Tap Zones in RTL Manga Mode"),
        "keyboardShortcuts": Entry(zhHans: "键盘快捷键", zhHant: "鍵盤快速鍵", en: "Keyboard Shortcuts"),
        "readerShortcuts": Entry(zhHans: "阅读器快捷键", zhHant: "閱讀器快速鍵", en: "Reader Shortcuts"),
        "previousPage": Entry(zhHans: "上一页", zhHant: "上一頁", en: "Previous Page"),
        "nextPage": Entry(zhHans: "下一页", zhHant: "下一頁", en: "Next Page"),
        "closeReader": Entry(zhHans: "关闭阅读器", zhHant: "關閉閱讀器", en: "Close Reader"),
        "enableKeyboardNav": Entry(zhHans: "启用键盘导航", zhHant: "啟用鍵盤導覽", en: "Enable Keyboard Navigation"),
        "mouseWheel": Entry(zhHans: "鼠标滚轮", zhHant: "滑鼠滾輪", en: "Mouse Wheel"),
        "scrollSpeed": Entry(zhHans: "滚动速度", zhHant: "捲動速度", en: "Scroll Speed"),
        "wheelMultiplier": Entry(zhHans: "滚轮倍率", zhHant: "滾輪倍率", en: "Wheel Multiplier"),

        // AI Settings (Curated)
        "aiPipelines": Entry(zhHans: "AI 功能模块", zhHant: "AI 功能模組", en: "AI Pipelines"),
        "inferenceBackendAndModels": Entry(zhHans: "推理后端与模型", zhHant: "推理後端與模型", en: "Inference Backend & Models"),
        "inferenceBackendMode": Entry(zhHans: "后端选择模式", zhHant: "後端選擇模式", en: "Backend Mode"),
        "backendModeAuto": Entry(zhHans: "自动选择（推荐）", zhHant: "自動選擇（推薦）", en: "Automatic (Recommended)"),
        "backendModeManual": Entry(zhHans: "手动指定", zhHant: "手動指定", en: "Manual"),
        "backendModeCPU": Entry(zhHans: "仅使用 CPU", zhHant: "僅使用 CPU", en: "CPU Only"),
        "preferredBackend": Entry(zhHans: "首选推理后端", zhHant: "首選推理後端", en: "Preferred Backend"),
        "enableCpuFallback": Entry(zhHans: "硬件加速失败时回退 CPU", zhHant: "硬體加速失敗時回退 CPU", en: "Fall Back to CPU on Failure"),
        "basicSettings": Entry(zhHans: "基础设置", zhHant: "基礎設定", en: "Basic Settings"),
        "engineAndModel": Entry(zhHans: "引擎与模型", zhHant: "引擎與模型", en: "Engine & Model"),
        "apiConfig": Entry(zhHans: "API 配置", zhHant: "API 配置", en: "API Configuration"),
        "ocrEngine": Entry(zhHans: "文字识别引擎 (OCR)", zhHant: "文字辨識引擎 (OCR)", en: "OCR Engine"),
        "ocrAppleLiveText": Entry(zhHans: "Apple 实况文本（端侧）", zhHant: "Apple 原況文字（端側）", en: "Apple LiveText (On-Device)"),
        "ocrOnnx": Entry(zhHans: "ONNX 本地模型 (PP-OCR)", zhHant: "ONNX 本地模型 (PP-OCR)", en: "ONNX Local (PP-OCR)"),
        "ocrMangaOcr": Entry(zhHans: "Manga-OCR（竖排日漫）", zhHant: "Manga-OCR（直排日漫）", en: "Manga-OCR (Vertical Manga)"),
        "sourceLanguage": Entry(zhHans: "源语言", zhHant: "來源語言", en: "Source Language"),
        "sourceLangAuto": Entry(zhHans: "自动检测", zhHant: "自動偵測", en: "Auto Detect"),
        "targetLanguage": Entry(zhHans: "目标语言", zhHant: "目標語言", en: "Target Language"),
        "translatorEngine": Entry(zhHans: "翻译引擎", zhHant: "翻譯引擎", en: "Translation Engine"),
        "translatorAppleOnDevice": Entry(zhHans: "Apple 端侧翻译", zhHant: "Apple 端側翻譯", en: "Apple On-Device"),
        "translatorAPI": Entry(zhHans: "在线 API 翻译", zhHant: "線上 API 翻譯", en: "Online API"),
        "translatorLocalGguf": Entry(zhHans: "本地 GGUF 模型", zhHant: "本地 GGUF 模型", en: "Local GGUF Model"),
        "translatorProvider": Entry(zhHans: "API 协议格式", zhHant: "API 協議格式", en: "API Provider"),
        "modelName": Entry(zhHans: "模型名称", zhHant: "模型名稱", en: "Model Name"),
        "enableBubbleDetection": Entry(zhHans: "启用气泡检测与修复", zhHant: "啟用氣泡偵測與修復", en: "Enable Bubble Detection"),
        "autoMergeText": Entry(zhHans: "自动合并同气泡文字", zhHant: "自動合併同氣泡文字", en: "Auto-Merge Bubble Text"),
        "translateSubsequentPages": Entry(zhHans: "阅读时预翻译后续页面", zhHant: "閱讀時預翻譯後續頁面", en: "Pre-Translate Next Pages"),
        "autoTranslateGalleryText": Entry(zhHans: "自动翻译画廊标题与评论", zhHant: "自動翻譯畫廊標題與評論", en: "Auto-Translate Titles & Comments"),
        "saveApiConfig": Entry(zhHans: "保存 API 配置", zhHant: "儲存 API 配置", en: "Save API Configuration"),
        "superResEngine": Entry(zhHans: "超分引擎", zhHant: "超分引擎", en: "Super-Resolution Engine"),
        "superResEngineOnnx": Entry(zhHans: "ONNX CoreML 端侧推理", zhHant: "ONNX CoreML 端側推理", en: "ONNX CoreML (On-Device)"),
        "superResEngineVulkan": Entry(zhHans: "NCNN Vulkan", zhHant: "NCNN Vulkan", en: "NCNN Vulkan"),
        "superResModel": Entry(zhHans: "超分模型", zhHant: "超分模型", en: "Super-Resolution Model"),
        "appName": Entry(zhHans: "应用名称", zhHant: "應用名稱", en: "App Name"),
        "appVersion": Entry(zhHans: "版本号", zhHant: "版本號", en: "Version"),
        "buildNumber": Entry(zhHans: "构建号", zhHant: "建置號", en: "Build"),
        "repositoryUrl": Entry(zhHans: "项目主页", zhHant: "專案主頁", en: "Repository"),

        // AI Model Download & Management
        "modelManagement": Entry(zhHans: "模型下载与管理", zhHant: "模型下載與管理", en: "Model Downloads & Management"),
        "modelInstalled": Entry(zhHans: "已安装", zhHant: "已安裝", en: "Installed"),
        "modelNotInstalled": Entry(zhHans: "未安装", zhHant: "未安裝", en: "Not Installed"),
        "modelDownloading": Entry(zhHans: "下载中", zhHant: "下載中", en: "Downloading"),
        "modelDownloadAction": Entry(zhHans: "下载", zhHant: "下載", en: "Download"),
        "modelDeleteAction": Entry(zhHans: "删除", zhHant: "刪除", en: "Delete"),
        "noModelsAvailable": Entry(zhHans: "暂无可管理模型。", zhHant: "暫無可管理模型。", en: "No models available."),

        // LAN Handoff & Sharing (replacing Cloud Sync)
        "lanHandoffAndSharing": Entry(zhHans: "局域网接力与共享", zhHant: "區域網路接力與共享", en: "LAN Handoff & Sharing"),
        "lanDownloadToHost": Entry(zhHans: "下载到局域网主机", zhHant: "下載到區域網路主機", en: "Download to LAN Host"),
        "lanDownloadOriginalToHost": Entry(zhHans: "下载原图到局域网主机", zhHant: "下載原圖到區域網路主機", en: "Download Originals to LAN Host"),
        "lanDownloadSent": Entry(zhHans: "已发送至局域网主机 {name} 下载", zhHant: "已傳送至區域網路主機 {name} 下載", en: "Download sent to LAN host {name}"),
        "lanInvalidGallery": Entry(zhHans: "画廊信息无效", zhHant: "畫廊資訊無效", en: "Invalid gallery information"),
        "lanNoDownloadHost": Entry(zhHans: "未连接具有下载权限的局域网主机", zhHant: "未連線至具有下載權限的區域網路主機", en: "No connected LAN host with download permission"),
        "lanDownloadRejected": Entry(zhHans: "局域网主机未接受下载请求", zhHant: "區域網路主機未接受下載請求", en: "The LAN host did not accept the download request"),
        "lanMoveCacheToHost": Entry(zhHans: "将本机缓存迁移到主机", zhHant: "將本機快取移轉到主機", en: "Move Local Cache to Host"),
        "lanCacheMoved": Entry(zhHans: "已迁移 {count} 个缓存文件到主机", zhHant: "已將 {count} 個快取檔案移轉到主機", en: "Cache files moved to host: {count}"),
        "lanNoCacheHost": Entry(zhHans: "未连接支持缓存迁移的局域网主机", zhHant: "未連線至支援快取移轉的區域網路主機", en: "No connected LAN host supports cache migration"),
        "lanCacheMoveFailed": Entry(zhHans: "无法将缓存迁移到局域网主机", zhHant: "無法將快取移轉到區域網路主機", en: "Could not move cache to the LAN host"),
        "lanHostSettings": Entry(zhHans: "主机与共享设置", zhHant: "主機與共享設定", en: "Host & Sharing Settings"),
        "lanHostRole": Entry(zhHans: "作为主机对外提供服务", zhHant: "作為主機對外提供服務", en: "Serve as LAN Host"),
        "lanComputeWorker": Entry(zhHans: "作为局域网算力节点", zhHant: "作為區域網路算力節點", en: "LAN Compute Worker"),
        "lanShareDownloads": Entry(zhHans: "共享已下载画廊", zhHant: "共享已下載畫廊", en: "Share Downloaded Galleries"),
        "lanShareImageCache": Entry(zhHans: "共享图片缓存", zhHant: "共享圖片快取", en: "Share Image Cache"),
        "lanShareReadProgress": Entry(zhHans: "共享阅读进度（局域网接力）", zhHant: "共享閱讀進度（區域網路接力）", en: "Share Reading Progress (Handoff)"),
        "lanHandoffSection": Entry(zhHans: "局域网接力", zhHant: "區域網路接力", en: "LAN Handoff"),
        "lanContinueReading": Entry(zhHans: "继续阅读", zhHant: "繼續閱讀", en: "Continue Reading"),
        "lanSyncNow": Entry(zhHans: "立即同步接力", zhHant: "立即同步接力", en: "Sync Handoff Now"),
        "lanNoHandoffItems": Entry(zhHans: "暂无来自已信任设备的阅读接力。", zhHant: "暫無來自已信任裝置的閱讀接力。", en: "No handoff items from trusted devices."),
        "lanSyncOptionsTitle": Entry(zhHans: "选择同步内容", zhHant: "選擇同步內容", en: "Choose What to Sync"),
        "lanSyncOptionsHint": Entry(zhHans: "仅向此设备开放勾选的内容。至少选择一项；登录态与应用设置需单独开启。", zhHant: "僅向此裝置開放勾選的內容。至少選擇一項；登入狀態與應用程式設定需另外開啟。", en: "Only selected capabilities are granted to this device. Choose at least one; login state and app settings are optional."),
        "lanConnectSelected": Entry(zhHans: "确认连接", zhHant: "確認連線", en: "Connect"),
        "lanTrustPermissionsTitle": Entry(zhHans: "选择信任权限", zhHant: "選擇信任權限", en: "Choose Trust Permissions"),
        "lanConfirmTrust": Entry(zhHans: "确认信任", zhHant: "確認信任", en: "Confirm Trust"),
        "lanPermDownloads": Entry(zhHans: "已下载画廊", zhHant: "已下載畫廊", en: "Downloaded Galleries"),
        "lanPermImageCache": Entry(zhHans: "图片缓存", zhHant: "圖片快取", en: "Image Cache"),
        "lanPermReadProgress": Entry(zhHans: "阅读接力", zhHant: "閱讀接力", en: "Reading Handoff"),
        "lanPermCompute": Entry(zhHans: "算力调度", zhHant: "算力調度", en: "Compute Offload"),
        "lanPairingRequestTitle": Entry(zhHans: "局域网设备配对请求", zhHant: "區域網路裝置配對請求", en: "LAN Pairing Request"),
        "lanPairingRequestMessage": Entry(zhHans: "请求与本设备建立局域网信任配对。", zhHant: "請求與本裝置建立區域網路信任配對。", en: "wants to pair with this device over LAN."),
        "lanAllow": Entry(zhHans: "允许", zhHant: "允許", en: "Allow"),
        "lanDecline": Entry(zhHans: "拒绝", zhHant: "拒絕", en: "Decline"),
        "lanPendingRequests": Entry(zhHans: "待处理配对请求", zhHant: "待處理配對請求", en: "Pending Pairing Requests"),
        "lanConnectedPeers": Entry(zhHans: "局域网 · 已连接", zhHant: "區域網路 · 已連線", en: "LAN · Connected"),
        "lanHostActive": Entry(zhHans: "局域网主机已开启", zhHant: "區域網路主機已開啟", en: "LAN Host Active"),
        "lanOff": Entry(zhHans: "局域网未开启", zhHant: "區域網路未開啟", en: "LAN Off"),
        "lanWaitingConnection": Entry(zhHans: "已开启 · 等待连接", zhHant: "已開啟 · 等待連線", en: "Enabled · Waiting"),
        "lanConnectedDevices": Entry(zhHans: "已连接设备", zhHant: "已連線裝置", en: "Connected Devices"),
        "lanNoConnectedDevices": Entry(zhHans: "未连接设备", zhHant: "未連線裝置", en: "No Connected Devices"),
        "lanActiveSyncScope": Entry(zhHans: "当前共享内容", zhHant: "目前共享內容", en: "Active Sharing"),
        "lanSettingsEntry": Entry(zhHans: "局域网接力设置", zhHant: "區域網路接力設定", en: "LAN Handoff Settings"),
        "lanUnauthPromptTitle": Entry(zhHans: "发现局域网共享功能", zhHant: "發現區域網路共享功能", en: "Share Over Local Network"),
        "lanUnauthPromptMessage": Entry(zhHans: "尚未登录账号？可与同一局域网内已登录的设备配对，直接共享登录态、图库、缓存与算力。", zhHant: "尚未登入帳號？可與同一區域網路內已登入的裝置配對，直接共享登入狀態、圖庫、快取與算力。", en: "Not signed in yet? Pair with a signed-in device on your local network to share login state, galleries, cache, and compute."),
        "lanQuickEntry": Entry(zhHans: "前往局域网共享", zhHant: "前往區域網路共享", en: "Open LAN Sharing"),
        "later": Entry(zhHans: "暂不", zhHant: "暫不", en: "Later"),
        "lanSilentMode": Entry(zhHans: "主机静默模式", zhHant: "主機靜默模式", en: "Host Silent Mode"),
        "lanEnterSilentMode": Entry(zhHans: "进入静默模式", zhHant: "進入靜默模式", en: "Enter Silent Mode"),
        "lanExitSilentMode": Entry(zhHans: "退出静默模式", zhHant: "退出靜默模式", en: "Exit Silent Mode"),
        "lanSilentModeActiveTitle": Entry(zhHans: "局域网主机静默运行中", zhHant: "區域網路主機靜默執行中", en: "LAN Host Running in Silent Mode"),
        "lanSilentModeActiveHint": Entry(zhHans: "关闭窗口后将在后台保持局域网服务与算力共享运行，点击程序坞图标可重新打开。", zhHant: "關閉視窗後將在背景維持區域網路服務與算力共享執行，點擊 Dock 圖示可重新開啟。", en: "Closing the window keeps the LAN host active in the background. Click the app icon to reopen."),
        "lanHostStorageOverview": Entry(zhHans: "本机存储与流量总览", zhHant: "本機儲存與流量總覽", en: "Local Storage & Traffic"),
        "lanLocalGalleryCount": Entry(zhHans: "本地画廊数量", zhHant: "本地畫廊數量", en: "Local Galleries"),
        "lanLocalFileSize": Entry(zhHans: "本地占用文件大小", zhHant: "本地佔用檔案大小", en: "Local Storage Size"),
        "cacheSize": Entry(zhHans: "本地缓存大小", zhHant: "本地快取大小", en: "Local Cache Size"),
        "lanTrafficTotal": Entry(zhHans: "累计传输流量", zhHant: "累計傳輸流量", en: "Cumulative Traffic"),
        "lanQuickModelDownloads": Entry(zhHans: "快捷模型下载", zhHant: "快捷模型下載", en: "Quick Model Downloads"),
        "lanModelInstalled": Entry(zhHans: "已安装", zhHant: "已安裝", en: "Installed"),
        "devicesUnit": Entry(zhHans: "台", zhHant: "台", en: "devices"),

        // Progressive AI Settings (#112)
        "runMode": Entry(zhHans: "运行模式", zhHant: "執行模式", en: "Run Mode"),
        "deviceAndBackendDetection": Entry(zhHans: "设备与后端检测", zhHant: "裝置與後端偵測", en: "Device & Backend Detection"),
        "detectedDevice": Entry(zhHans: "检测到的设备", zhHant: "偵測到的裝置", en: "Detected Device"),
        "ocrBackend": Entry(zhHans: "OCR 后端", zhHant: "OCR 後端", en: "OCR Backend"),
        "srBackend": Entry(zhHans: "超分后端", zhHant: "超分後端", en: "Super-Res Backend"),
        "modelsAndFeatures": Entry(zhHans: "模型与功能入口", zhHant: "模型與功能入口", en: "Models & Features"),
        "ocrSectionTitle": Entry(zhHans: "文字识别（OCR）", zhHant: "文字辨識（OCR）", en: "Text Recognition (OCR)"),
        "textTranslationSection": Entry(zhHans: "文本翻译", zhHant: "文字翻譯", en: "Text Translation"),
        "contextBatchSize": Entry(zhHans: "上下文批量页数", zhHant: "上下文批次頁數", en: "Context Batch Pages"),
        "enableThinking": Entry(zhHans: "启用深度思考", zhHant: "啟用深度思考", en: "Enable Deep Thinking"),
        "appleOnDeviceHint": Entry(zhHans: "使用 Apple 系统端侧翻译，完全离线，无需配置 API Key。", zhHant: "使用 Apple 系統端側翻譯，完全離線，無需配置 API Key。", en: "Uses Apple on-device translation completely offline with no API key required."),
        "renderingAndInpainting": Entry(zhHans: "画面处理与背景修复", zhHant: "畫面處理與背景修復", en: "Rendering & Background Inpainting"),
        "displayMode": Entry(zhHans: "译文显示模式", zhHant: "譯文顯示模式", en: "Translation Display Mode"),
        "displayModeOverlay": Entry(zhHans: "气泡背景覆盖", zhHant: "氣泡背景覆蓋", en: "Bubble Overlay"),
        "displayModeInpaint": Entry(zhHans: "背景修复嵌字（Inpainting）", zhHant: "背景修復嵌字（Inpainting）", en: "Repaired Background Embedded Text"),
        "gpuDeviceId": Entry(zhHans: "GPU 设备编号", zhHant: "GPU 裝置編號", en: "GPU Device ID"),

        // Cloud, Security, Advanced, Logs, About, DeepLink, Lock
        "cloudAccount": Entry(zhHans: "云端账号", zhHant: "雲端帳號", en: "Cloud Account"),
        "savedConfigs": Entry(zhHans: "已保存配置", zhHant: "已儲存配置", en: "Saved Configs"),
        "synchronization": Entry(zhHans: "配置同步", zhHant: "配置同步", en: "Synchronization"),
        "configSyncAndCodes": Entry(zhHans: "配置同步与分享码", zhHant: "配置同步與分享碼", en: "Config Sync & Share Codes"),
        "configSync": Entry(zhHans: "配置同步", zhHant: "配置同步", en: "Config Sync"),
        "uploadLocalConfig": Entry(zhHans: "上传本地配置", zhHant: "上傳本地配置", en: "Upload Local Configuration"),
        "uploadSettings": Entry(zhHans: "上传设置与偏好", zhHant: "上傳設定與偏好", en: "Upload Settings & Preferences"),
        "uploadQuickSearchAndRules": Entry(zhHans: "上传快速搜索与屏蔽规则", zhHant: "上傳快速搜尋與封鎖規則", en: "Upload Quick Searches & Blocking Rules"),
        "importByShareCode": Entry(zhHans: "通过分享码导入", zhHant: "透過分享碼匯入", en: "Import by Share Code"),
        "shareCode": Entry(zhHans: "分享码", zhHant: "分享碼", en: "Share Code"),
        "import": Entry(zhHans: "导入", zhHant: "匯入", en: "Import"),
        "cloudSnapshots": Entry(zhHans: "云端快照", zhHant: "雲端快照", en: "Cloud Snapshots"),
        "noCloudConfigs": Entry(zhHans: "暂无已上传的云端配置。", zhHant: "暫無已上傳的雲端配置。", en: "No uploaded configurations found."),
        "restore": Entry(zhHans: "恢复", zhHant: "恢復", en: "Restore"),
        "appLockAndPrivacy": Entry(zhHans: "应用锁与隐私", zhHant: "應用程式鎖與隱私", en: "App Lock & Privacy"),
        "requireBiometric": Entry(zhHans: "启用面容 ID / 触控 ID 锁定", zhHant: "啟用 Face ID / Touch ID 鎖定", en: "Require Face ID / Touch ID"),
        "blurInBackground": Entry(zhHans: "切换后台时模糊界面", zhHant: "切換背景時模糊介面", en: "Blur App in Background / App Switcher"),
        "authOnResume": Entry(zhHans: "返回前台时重新验证", zhHant: "返回前景時重新驗證", en: "Authenticate on Resume"),
        "additionalSecurity": Entry(zhHans: "其他安全选项", zhHant: "其他安全選項", en: "Additional Security Options"),
        "diagnostics": Entry(zhHans: "诊断与日志", zhHant: "診斷與日誌", en: "Diagnostics"),
        "applicationLogs": Entry(zhHans: "应用日志", zhHant: "應用日誌", en: "Application Logs"),
        "logs": Entry(zhHans: "日志", zhHant: "日誌", en: "Logs"),
        "noLogFiles": Entry(zhHans: "暂无日志文件", zhHant: "暫無日誌檔案", en: "No Log Files"),
        "noLogFilesHint": Entry(zhHans: "诊断日志会显示在这里。", zhHant: "診斷日誌會顯示在這裡。", en: "Diagnostic logs will appear here."),
        "clearAll": Entry(zhHans: "清空全部", zhHant: "清空全部", en: "Clear All"),
        "logTruncated": Entry(zhHans: "仅显示日志末尾部分（已截断）。", zhHant: "僅顯示日誌末尾部分（已截斷）。", en: "Showing tail of log file (truncated)."),
        "advanced": Entry(zhHans: "高级", zhHant: "進階", en: "Advanced"),
        "advancedOptions": Entry(zhHans: "高级选项", zhHant: "進階選項", en: "Advanced Options"),
        "bridgeProtocol": Entry(zhHans: "桥接协议", zhHant: "橋接協議", en: "Bridge Protocol"),
        "activeLocale": Entry(zhHans: "当前语言", zhHant: "目前語言", en: "Locale"),
        "liquidGlassStatus": Entry(zhHans: "OS 26+ Liquid Glass", zhHant: "OS 26+ Liquid Glass", en: "OS 26+ Liquid Glass"),
        "active": Entry(zhHans: "已启用", zhHant: "已啟用", en: "Active"),
        "fallback": Entry(zhHans: "兼容模式", zhHant: "相容模式", en: "Fallback"),
        "buildInfo": Entry(zhHans: "构建信息", zhHant: "建置資訊", en: "Build Info"),
        "openLink": Entry(zhHans: "打开链接", zhHant: "開啟連結", en: "Open Link"),
        "resolvingLink": Entry(zhHans: "正在解析链接…", zhHant: "正在解析連結…", en: "Resolving link…"),
        "openReader": Entry(zhHans: "打开阅读器", zhHant: "開啟閱讀器", en: "Open Reader"),
        "openDetails": Entry(zhHans: "查看详情", zhHant: "查看詳情", en: "Open Details"),
        "appLocked": Entry(zhHans: "JHenTai-Next 已锁定", zhHant: "JHenTai-Next 已鎖定", en: "JHenTai-Next Locked"),
        "appLockedHint": Entry(zhHans: "请使用面容 ID、触控 ID 或设备密码解锁。", zhHant: "請使用 Face ID、Touch ID 或裝置密碼解鎖。", en: "Authenticate with Face ID, Touch ID, or device passcode to continue."),
        "authenticating": Entry(zhHans: "正在验证…", zhHant: "正在驗證…", en: "Authenticating…"),
        "unlock": Entry(zhHans: "解锁", zhHant: "解鎖", en: "Unlock"),

        // QA P0+P1+P2 additions
        "searchSimilarGalleries": Entry(zhHans: "搜索相似画廊", zhHant: "搜尋相似畫廊", en: "Search Similar Galleries"),
        "shareGalleryLink": Entry(zhHans: "分享画廊链接", zhHant: "分享畫廊連結", en: "Share Gallery Link"),
        "copyGalleryLink": Entry(zhHans: "复制画廊链接", zhHant: "複製畫廊連結", en: "Copy Gallery Link"),
        "copiedGalleryLink": Entry(zhHans: "已复制画廊链接", zhHant: "已複製畫廊連結", en: "Copied gallery link"),
        "downloadArchiveBot": Entry(zhHans: "通过 ArchiveBot 下载归档", zhHant: "透過 ArchiveBot 下載歸檔", en: "Download Archive (ArchiveBot)"),
        "torrentsCount": Entry(zhHans: "种子", zhHant: "種子", en: "Torrents"),
        "fileSize": Entry(zhHans: "大小", zhHant: "大小", en: "Size"),
        "favoritedCount": Entry(zhHans: "收藏数", zhHant: "收藏數", en: "Favorites"),
        "editedAt": Entry(zhHans: "编辑于", zhHant: "編輯於", en: "Edited"),
        "favoriteAdded": Entry(zhHans: "已加入收藏", zhHant: "已加入收藏", en: "Added to favorites"),
        "favoriteRemoved": Entry(zhHans: "已取消收藏", zhHant: "已取消收藏", en: "Removed from favorites"),
        "favoriteFailed": Entry(zhHans: "收藏操作失败", zhHant: "收藏操作失敗", en: "Favorite failed"),
        "ratedGallery": Entry(zhHans: "已评分", zhHant: "已評分", en: "Rated"),
        "ratingFailed": Entry(zhHans: "评分失败", zhHant: "評分失敗", en: "Rating failed"),
        "downloadStarted": Entry(zhHans: "已开始下载", zhHant: "已開始下載", en: "Download started"),
        "archive": Entry(zhHans: "归档", zhHant: "歸檔", en: "Archive"),
        "archiveDownloadStarted": Entry(zhHans: "已开始归档下载", zhHant: "已開始歸檔下載", en: "Archive download started"),
        "downloadFailed": Entry(zhHans: "下载启动失败", zhHant: "下載啟動失敗", en: "Download failed"),
        "loadingMoreThumbnails": Entry(zhHans: "正在加载更多缩略图…", zhHant: "正在載入更多縮圖…", en: "Loading more thumbnails…"),
        "loginRequired": Entry(zhHans: "请先登录 E-Hentai 账号", zhHant: "請先登入 E-Hentai 帳號", en: "Please sign in to your E-Hentai account first"),
        "archiveBotNotConfigured": Entry(zhHans: "归档机器人未配置", zhHant: "歸檔機器人未設定", en: "Archive Bot is not configured"),
        "alreadyInDownloads": Entry(zhHans: "已在下载队列中", zhHant: "已在下載佇列中", en: "Already in downloads"),
        "inpaintingDetector": Entry(zhHans: "文字擦除检测器", zhHant: "文字擦除偵測器", en: "Text Erasure Detector"),
        "inpaintingDetectorCtd": Entry(zhHans: "Comic Text Detector (CTD)", zhHant: "Comic Text Detector (CTD)", en: "Comic Text Detector (CTD)"),
        "inpaintingDetectorPpocrDet": Entry(zhHans: "PP-OCRv6 det small（轻量）", zhHant: "PP-OCRv6 det small（輕量）", en: "PP-OCRv6 det small (Lightweight)"),
        "inpaintingDetectorPpocrDetHint": Entry(zhHans: "体积约 9.9 MB（Apache-2.0），适合白底对话框；若已下载 PP-OCRv6 small OCR 可直接复用。", zhHant: "體積約 9.9 MB（Apache-2.0），適合白底對話框；若已下載 PP-OCRv6 small OCR 可直接復用。", en: "Compact ~9.9 MB (Apache-2.0) for speech bubbles; reuses installed PP-OCRv6 small OCR weights."),
        "commentPosted": Entry(zhHans: "评论已发布", zhHant: "評論已發布", en: "Comment posted"),
        "commentFailed": Entry(zhHans: "评论发布失败", zhHant: "評論發布失敗", en: "Failed to post comment"),
        "voteFailed": Entry(zhHans: "投票失败", zhHant: "投票失敗", en: "Vote failed"),
        "allFavorites": Entry(zhHans: "全部收藏", zhHant: "全部收藏", en: "All Favorites"),
        "pauseAll": Entry(zhHans: "全部暂停", zhHant: "全部暫停", en: "Pause All"),
        "resumeAll": Entry(zhHans: "全部继续", zhHant: "全部繼續", en: "Resume All"),
        "pausedAllDownloads": Entry(zhHans: "已暂停全部下载", zhHant: "已暫停全部下載", en: "Paused all downloads"),
        "resumedAllDownloads": Entry(zhHans: "已继续全部下载", zhHant: "已繼續全部下載", en: "Resumed all downloads"),
        "repairBrokenImages": Entry(zhHans: "重新下载损坏的图片", zhHant: "重新下載損毀的圖片", en: "Re-download broken images"),
        "noBrokenImages": Entry(zhHans: "未发现损坏的图片", zhHant: "未發現損毀的圖片", en: "No broken images found"),
        "queuedBrokenImages": Entry(zhHans: "已将 @count 张图片加入重新下载队列", zhHant: "已將 @count 張圖片加入重新下載佇列", en: "Queued @count images for re-download"),
        "readerBackground": Entry(zhHans: "阅读器背景", zhHant: "閱讀器背景", en: "Reader background"),
        "readerBackground_black": Entry(zhHans: "黑色", zhHant: "黑色", en: "Black"),
        "readerBackground_darkGrey": Entry(zhHans: "深灰色", zhHant: "深灰色", en: "Dark gray"),
        "readerBackground_white": Entry(zhHans: "白色", zhHant: "白色", en: "White"),
        "doubleTapZoomScale": Entry(zhHans: "双击缩放倍率", zhHant: "點兩下縮放倍率", en: "Double-tap zoom"),
        "enableSwipePageTurnAnimation": Entry(zhHans: "滑动翻页跟随手指", zhHant: "滑動翻頁跟隨手指", en: "Follow finger while swiping"),
        "reloadCurrentImage": Entry(zhHans: "重新加载当前页图片", zhHant: "重新載入目前頁面的圖片", en: "Reload current page image"),
        "includeSearchTag": Entry(zhHans: "包含标签", zhHant: "包含標籤", en: "Include tag"),
        "excludeSearchTag": Entry(zhHans: "排除标签", zhHant: "排除標籤", en: "Exclude tag"),
        "editSearchFilters": Entry(zhHans: "编辑搜索筛选条件", zhHant: "編輯搜尋篩選條件", en: "Edit search filters"),
        "onlySearchExpungedGalleries": Entry(zhHans: "仅搜索已删除画廊", zhHant: "僅搜尋已刪除畫廊", en: "Only search expunged galleries"),
        "useSearchFilters": Entry(zhHans: "启用搜索筛选条件", zhHant: "啟用搜尋篩選條件", en: "Use search filters"),
        "readingProgressFilter": Entry(zhHans: "按阅读进度筛选", zhHant: "依閱讀進度篩選", en: "Filter by reading progress"),
        "downloadReadFilter_all": Entry(zhHans: "所有画廊", zhHant: "所有畫廊", en: "All galleries"),
        "downloadReadFilter_read": Entry(zhHans: "已开始阅读", zhHant: "已開始閱讀", en: "Started reading"),
        "downloadReadFilter_unread": Entry(zhHans: "未读", zhHant: "未讀", en: "Unread"),
        "sort": Entry(zhHans: "排序", zhHant: "排序", en: "Sort"),
        "sortByName": Entry(zhHans: "名称", zhHant: "名稱", en: "Name"),
        "sortByLastModified": Entry(zhHans: "最后修改时间", zhHant: "最後修改時間", en: "Last modified"),
        "switchToLightTheme": Entry(zhHans: "切换到浅色模式", zhHant: "切換到淺色模式", en: "Switch to light mode"),
        "switchToDarkTheme": Entry(zhHans: "切换到深色模式", zhHant: "切換到深色模式", en: "Switch to dark mode"),
        "singleImageSavePath": Entry(zhHans: "单张图片保存路径", zhHant: "單張圖片儲存路徑", en: "Single Image Save Path"),
        "invalidPath": Entry(zhHans: "无法写入此文件夹", zhHant: "無法寫入此資料夾", en: "The directory is not writable"),
        "ok": Entry(zhHans: "确定", zhHant: "確定", en: "OK"),
        "enablePageTurnAnime": Entry(zhHans: "翻页动画", zhHant: "翻頁動畫", en: "Page turn animation"),
        "sortBy": Entry(zhHans: "排序方式", zhHant: "排序方式", en: "Sort By"),
        "sortNewest": Entry(zhHans: "最新添加", zhHant: "最新新增", en: "Newest First"),
        "sortTitle": Entry(zhHans: "按标题", zhHant: "按標題", en: "By Title"),
        "sortPages": Entry(zhHans: "按页数", zhHant: "按頁數", en: "By Page Count"),
        "scanLocalGalleries": Entry(zhHans: "扫描本地画廊", zhHant: "掃描本地畫廊", en: "Scan Local Galleries"),
        "scanningLocalGalleries": Entry(zhHans: "正在扫描本地画廊…", zhHant: "正在掃描本地畫廊…", en: "Scanning local galleries…"),
        "scannedLocalCount": Entry(zhHans: "已扫描本地画廊", zhHant: "已掃描本地畫廊", en: "Scanned local galleries"),
        "confirmDeleteTitle": Entry(zhHans: "确认删除下载？", zhHant: "確認刪除下載？", en: "Delete Download?"),
        "confirmDeleteMessage": Entry(zhHans: "将同时移除该画廊的本地文件，此操作不可撤销。", zhHant: "將同時移除該畫廊的本地檔案，此操作不可復原。", en: "Local files for this item will be removed. This cannot be undone."),
        "deletedDownload": Entry(zhHans: "已删除下载", zhHant: "已刪除下載", en: "Download deleted"),
        "aiTranslatingPage": Entry(zhHans: "AI 翻译中…", zhHant: "AI 翻譯中…", en: "AI Translating…"),
        "aiSuperResProcessing": Entry(zhHans: "AI 超分中…", zhHant: "AI 超分中…", en: "AI Super-Res…"),
        "aiProcessingPage": Entry(zhHans: "AI 处理中…", zhHant: "AI 處理中…", en: "AI Processing…"),
        "shareCurrentPage": Entry(zhHans: "分享当前页", zhHant: "分享目前頁", en: "Share Current Page"),
        "saveImageToPhotos": Entry(zhHans: "保存图片", zhHant: "儲存圖片", en: "Save Image"),
        "savedImageToPhotos": Entry(zhHans: "已保存到相册", zhHant: "已儲存至相簿", en: "Saved to Photos"),
        "saveImageFailed": Entry(zhHans: "保存图片失败", zhHant: "儲存圖片失敗", en: "Failed to save image"),
        "bookmarkAdded": Entry(zhHans: "已添加书签", zhHant: "已新增書籤", en: "Bookmark added"),
        "bookmarkRemoved": Entry(zhHans: "已移除书签", zhHant: "已移除書籤", en: "Bookmark removed"),
        "bookmarkFailed": Entry(zhHans: "书签操作失败", zhHant: "書籤操作失敗", en: "Bookmark failed"),
        "statusDownloading": Entry(zhHans: "下载中", zhHant: "下載中", en: "Downloading"),
        "statusPaused": Entry(zhHans: "已暂停", zhHant: "已暫停", en: "Paused"),
        "statusDownloaded": Entry(zhHans: "已完成", zhHant: "已完成", en: "Completed"),
        "statusFailed": Entry(zhHans: "失败", zhHant: "失敗", en: "Failed"),
        "statusUnlocking": Entry(zhHans: "解锁中", zhHant: "解鎖中", en: "Unlocking"),
        "statusPending": Entry(zhHans: "等待中", zhHant: "等待中", en: "Pending"),
        "coverDecodeOptimization": Entry(zhHans: "封面异步解码优化", zhHant: "封面非同步解碼最佳化", en: "Cover Decode Optimization"),
        "coverDecodeOptimizationHint": Entry(zhHans: "启用后台硬件解码与内存复用，减少列表滑动掉帧。", zhHant: "啟用背景硬體解碼與記憶體複用，減少列表滑動掉幀。", en: "Uses off-main-thread hardware decode and caching to keep scrolling smooth."),
        "deleteQuickSearchFailed": Entry(zhHans: "删除快速搜索失败", zhHant: "刪除快速搜尋失敗", en: "Failed to delete quick search"),

        // QA Round-2 Polish + Full 8-Capability LAN Sharing
        "memberFallback": Entry(zhHans: "成员", zhHant: "成員", en: "Member"),
        "signedOut": Entry(zhHans: "已退出登录", zhHant: "已登出", en: "Signed out"),
        "logoutFailed": Entry(zhHans: "退出登录失败", zhHant: "登出失敗", en: "Logout failed"),
        "invalidCookiePairs": Entry(zhHans: "未检测到有效的 name=value Cookie 对。", zhHant: "未偵測到有效的 name=value Cookie 對。", en: "No valid name=value cookie pairs found."),
        "signedInAs": Entry(zhHans: "已登录为", zhHant: "已登入為", en: "Signed in as"),
        "cookieLoginRejected": Entry(zhHans: "Cookie 登录被拒绝。", zhHant: "Cookie 登入被拒絕。", en: "Cookie login rejected."),
        "importFailed": Entry(zhHans: "导入失败", zhHant: "匯入失敗", en: "Import failed"),
        "botTypeCustom": Entry(zhHans: "自定义 API", zhHant: "自訂 API", en: "Custom API"),
        "botTypeBot": Entry(zhHans: "H@H / ArchiveBot", zhHant: "H@H / ArchiveBot", en: "H@H / ArchiveBot"),
        "lanShareTranslationResults": Entry(zhHans: "共享 AI 翻译结果缓存", zhHant: "共享 AI 翻譯結果快取", en: "Share AI Translation Cache"),
        "lanShareTranslationCompute": Entry(zhHans: "作为 AI 翻译算力节点", zhHant: "作為 AI 翻譯算力節點", en: "Translation Compute Node"),
        "lanShareOcrCompute": Entry(zhHans: "作为 OCR 算力节点", zhHant: "作為 OCR 算力節點", en: "OCR Compute Node"),
        "lanShareLoginState": Entry(zhHans: "共享登录态 / Cookie", zhHant: "共享登入態 / Cookie", en: "Share Login / Cookies"),
        "lanShareApplicationHistory": Entry(zhHans: "同步历史·进度·书签·搜索与屏蔽规则", zhHant: "同步歷史·進度·書籤·搜尋與封鎖規則", en: "Sync History, Progress, Bookmarks & Rules"),
        "lanShareApplicationSettings": Entry(zhHans: "同步应用设置", zhHant: "同步應用設定", en: "Sync App Settings"),
        "lanPermTranslationResults": Entry(zhHans: "AI 翻译缓存", zhHant: "AI 翻譯快取", en: "Translation Cache"),
        "lanPermTranslationCompute": Entry(zhHans: "翻译算力", zhHant: "翻譯算力", en: "Translation Compute"),
        "lanPermOcrCompute": Entry(zhHans: "OCR 算力", zhHant: "OCR 算力", en: "OCR Compute"),
        "lanPermLoginState": Entry(zhHans: "登录态", zhHant: "登入態", en: "Login State"),
        "lanPermApplicationHistory": Entry(zhHans: "历史/进度/规则", zhHant: "歷史/進度/規則", en: "History & Rules"),
        "lanPermApplicationSettings": Entry(zhHans: "应用设置", zhHant: "應用設定", en: "App Settings"),
        "noResults": Entry(zhHans: "未识别到文字", zhHant: "未辨識到文字", en: "No Text Recognized"),
        "preferBotSource": Entry(zhHans: "归档下载优先使用 Bot 源", zhHant: "歸檔下載優先使用 Bot 源", en: "Prefer ArchiveBot Source"),
        "translateBatchCount": Entry(zhHans: "单次翻译页数", zhHant: "單次翻譯頁數", en: "Pages per Translate"),
        "translatingProgress": Entry(zhHans: "正在翻译", zhHant: "正在翻譯", en: "Translating"),
        "translationHidden": Entry(zhHans: "已隐藏译文", zhHant: "已隱藏譯文", en: "Translation hidden"),
        "translationShown": Entry(zhHans: "已显示译文", zhHant: "已顯示譯文", en: "Translation shown"),
        "translationFailed": Entry(zhHans: "图像翻译失败，请检查配置后重试。", zhHant: "影像翻譯失敗，請檢查設定後重試。", en: "Image translation failed. Check the settings and retry."),
        "translationNeedsAPI": Entry(zhHans: "请填写翻译 API 地址、模型和密钥。", zhHant: "請填寫翻譯 API 位址、模型和金鑰。", en: "Set the translation API endpoint, model, and key."),
        "translationNeedsOCR": Entry(zhHans: "OCR 未就绪，请下载所选 OCR 模型或切换识别引擎。", zhHant: "OCR 尚未就緒，請下載所選 OCR 模型或切換辨識引擎。", en: "Download the selected OCR model or choose another OCR engine."),
        "translationNeedsModel": Entry(zhHans: "翻译引擎未就绪，请检查所选模型和推理后端。", zhHant: "翻譯引擎尚未就緒，請檢查所選模型和推論後端。", en: "Check the selected translation model and inference backend."),
        "translationAppleUnavailable": Entry(zhHans: "此设备或语言组合无法使用 Apple 翻译。", zhHant: "此裝置或語言組合無法使用 Apple 翻譯。", en: "Apple Translation is unavailable for this device or language pair."),
        "translationAppleNotInstalled": Entry(zhHans: "请先下载 Apple 翻译所需的语言。", zhHant: "請先下載 Apple 翻譯所需的語言。", en: "Download the required languages for Apple Translation."),
        "translationTimedOut": Entry(zhHans: "图像翻译超时，请重试。", zhHant: "影像翻譯逾時，請重試。", en: "Image translation timed out. Try again."),
        "translationNoText": Entry(zhHans: "此页未找到可翻译的文字。", zhHant: "此頁未找到可翻譯的文字。", en: "No translatable text was found on this page."),
        "translationRepairFallback": Entry(zhHans: "背景修复不可用，已显示翻译文字覆盖层。请检查修复模型。", zhHant: "背景修復無法使用，已顯示翻譯文字覆蓋層。請檢查修復模型。", en: "Background repair was unavailable. Showing translated overlays. Check the repair models."),
        "lanReaderUnavailable": Entry(zhHans: "无法从局域网设备读取内容，请检查连接和下载共享权限。", zhHant: "無法從區域網路裝置讀取內容，請檢查連線和下載分享權限。", en: "Could not read from the LAN device. Check its connection and download sharing permissions."),
        "translationSettingsSaveFailed": Entry(zhHans: "无法保存图像翻译设置。", zhHant: "無法儲存影像翻譯設定。", en: "Could not save image translation settings."),
        "translationAPIKey": Entry(zhHans: "API 密钥", zhHant: "API 金鑰", en: "API key"),
        "translationClearAPIKey": Entry(zhHans: "移除已保存的 API 密钥", zhHant: "移除已儲存的 API 金鑰", en: "Remove saved API key"),
        "translationBatchDone": Entry(zhHans: "翻译完成", zhHant: "翻譯完成", en: "Translation complete"),
        "checkUpdate": Entry(zhHans: "检查更新", zhHant: "檢查更新", en: "Check for Updates"),
        "checkingUpdate": Entry(zhHans: "正在检查更新…", zhHant: "正在檢查更新…", en: "Checking for updates…"),
        "alreadyLatestVersion": Entry(zhHans: "当前已是最新版本", zhHant: "目前已是最新版本", en: "Already up to date"),
        "checkUpdateFailed": Entry(zhHans: "检查更新失败", zhHant: "檢查更新失敗", en: "Failed to check for updates"),
        "openReleasesPage": Entry(zhHans: "前往下载页", zhHant: "前往下載頁", en: "Open Releases Page"),
        "lockNow": Entry(zhHans: "立即锁定", zhHant: "立即鎖定", en: "Lock Now"),
    ]

    public func downloadStatus(_ raw: String) -> String {
        switch raw.lowercased() {
        case "downloading", "parsingdownloadurl", "downloadingimages":
            return t("statusDownloading")
        case "paused":
            return t("statusPaused")
        case "downloaded", "completed":
            return t("statusDownloaded")
        case "downloadfailed", "failed", "error", "needreunlock":
            return t("statusFailed")
        case "unlocking":
            return t("statusUnlocking")
        case "none", "pending", "waiting":
            return t("statusPending")
        default:
            return raw
        }
    }
}

extension JHL10n {
    static func translationStatusKey(_ code: String) -> String {
        switch code {
        case "TRANSLATOR_NOT_CONFIGURED", "API_CONFIGURATION_REQUIRED": "translationNeedsAPI"
        case "OCR_NOT_CONFIGURED", "OCR_UNSUPPORTED_PLATFORM": "translationNeedsOCR"
        case "ENGINE_NOT_READY": "translationNeedsModel"
        case "TRANSLATION_UNAVAILABLE", "UNSUPPORTED_COMBINATION": "translationAppleUnavailable"
        case "TRANSLATION_NOT_INSTALLED": "translationAppleNotInstalled"
        case "TRANSLATION_TIMEOUT", "OCR_TIMEOUT", "IMAGE_DOWNLOAD_TIMEOUT": "translationTimedOut"
        case "NO_TEXT": "translationNoText"
        case "INPAINT_FALLBACK": "translationRepairFallback"
        default: "translationFailed"
        }
    }
}
