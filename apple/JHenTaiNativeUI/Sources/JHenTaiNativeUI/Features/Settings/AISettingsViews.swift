import SwiftUI

/// Dart `ModelType` wire mapping. Persisted value is `ModelType.values` index
/// (`ESRGAN` = 0, `ESRGAN_ANIME` = 1, `CUGAN` = 2), not the picker row order.
enum SuperResolutionModelType: String, CaseIterable, Sendable {
    case ESRGAN
    case ESRGAN_ANIME
    case CUGAN

    var persistedIndex: Int {
        switch self {
        case .ESRGAN: 0
        case .ESRGAN_ANIME: 1
        case .CUGAN: 2
        }
    }

    static func fromPersistedIndex(_ index: Int) -> SuperResolutionModelType {
        allCases.first { $0.persistedIndex == index } ?? .CUGAN
    }

    var title: String {
        switch self {
        case .ESRGAN: "Real-ESRGAN"
        case .ESRGAN_ANIME: "Real-ESRGAN Anime"
        case .CUGAN: "Real-CUGAN"
        }
    }

    /// Dart `SuperResolutionEngine.ncnnVulkan` is the persisted default.
    static let defaultEngine = "ncnnVulkan"
}

/// Progressive-disclosure Inference Backend settings mirroring Flutter's `setting_inference_page.dart`.
@available(iOS 26.0, macOS 26.0, *)
public struct InferenceSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var status: AIStatusDTO = .empty
    @State private var models: [AIModelItemDTO] = []
    @State private var isLoading = true
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        let currentMode = status.inference["mode"]?.stringValue ?? "auto"
        let ocrInstalled = models.contains { $0.area == "ocr" && $0.isInstalled }
        let srInstalled = models.contains { $0.area == "superResolution" && $0.isInstalled }

        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadStatus() } }
                }
            }
            // Section 1 — Run Mode
            Section(l10n.t("runMode")) {
                Picker(
                    l10n.t("inferenceBackendMode"),
                    selection: stringBinding("mode", defaultValue: "auto")
                ) {
                    Text(l10n.t("backendModeAuto")).tag("auto")
                    Text(l10n.t("backendModeManual")).tag("manual")
                    Text(l10n.t("backendModeCPU")).tag("cpu")
                }
                .pickerStyle(.segmented)
            }

            // Section 2 — Preferred Backend (ONLY when manual)
            if currentMode == "manual" {
                Section(l10n.t("preferredBackend")) {
                    Picker(
                        l10n.t("preferredBackend"),
                        selection: stringBinding("preferredBackend", defaultValue: "coreml")
                    ) {
                        Text(l10n.t("backendModeAuto")).tag("auto")
                        Text("Apple CoreML").tag("coreml")
                        Text("XNNPACK").tag("xnnpack")
                        Text("CPU").tag("cpu")
                    }
                }
            }

            // Section 3 — Device & Backend Detection
            Section(l10n.t("deviceAndBackendDetection")) {
                LabeledContent(
                    l10n.t("detectedDevice"),
                    value: status.inference["detectedDeviceLabel"]?.stringValue ?? "Apple Silicon"
                )
                LabeledContent(
                    l10n.t("ocrBackend"),
                    value: currentMode == "cpu" ? "CPU" : "Apple CoreML"
                )
                LabeledContent(
                    l10n.t("srBackend"),
                    value: currentMode == "cpu" ? "CPU" : "Apple CoreML"
                )
                Toggle(
                    l10n.t("enableCpuFallback"),
                    isOn: boolBinding("enableCpuFallback", defaultValue: true)
                )
            }

            // Section 4 — Models & Feature Entry Links
            Section(l10n.t("modelsAndFeatures")) {
                NavigationLink {
                    ImageTranslationSettingsView(client: client, values: $status.imageTranslation)
                } label: {
                    HStack {
                        Label(l10n.t("aiImageTranslation"), systemImage: "translate")
                        Spacer()
                        Text(ocrInstalled ? l10n.t("modelInstalled") : l10n.t("modelNotInstalled"))
                            .font(.caption)
                            .foregroundStyle(ocrInstalled ? .green : .secondary)
                    }
                }

                NavigationLink {
                    SuperResolutionSettingsView(client: client, values: $status.superResolution)
                } label: {
                    HStack {
                        Label(l10n.t("superResolution"), systemImage: "wand.and.stars")
                        Spacer()
                        Text(srInstalled ? l10n.t("modelInstalled") : l10n.t("modelNotInstalled"))
                            .font(.caption)
                            .foregroundStyle(srInstalled ? .green : .secondary)
                    }
                }
            }
        }
        .navigationTitle(l10n.t("aiTranslationSuperRes"))
        .overlay {
            if isLoading && status == .empty {
                ProgressView(l10n.t("loading"))
            }
        }
        .task { await loadStatus() }
    }

    private func loadStatus() async {
        defer { isLoading = false }
        do {
            status = try await client.getAIStatus()
            models = try await client.listAIModels()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { status.inference[key]?.stringValue ?? defaultValue },
            set: { next in
                let previous = status.inference[key]
                SettingsWrite.commit(
                    client: client,
                    apply: { status.inference[key] = .string(next) },
                    restore: { status.inference[key] = previous },
                    save: { try await client.updateAIConfig(area: "inference", values: [key: .string(next)]) }
                )
            }
        )
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { status.inference[key]?.boolValue ?? defaultValue },
            set: { next in
                let previous = status.inference[key]
                SettingsWrite.commit(
                    client: client,
                    apply: { status.inference[key] = .bool(next) },
                    restore: { status.inference[key] = previous },
                    save: { try await client.updateAIConfig(area: "inference", values: [key: .bool(next)]) }
                )
            }
        )
    }
}

/// Progressive-disclosure AI Image Translation settings mirroring Flutter's `setting_image_translation_page.dart`.
@available(iOS 26.0, macOS 26.0, *)
public struct ImageTranslationSettingsView: View {
    private static let defaultOcrEngine = "appleLiveText"
    private static let defaultTranslatorEngine = "appleOnDevice"

    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    @State private var models: [AIModelItemDTO] = []
    @State private var apiEndpoint: String = ""
    @State private var apiModel: String = ""
    @State private var apiKey: String = ""
    @State private var isSavingAPI: Bool = false
    @State private var configSaveTask: Task<Void, Never>?
    @State private var modelsLoadError: String?

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    public var body: some View {
        let l10n = client.l10n
        let ocrEngine = values["ocrEngine"]?.stringValue ?? Self.defaultOcrEngine
        let translatorEngine = values["translatorEngine"]?.stringValue ?? Self.defaultTranslatorEngine
        let displayMode = values["imageProcessingDisplayMode"]?.stringValue ?? "overlay"
        let bubbleEnabled = values["enableBubbleDetection"]?.boolValue ?? true

        JHSettingsForm {
            // Section 1 — Text Recognition (OCR)
            Section(l10n.t("ocrSectionTitle")) {
                Toggle(
                    l10n.t("enableBubbleDetection"),
                    isOn: boolBinding("enableBubbleDetection", defaultValue: true)
                )

                if bubbleEnabled {
                    let bubbleModels = models.filter {
                        $0.id.lowercased().contains("bubble") || $0.id.lowercased().contains("yolo")
                    }
                    ForEach(bubbleModels) { model in
                        AIModelInlineRow(client: client, model: model) {
                            await reloadModels()
                        }
                    }
                }

                Picker(
                    l10n.t("ocrEngine"),
                    selection: stringBinding("ocrEngine", defaultValue: Self.defaultOcrEngine)
                ) {
                    Text(l10n.t("ocrAppleLiveText")).tag("appleLiveText")
                    Text(l10n.t("ocrOnnx")).tag("onnx")
                    Text(l10n.t("ocrMangaOcr")).tag("mangaOcr")
                }

                if ocrEngine == "appleLiveText" {
                    Picker(
                        l10n.t("sourceLanguage"),
                        selection: stringBinding("appleLiveTextLanguage", defaultValue: "auto")
                    ) {
                        Text(l10n.t("sourceLangAuto")).tag("auto")
                        Text("日本語").tag("ja-JP")
                        Text("English").tag("en-US")
                        Text("日本語 + English").tag("ja-JP,en-US")
                        Text("简体中文").tag("zh-Hans")
                        Text("繁體中文").tag("zh-Hant")
                        Text("한국어").tag("ko-KR")
                        if let language = values["appleLiveTextLanguage"]?.stringValue,
                           !["auto", "ja-JP", "en-US", "ja-JP,en-US", "zh-Hans", "zh-Hant", "ko-KR"].contains(language) {
                            Text(language).tag(language)
                        }
                    }
                } else if ocrEngine == "onnx" || ocrEngine == "mangaOcr" {
                    let ocrModels = models.filter { $0.area == "ocr" }
                    if ocrEngine == "onnx", let selected = values["onnxModelId"]?.stringValue, !ocrModels.isEmpty {
                        Picker(l10n.t("modelName"), selection: stringBinding("onnxModelId", defaultValue: selected)) {
                            if !ocrModels.contains(where: { $0.id == selected }) { Text(selected).tag(selected) }
                            ForEach(ocrModels) { Text($0.name).tag($0.id) }
                        }
                    }
                    ForEach(ocrModels) { model in
                        AIModelInlineRow(client: client, model: model) {
                            await reloadModels()
                        }
                    }
                }
            }

            // Section 2 — Text Translation (strictly progressive by selected engine)
            Section(l10n.t("textTranslationSection")) {
                Picker(
                    l10n.t("translatorEngine"),
                    selection: stringBinding("translatorEngine", defaultValue: Self.defaultTranslatorEngine)
                ) {
                    Text(l10n.t("translatorAppleOnDevice")).tag("appleOnDevice")
                    Text(l10n.t("translatorAPI")).tag("api")
                    Text(l10n.t("translatorLocalGguf")).tag("localGguf")
                }

                Picker(
                    l10n.t("targetLanguage"),
                    selection: stringBinding("targetLanguage", defaultValue: "简体中文")
                ) {
                    Text("简体中文").tag("简体中文")
                    Text("繁體中文").tag("繁體中文")
                    Text("English").tag("English")
                    Text("日本語").tag("日本語")
                    Text("한국어").tag("한국어")
                    Text("Português").tag("Português")
                    Text("Русский").tag("Русский")
                    if let target = values["targetLanguage"]?.stringValue,
                       !["简体中文", "繁體中文", "English", "日本語", "한국어", "Português", "Русский"].contains(target) {
                        Text(target).tag(target)
                    }
                }

                Toggle(
                    l10n.t("autoMergeText"),
                    isOn: boolBinding("autoMergeText", defaultValue: true)
                )
                .disabled(bubbleEnabled)

                if translatorEngine != "appleOnDevice" {
                    Picker(l10n.t("contextBatchSize"), selection: stringBinding("contextBatchSize", defaultValue: "one")) {
                        ForEach(Self.contextBatchSizes, id: \.name) { option in
                            Text(option.count.formatted()).tag(option.name)
                        }
                    }
                }

                if translatorEngine == "api" {
                    Picker(
                        l10n.t("translatorProvider"),
                        selection: stringBinding("translatorProvider", defaultValue: "openAICompatible")
                    ) {
                        Text("OpenAI").tag("openAICompatible")
                        Text("Anthropic").tag("anthropic")
                    }

                    TextField(l10n.t("apiAddress"), text: $apiEndpoint)
                    TextField(l10n.t("modelName"), text: $apiModel)
                    let hasKey = values["translatorApiKeyConfigured"]?.boolValue == true
                    SecureField(l10n.t(hasKey ? "apiKeySavedHint" : "translationAPIKey"), text: $apiKey)
                    if hasKey {
                        Button(l10n.t("translationClearAPIKey")) {
                            Task { await saveAPIConfig(clearKey: true) }
                        }
                        .disabled(isSavingAPI)
                    }

                    Toggle(
                        l10n.t("enableThinking"),
                        isOn: boolBinding("enableThinking", defaultValue: false)
                    )

                    Button {
                        Task { await saveAPIConfig() }
                    } label: {
                        if isSavingAPI {
                            ProgressView()
                        } else {
                            Text(l10n.t("saveApiConfig"))
                        }
                    }
                    .disabled(isSavingAPI)
                } else if translatorEngine == "appleOnDevice" {
                    Text(l10n.t("appleOnDeviceHint"))
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Toggle(
                        l10n.t("autoTranslateGalleryText"),
                        isOn: boolBinding("autoTranslateGalleryText", defaultValue: false)
                    )
                } else if translatorEngine == "localGguf" {
                    let localModels = models.filter { $0.area == "translation" }
                    if let modelsLoadError, localModels.isEmpty {
                        Text(modelsLoadError)
                            .font(.caption)
                            .foregroundStyle(.red)
                        Button(l10n.t("retry")) { Task { await reloadModels() } }
                    } else if localModels.isEmpty {
                        Text(l10n.t("noModelsAvailable"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        if let selected = values["localModelId"]?.stringValue {
                            Picker(l10n.t("modelName"), selection: stringBinding("localModelId", defaultValue: selected)) {
                                if !localModels.contains(where: { $0.id == selected }) { Text(selected).tag(selected) }
                                ForEach(localModels) { Text($0.name).tag($0.id) }
                            }
                        }
                        ForEach(localModels) { model in
                            AIModelInlineRow(client: client, model: model) {
                                await reloadModels()
                            }
                        }
                    }
                }
            }

            // Section 3 — Rendering & Background Inpainting
            Section(l10n.t("renderingAndInpainting")) {
                Picker(
                    l10n.t("displayMode"),
                    selection: stringBinding("imageProcessingDisplayMode", defaultValue: "overlay")
                ) {
                    Text(l10n.t("displayModeOverlay")).tag("overlay")
                    Text(l10n.t("displayModeInpaint")).tag("repairedBackgroundEmbeddedText")
                }

                if displayMode == "repairedBackgroundEmbeddedText" {
                    let inpaintingDetector = values["inpaintingDetectionEngine"]?.stringValue ?? "ctd"
                    Picker(
                        l10n.t("inpaintingDetector"),
                        selection: stringBinding("inpaintingDetectionEngine", defaultValue: "ctd")
                    ) {
                        Text(l10n.t("inpaintingDetectorCtd")).tag("ctd")
                        Text(l10n.t("inpaintingDetectorPpocrDet")).tag("ppocrV6DetSmall")
                    }

                    if inpaintingDetector == "ppocrV6DetSmall" {
                        Text(l10n.t("inpaintingDetectorPpocrDetHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    let inpaintModels = models.filter { model in
                        guard model.area == "inpaint" else { return false }
                        let id = model.id.lowercased()
                        if id.contains("migan") {
                            return true
                        }
                        if inpaintingDetector == "ppocrV6DetSmall" {
                            return id.contains("ppocr-v6-det")
                        }
                        return id.contains("comic-text-detector")
                    }
                    ForEach(inpaintModels) { model in
                        AIModelInlineRow(client: client, model: model) {
                            await reloadModels()
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("aiImageTranslation"))
        .onAppear {
            apiEndpoint = values["translatorEndpoint"]?.stringValue ?? ""
            apiModel = values["translatorModel"]?.stringValue ?? "gpt-4.1-mini"
        }
        .onChange(of: values["translatorEndpoint"]) { old, new in
            if apiEndpoint == (old?.stringValue ?? "") { apiEndpoint = new?.stringValue ?? "" }
        }
        .onChange(of: values["translatorModel"]) { old, new in
            if apiModel == (old?.stringValue ?? "gpt-4.1-mini") { apiModel = new?.stringValue ?? "gpt-4.1-mini" }
        }
        .task {
            await reloadModels()
        }
    }

    private func reloadModels() async {
        do {
            models = try await client.listAIModels()
            modelsLoadError = nil
        } catch {
            modelsLoadError = error.localizedDescription
        }
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                saveSetting(key, value: .string(next))
            }
        )
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                saveSetting(key, value: .bool(next))
            }
        )
    }

    static let contextBatchSizes: [(name: String, count: Int)] = [("one", 1), ("two", 2), ("four", 4), ("eight", 8)]

    private func saveSetting(_ key: String, value: JSONValue) {
        let previousValue = values[key]
        let previousMerge = values["autoMergeText"]
        let previousBatch = values["contextBatchSize"]
        values[key] = value
        if key == "enableBubbleDetection", value.boolValue == true { values["autoMergeText"] = .bool(true) }
        if key == "translatorEngine", value.stringValue == "appleOnDevice" { values["contextBatchSize"] = .string("one") }
        let previous = configSaveTask
        configSaveTask = Task {
            await previous?.value
            do {
                _ = try await client.updateAIConfig(area: "imageTranslation", values: [key: value])
                let engine = values["translatorEngine"]?.stringValue ?? "appleOnDevice"
                let autoTranslate = values["autoTranslateGalleryText"]?.boolValue ?? false
                let enabled = engine == "appleOnDevice" && autoTranslate
                let shouldClearCache =
                    !enabled || key == "targetLanguage" || key == "appleLiveTextLanguage"
                client.updateAutoTranslateGalleryTextEnabled(enabled, clearCache: shouldClearCache)
            } catch {
                if values[key] == value {
                    values[key] = previousValue
                    values["autoMergeText"] = previousMerge
                    values["contextBatchSize"] = previousBatch
                }
                client.showLocalToast(client.t("translationSettingsSaveFailed"))
            }
        }
    }

    private func saveAPIConfig(clearKey: Bool = false) async {
        guard !isSavingAPI else { return }
        isSavingAPI = true
        defer { isSavingAPI = false }
        var patch: [String: JSONValue] = [
            "translatorEndpoint": .string(apiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
            "translatorModel": .string(apiModel.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if clearKey {
            patch["translatorApiKey"] = .string("")
        } else if !trimmedKey.isEmpty {
            patch["translatorApiKey"] = .string(trimmedKey)
        }
        await configSaveTask?.value
        do {
            _ = try await client.updateAIConfig(area: "imageTranslation", values: patch)
            values["translatorEndpoint"] = patch["translatorEndpoint"]
            values["translatorModel"] = patch["translatorModel"]
            if clearKey || !trimmedKey.isEmpty { values["translatorApiKeyConfigured"] = .bool(!clearKey) }
            apiKey = ""
            client.showLocalToast(client.t("save"))
        } catch {
            client.showLocalToast(client.t("translationSettingsSaveFailed"))
        }
    }
}

/// Progressive-disclosure Super-Resolution settings mirroring Flutter's `setting_super_resolution_page.dart`.
@available(iOS 26.0, macOS 26.0, *)
public struct SuperResolutionSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    @State private var models: [AIModelItemDTO] = []

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    public var body: some View {
        let l10n = client.l10n
        let currentEngine = values["engine"]?.stringValue ?? SuperResolutionModelType.defaultEngine
        let selectedModel = SuperResolutionModelType.fromPersistedIndex(
            values["model"]?.intValue ?? SuperResolutionModelType.CUGAN.persistedIndex
        )

        JHSettingsForm {
            Section(l10n.t("engineAndModel")) {
                Picker(
                    l10n.t("superResEngine"),
                    selection: Binding(
                        get: { currentEngine },
                        set: { next in
                            let previous = values["engine"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["engine"] = .string(next) },
                                restore: { values["engine"] = previous },
                                save: { try await client.updateAIConfig(area: "superResolution", values: ["engine": .string(next)]) }
                            )
                        }
                    )
                ) {
                    Text(l10n.t("superResEngineVulkan")).tag("ncnnVulkan")
                    Text(l10n.t("superResEngineOnnx")).tag("onnx")
                }

                if currentEngine == "onnx" {
                    let srModels = models.filter { $0.area == "superResolution" }
                    ForEach(srModels) { model in
                        AIModelInlineRow(client: client, model: model) {
                            await reloadModels()
                        }
                    }
                } else {
                    Picker(
                        l10n.t("superResModel"),
                        selection: Binding(
                            get: { selectedModel.rawValue },
                            set: { next in
                                let resolved = SuperResolutionModelType(rawValue: next) ?? .CUGAN
                                let previous = values["model"]
                                SettingsWrite.commit(
                                    client: client,
                                    apply: { values["model"] = .int(resolved.persistedIndex) },
                                    restore: { values["model"] = previous },
                                    save: {
                                        try await client.updateAIConfig(
                                            area: "superResolution",
                                            values: ["model": .int(resolved.persistedIndex)]
                                        )
                                    }
                                )
                            }
                        )
                    ) {
                        ForEach(SuperResolutionModelType.allCases, id: \.rawValue) { model in
                            Text(model.title).tag(model.rawValue)
                        }
                    }

                    Stepper(
                        "\(l10n.t("gpuDeviceId")): \(values["gpuId"]?.intValue ?? 0)",
                        value: Binding(
                            get: { values["gpuId"]?.intValue ?? 0 },
                            set: { next in
                                let previous = values["gpuId"]
                                SettingsWrite.commit(
                                    client: client,
                                    apply: { values["gpuId"] = .int(next) },
                                    restore: { values["gpuId"] = previous },
                                    save: { try await client.updateAIConfig(area: "superResolution", values: ["gpuId": .int(next)]) }
                                )
                            }
                        ),
                        in: 0...8
                    )
                }
            }
        }
        .navigationTitle(l10n.t("superResolution"))
        .task {
            await reloadModels()
        }
    }

    private func reloadModels() async {
        do {
            models = try await client.listAIModels()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}

/// Inline AI model download/progress/delete card used progressively inside each AI settings section.
@available(iOS 26.0, macOS 26.0, *)
public struct AIModelInlineRow: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let model: AIModelItemDTO
    public let onMutated: () async -> Void

    public init(client: JHenTaiBridgeClient, model: AIModelItemDTO, onMutated: @escaping () async -> Void) {
        self.client = client
        self.model = model
        self.onMutated = onMutated
    }

    public var body: some View {
        let l10n = client.l10n
        let live = client.aiModelProgress["\(model.area):\(model.id)"]
        let isInstalled = (live?.status == "installed") || (live == nil && model.isInstalled)
        let isDownloading = (live?.status == "downloading") || (live == nil && model.isDownloading)
        let progress = live?.progress ?? model.progress

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                        .font(.subheadline.weight(.semibold))
                    HStack(spacing: 6) {
                        Text(isInstalled ? l10n.t("modelInstalled") : (isDownloading ? l10n.t("modelDownloading") : l10n.t("modelNotInstalled")))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isInstalled ? .green : (isDownloading ? .blue : .secondary))
                        if let size = model.sizeLabel, !size.isEmpty {
                            Text("· \(size)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer()

                if isDownloading {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else if isInstalled {
                    Button(l10n.t("modelDeleteAction"), role: .destructive) {
                        Task {
                            do {
                                _ = try await client.deleteAIModel(id: model.id, area: model.area)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await onMutated()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button(l10n.t("modelDownloadAction")) {
                        Task {
                            do {
                                _ = try await client.downloadAIModel(id: model.id, area: model.area)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await onMutated()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if isDownloading {
                ProgressView(value: min(1.0, max(0.0, progress)))
            }

            if let err = live?.error, live?.status == "failed", !err.isEmpty {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 2)
    }
}
