import SwiftUI

/// Progressive-disclosure Inference Backend settings mirroring Flutter's `setting_inference_page.dart`.
@available(iOS 26.0, macOS 26.0, *)
public struct InferenceSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var status: AIStatusDTO = .empty
    @State private var models: [AIModelItemDTO] = []
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        let currentMode = status.inference["mode"]?.stringValue ?? "auto"
        let ocrInstalled = models.contains { $0.area == "ocr" && $0.isInstalled }
        let srInstalled = models.contains { $0.area == "superResolution" && $0.isInstalled }

        JHSettingsForm {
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
        .task {
            defer { isLoading = false }
            if let loaded = try? await client.getAIStatus() {
                status = loaded
            }
            models = (try? await client.listAIModels()) ?? []
        }
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { status.inference[key]?.stringValue ?? defaultValue },
            set: { next in
                status.inference[key] = .string(next)
                Task { _ = try? await client.updateAIConfig(area: "inference", values: [key: .string(next)]) }
            }
        )
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { status.inference[key]?.boolValue ?? defaultValue },
            set: { next in
                status.inference[key] = .bool(next)
                Task { _ = try? await client.updateAIConfig(area: "inference", values: [key: .bool(next)]) }
            }
        )
    }
}

/// Progressive-disclosure AI Image Translation settings mirroring Flutter's `setting_image_translation_page.dart`.
@available(iOS 26.0, macOS 26.0, *)
public struct ImageTranslationSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    @State private var models: [AIModelItemDTO] = []
    @State private var apiEndpoint: String = ""
    @State private var apiModel: String = ""
    @State private var apiKey: String = ""
    @State private var isSavingAPI: Bool = false

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    public var body: some View {
        let l10n = client.l10n
        let ocrEngine = values["ocrEngine"]?.stringValue ?? "appleLiveText"
        let translatorEngine = values["translatorEngine"]?.stringValue ?? "api"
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
                    selection: stringBinding("ocrEngine", defaultValue: "appleLiveText")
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
                        Text("日本語").tag("ja")
                        Text("English").tag("en")
                        Text("简体中文").tag("zh-Hans")
                        Text("繁體中文").tag("zh-Hant")
                        Text("한국어").tag("ko")
                    }
                } else if ocrEngine == "onnx" {
                    let ocrModels = models.filter { $0.area == "ocr" }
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
                    selection: stringBinding("translatorEngine", defaultValue: "api")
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
                }

                Toggle(
                    l10n.t("autoMergeText"),
                    isOn: boolBinding("autoMergeText", defaultValue: true)
                )

                Stepper(
                    "\(l10n.t("contextBatchSize")): \(values["contextBatchSize"]?.intValue ?? 1)",
                    value: intBinding("contextBatchSize", defaultValue: 1),
                    in: 1...8
                )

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
                    SecureField("API Key", text: $apiKey)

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
                    if localModels.isEmpty {
                        Text(l10n.t("noModelsAvailable"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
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
                    let inpaintModels = models.filter { $0.area == "inpaint" }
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
        .task {
            await reloadModels()
        }
    }

    private func reloadModels() async {
        models = (try? await client.listAIModels()) ?? []
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                values[key] = .string(next)
                Task { _ = try? await client.updateAIConfig(area: "imageTranslation", values: [key: .string(next)]) }
            }
        )
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                values[key] = .bool(next)
                Task { _ = try? await client.updateAIConfig(area: "imageTranslation", values: [key: .bool(next)]) }
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                values[key] = .int(next)
                Task { _ = try? await client.updateAIConfig(area: "imageTranslation", values: [key: .int(next)]) }
            }
        )
    }

    private func saveAPIConfig() async {
        isSavingAPI = true
        defer { isSavingAPI = false }
        var patch: [String: JSONValue] = [
            "translatorEndpoint": .string(apiEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
            "translatorModel": .string(apiModel.trimmingCharacters(in: .whitespacesAndNewlines)),
        ]
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedKey.isEmpty {
            patch["translatorApiKey"] = .string(trimmedKey)
        }
        values["translatorEndpoint"] = patch["translatorEndpoint"]
        values["translatorModel"] = patch["translatorModel"]
        do {
            _ = try await client.updateAIConfig(area: "imageTranslation", values: patch)
            apiKey = ""
            client.showLocalToast(client.t("save"))
        } catch {
            client.showLocalToast(error.localizedDescription)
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
        let currentEngine = values["engine"]?.stringValue ?? "onnx"

        JHSettingsForm {
            Section(l10n.t("engineAndModel")) {
                Picker(
                    l10n.t("superResEngine"),
                    selection: Binding(
                        get: { currentEngine },
                        set: { next in
                            values["engine"] = .string(next)
                            Task { _ = try? await client.updateAIConfig(area: "superResolution", values: ["engine": .string(next)]) }
                        }
                    )
                ) {
                    Text(l10n.t("superResEngineOnnx")).tag("onnx")
                    #if os(macOS)
                    Text(l10n.t("superResEngineVulkan")).tag("ncnnVulkan")
                    #endif
                }

                if currentEngine == "onnx" {
                    let srModels = models.filter { $0.area == "superResolution" }
                    ForEach(srModels) { model in
                        AIModelInlineRow(client: client, model: model) {
                            models = (try? await client.listAIModels()) ?? []
                        }
                    }
                } else {
                    Picker(
                        l10n.t("superResModel"),
                        selection: Binding(
                            get: { values["model"]?.intValue ?? 0 },
                            set: { next in
                                values["model"] = .int(next)
                                Task { _ = try? await client.updateAIConfig(area: "superResolution", values: ["model": .int(next)]) }
                            }
                        )
                    ) {
                        Text("Real-CUGAN").tag(0)
                        Text("Real-ESRGAN").tag(1)
                        Text("Real-ESRGAN Anime").tag(2)
                    }

                    Stepper(
                        "\(l10n.t("gpuDeviceId")): \(values["gpuId"]?.intValue ?? 0)",
                        value: Binding(
                            get: { values["gpuId"]?.intValue ?? 0 },
                            set: { next in
                                values["gpuId"] = .int(next)
                                Task { _ = try? await client.updateAIConfig(area: "superResolution", values: ["gpuId": .int(next)]) }
                            }
                        ),
                        in: 0...8
                    )
                }
            }
        }
        .navigationTitle(l10n.t("superResolution"))
        .task {
            models = (try? await client.listAIModels()) ?? []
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
                            _ = try? await client.deleteAIModel(id: model.id, area: model.area)
                            await onMutated()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else {
                    Button(l10n.t("modelDownloadAction")) {
                        Task {
                            _ = try? await client.downloadAIModel(id: model.id, area: model.area)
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
