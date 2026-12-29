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

    /// Dart `SuperResolutionEngine.onnx` is the unified default.
    static let defaultEngine = "onnx"
}

/// Stand-in for AI settings the Lite edition does not ship.
@available(iOS 26.0, macOS 26.0, *)
struct JHLiteEditionPlaceholder: View {
    let l10n: JHL10n

    var body: some View {
        ContentUnavailableView {
            Label(l10n.t("liteUnavailableTitle"), systemImage: "shippingbox")
        } description: {
            Text(l10n.t("liteUnavailableMessage"))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@available(iOS 26.0, macOS 26.0, *)
extension View {
    /// Replaces the whole page, including its loading tasks, in the Lite edition.
    @ViewBuilder
    func jhUnavailableInLite(_ client: JHenTaiBridgeClient, title: String) -> some View {
        if client.isLiteEdition {
            JHLiteEditionPlaceholder(l10n: client.l10n).navigationTitle(title)
        } else {
            self
        }
    }
}

/// Text field that edits a local draft and commits it on submit, focus loss
/// or disappearance instead of on every keystroke.
@available(iOS 26.0, macOS 26.0, *)
struct JHDraftTextField: View {
    let title: String
    let value: String
    let onCommit: (String) -> Void

    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(title, text: $draft)
            .focused($isFocused)
            .onAppear { draft = value }
            .onChange(of: value) { _, newValue in draft = newValue }
            .onChange(of: isFocused) { _, focused in
                if !focused { commit() }
            }
            .onSubmit { commit() }
            .onDisappear { commit() }
    }

    private func commit() {
        guard draft != value else { return }
        onCommit(draft)
    }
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
        let isLite = client.isLiteEdition
        let currentMode = status.inference["mode"]?.stringValue ?? "auto"
        let ocrInstalled = models.contains { $0.area == "ocr" && $0.isInstalled }
        let srInstalled = models.contains { $0.area == "superResolution" && $0.isInstalled }
        let voiceConfigured = status.fishAudio["selectedModelId"]?.stringValue?.isEmpty == false ||
            models.contains { $0.area == "voice" && $0.isSelected && $0.isInstalled }

        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadStatus() } }
                }
            }
            if !isLite {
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
                    let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
                    Picker(
                        l10n.t("aiInferenceDevice"),
                        selection: stringBinding("inferenceDeviceId", defaultValue: "")
                    ) {
                        Text(l10n.t("aiLocalDevice")).tag("")
                        ForEach(connectedDevices) { device in
                            Text(device.name).tag(device.deviceId)
                        }
                    }
                    LabeledContent(
                        l10n.t("detectedDevice"),
                        value: status.inference["detectedDeviceLabel"]?.stringValue ?? "Apple Silicon"
                    )
                    let backendLabel: String = {
                        if currentMode == "cpu" { return "CPU" }
                        guard currentMode == "manual" else { return "Apple CoreML" }
                        switch status.inference["preferredBackend"]?.stringValue ?? "coreml" {
                        case "auto": return l10n.t("backendModeAuto")
                        case "xnnpack": return "XNNPACK"
                        case "cpu": return "CPU"
                        default: return "Apple CoreML"
                        }
                    }()
                    LabeledContent(l10n.t("ocrBackend"), value: backendLabel)
                    LabeledContent(l10n.t("srBackend"), value: backendLabel)
                    Toggle(
                        l10n.t("enableCpuFallback"),
                        isOn: boolBinding("enableCpuFallback", defaultValue: true)
                    )
                }
            }

            // Section 4 — Models & Feature Entry Links
            Section(l10n.t("modelsAndFeatures")) {
                if !isLite {
                    NavigationLink {
                        AIModelManagementView(client: client)
                    } label: {
                        Label(l10n.t("aiModelManagement"), systemImage: "internaldrive")
                    }
                }

                NavigationLink {
                    ImageTranslationSettingsView(client: client, values: $status.imageTranslation)
                } label: {
                    HStack {
                        Label(l10n.t("aiImageTranslation"), systemImage: "translate")
                        Spacer()
                        if !isLite {
                            Text(ocrInstalled ? l10n.t("modelInstalled") : l10n.t("modelNotInstalled"))
                                .font(.caption)
                                .foregroundStyle(ocrInstalled ? .green : .secondary)
                        }
                    }
                }

                if !isLite {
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

                    NavigationLink {
                        FishAudioSettingsView(client: client, values: $status.fishAudio)
                    } label: {
                        HStack {
                            Label(l10n.t("aiVoice"), systemImage: "waveform")
                            Spacer()
                            Text(voiceConfigured ? l10n.t("aiVoiceConfigured") : l10n.t("aiVoiceNotConfigured"))
                                .font(.caption)
                                .foregroundStyle(voiceConfigured ? .green : .secondary)
                        }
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
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "inferenceDeviceSwitched" else { return }
            Task { await loadStatus() }
        }
    }

    private func loadStatus() async {
        defer { isLoading = false }
        await client.refreshLanStatus()
        do {
            status = try await client.getAIStatus()
            let preferredId = status.inference["inferenceDeviceId"]?.stringValue ?? ""
            let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
            let targetDeviceId: String? = {
                if !preferredId.isEmpty && connected.contains(where: { $0.deviceId == preferredId }) {
                    return preferredId
                }
                #if os(iOS)
                return connected.first?.deviceId
                #else
                return nil
                #endif
            }()
            var loaded = try await client.listAIModels(deviceId: targetDeviceId)
            if targetDeviceId != nil, loaded.isEmpty {
                loaded = try await client.listAIModels()
            }
            models = loaded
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
                    id: "inference.\(key)",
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
                    id: "inference.\(key)",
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
    private static let defaultOcrEngine = "onnx"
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
    @State private var inferenceDeviceId: String = ""

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    public var body: some View {
        let l10n = client.l10n
        let translatorEngine = values["translatorEngine"]?.stringValue ?? Self.defaultTranslatorEngine
        let displayMode = values["imageProcessingDisplayMode"]?.stringValue ?? "overlay"
        // Lite only ships Apple Live Text; everything model-based is hidden.
        let isLite = client.isLiteEdition
        let bubbleEnabled = !isLite && (values["enableBubbleDetection"]?.boolValue ?? true)
        let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        let activeDeviceId: String? = {
            if !inferenceDeviceId.isEmpty && connectedDevices.contains(where: { $0.deviceId == inferenceDeviceId }) {
                return inferenceDeviceId
            }
            return nil
        }()

        JHSettingsForm {
            if !isLite {
                // Section 0 — Inference Device (Local vs LAN)
                Section(l10n.t("aiInferenceDevice")) {
                    Picker(
                        l10n.t("aiInferenceDevice"),
                        selection: Binding(
                            get: { inferenceDeviceId },
                            set: { next in
                                let prev = inferenceDeviceId
                                SettingsWrite.commit(
                                    client: client,
                                    apply: { inferenceDeviceId = next },
                                    restore: { inferenceDeviceId = prev },
                                    save: {
                                        try await client.updateAIConfig(
                                            area: "inference",
                                            values: ["inferenceDeviceId": .string(next)]
                                        )
                                    }
                                )
                            }
                        )
                    ) {
                        Text(l10n.t("aiLocalDevice")).tag("")
                        ForEach(connectedDevices) { device in
                            Text(device.name).tag(device.deviceId)
                        }
                    }
                    #if os(iOS)
                    if activeDeviceId == nil && !connectedDevices.isEmpty {
                        Text(l10n.t("aiSwitchHostForModels"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    #endif
                }
            }

            // Section 1 — Text Recognition (Unified PP-OCRv6 small)
            Section(l10n.t("ocrSectionTitle")) {
                if !isLite {
                    Toggle(
                        l10n.t("enableBubbleDetection"),
                        isOn: boolBinding("enableBubbleDetection", defaultValue: true)
                    )
                }

                if bubbleEnabled {
                    let bubbleModels = models.filter {
                        $0.id.lowercased().contains("bubble") || $0.id.lowercased().contains("yolo")
                    }
                    ForEach(bubbleModels) { model in
                        AIModelInlineRow(client: client, model: model, targetDeviceId: activeDeviceId) {
                            await reloadModels()
                        }
                    }
                }

                let defaultOcrEngine = isLite ? "appleLiveText" : Self.defaultOcrEngine
                let currentOcrEngine = values["ocrEngine"]?.stringValue ?? defaultOcrEngine
                Picker(
                    l10n.t("ocrEngine"),
                    selection: stringBinding("ocrEngine", defaultValue: defaultOcrEngine)
                ) {
                    Text("Apple Live Text").tag("appleLiveText")
                    if !isLite {
                        Text("PP-OCR v6").tag("onnx")
                    }
                    if currentOcrEngine == "mangaOcr" {
                        Text("Manga OCR").tag("mangaOcr")
                    }
                }

                if currentOcrEngine == "appleLiveText" {
                    appleLiveTextLanguagePicker
                } else {
                    Picker(
                        l10n.t("model"),
                        selection: stringBinding("onnxModelId", defaultValue: "rapidocr-ppocrv6-small-multilingual")
                    ) {
                        Text(l10n.t("ppocrSmallName")).tag("rapidocr-ppocrv6-small-multilingual")
                        Text(l10n.t("ppocrTinyName")).tag("rapidocr-ppocrv6-tiny-multilingual")
                    }

                    let ocrModels = models.filter { $0.area == "ocr" }
                    ForEach(ocrModels) { model in
                        AIModelInlineRow(client: client, model: model, targetDeviceId: activeDeviceId) {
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
                    if !isLite {
                        Text(l10n.t("translatorLocalGguf")).tag("localGguf")
                    }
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
                        .jhURLInput()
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
                    if !isLite && (values["ocrEngine"]?.stringValue ?? "onnx") != "appleLiveText" {
                        appleLiveTextLanguagePicker
                    }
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
                            AIModelInlineRow(client: client, model: model, targetDeviceId: activeDeviceId) {
                                await reloadModels()
                            }
                        }
                    }
                }
            }

            if !isLite {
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
                        let selectedInpaintModel = values["inpaintingModelId"]?.stringValue ?? "migan-pipeline-v2"
                        Picker(
                            l10n.t("inpaintingModel"),
                            selection: stringBinding("inpaintingModelId", defaultValue: "migan-pipeline-v2")
                        ) {
                            Text(l10n.t("inpaintingModelMigan")).tag("migan-pipeline-v2")
                            Text(l10n.t("inpaintingModelBigLamaInt8")).tag("biglama-int8")
                        }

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
                            guard model.area == "inpaint" || model.area == "detection" else { return false }
                            let id = model.id.lowercased()
                            if model.area == "inpaint" {
                                return id == selectedInpaintModel.lowercased()
                            }
                            if inpaintingDetector == "ppocrV6DetSmall" {
                                return id.contains("ppocr-v6-det")
                            }
                            return id.contains("comic-text-detector")
                        }
                        ForEach(inpaintModels) { model in
                            AIModelInlineRow(client: client, model: model, targetDeviceId: activeDeviceId) {
                                await reloadModels()
                            }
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
        .onChange(of: inferenceDeviceId) { _, _ in
            Task { await reloadModels() }
        }
        .onChange(of: client.aiModelProgress) { oldValue, newValue in
            let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
            let isLocal = inferenceDeviceId.isEmpty || !connectedDevices.contains(where: { $0.deviceId == inferenceDeviceId })
            guard isLocal, Self.hasTerminalTransition(from: oldValue, to: newValue) else { return }
            Task { await reloadModels() }
        }
        .task(id: inferenceDeviceId) {
            await client.refreshLanStatus()
            let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
            if !inferenceDeviceId.isEmpty && connected.contains(where: { $0.deviceId == inferenceDeviceId }) {
                await reloadModels()
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_500_000_000)
                    if Task.isCancelled { break }
                    await reloadModels()
                }
            } else {
                await reloadModels()
            }
        }
        .task {
            await client.refreshLanStatus()
            if let aiStatus = try? await client.getAIStatus() {
                inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                values = aiStatus.imageTranslation
            }
            await reloadModels()
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "inferenceDeviceSwitched" else { return }
            Task {
                if let aiStatus = try? await client.getAIStatus() {
                    inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                    values = aiStatus.imageTranslation
                }
                await reloadModels()
            }
        }
    }

    private static func hasTerminalTransition(
        from old: [String: AIModelProgressEvent],
        to new: [String: AIModelProgressEvent]
    ) -> Bool {
        for (key, event) in new {
            if ["installed", "failed", "not_installed"].contains(event.status),
               old[key]?.status != event.status {
                return true
            }
        }
        return false
    }

    private func reloadModels() async {
        guard !client.isLiteEdition else { return }
        let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        let deviceId: String? = (!inferenceDeviceId.isEmpty && connectedDevices.contains(where: { $0.deviceId == inferenceDeviceId }))
            ? inferenceDeviceId
            : nil
        do {
            models = try await client.listAIModels(deviceId: deviceId)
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

    static let appleLiveTextLanguages: [(code: String, label: String)] = [
        ("ja-JP", "日本語"),
        ("en-US", "English"),
        ("ja-JP,en-US", "日本語 + English"),
        ("zh-Hans", "简体中文"),
        ("zh-Hant", "繁體中文"),
        ("yue-Hans", "粤语（简体）"),
        ("yue-Hant", "粵語（繁體）"),
        ("ko-KR", "한국어"),
        ("fr-FR", "Français"),
        ("de-DE", "Deutsch"),
        ("es-ES", "Español"),
        ("it-IT", "Italiano"),
        ("pt-BR", "Português"),
        ("ru-RU", "Русский"),
        ("uk-UA", "Українська"),
        ("th-TH", "ไทย"),
        ("vi-VT", "Tiếng Việt"),
        ("ar-SA", "العربية"),
    ]

    private static let appleLiveTextLegacyMap: [String: String] = [
        "ja": "ja-JP",
        "en": "en-US",
        "ko": "ko-KR",
        "fr": "fr-FR",
        "de": "de-DE",
        "es": "es-ES",
        "it": "it-IT",
        "pt": "pt-BR",
        "ru": "ru-RU",
        "uk": "uk-UA",
        "th": "th-TH",
        "vi": "vi-VT",
        "ar": "ar-SA",
    ]

    static func normalizedAppleLiveTextLanguage(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "auto" }
        return appleLiveTextLegacyMap[trimmed] ?? trimmed
    }

    @ViewBuilder
    private var appleLiveTextLanguagePicker: some View {
        let l10n = client.l10n
        let current = Self.normalizedAppleLiveTextLanguage(
            values["appleLiveTextLanguage"]?.stringValue ?? "auto"
        )
        let binding = Binding<String>(
            get: { current },
            set: { next in
                saveSetting("appleLiveTextLanguage", value: .string(next))
            }
        )
        Picker(l10n.t("appleLiveTextLanguage"), selection: binding) {
            Text(l10n.t("auto")).tag("auto")
            ForEach(Self.appleLiveTextLanguages, id: \.code) { option in
                Text(option.label).tag(option.code)
            }
            if current != "auto" && !Self.appleLiveTextLanguages.contains(where: { $0.code == current }) {
                Text(current).tag(current)
            }
        }
    }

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

private let srArchitectureOrder: [String] = ["HAT", "DAT", "PLKSR", "SPAN", "CNN"]

private func srArchitectureTitle(_ arch: String, l10n: JHL10n) -> String {
    srArchitectureOrder.contains(arch) ? l10n.t("srArch\(arch)") : arch
}

private func isDisplayableModelDescription(_ description: String?) -> Bool {
    guard let description = description?.trimmingCharacters(in: .whitespacesAndNewlines),
          !description.isEmpty else {
        return false
    }
    return !description.hasPrefix("onnxModelDesc")
}

/// Model management page supporting both Local and connected LAN devices for download & deletion.
@available(iOS 26.0, macOS 26.0, *)
public struct AIModelManagementView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var selectedDeviceId: String = ""
    @State private var didInitializeDevice = false
    @State private var models: [AIModelItemDTO] = []
    @State private var isLoading = true
    @State private var expandedSrArchs: Set<String> = ["SPAN", "CNN"]

    private static let areaOrder: [(area: String, titleKey: String)] = [
        ("ocr", "lanSilentModuleOcr"),
        ("detection", "lanSilentModuleDetection"),
        ("inpaint", "lanSilentModuleInpaint"),
        ("translation", "lanSilentModuleTranslation"),
        ("superResolution", "lanSilentModuleSuperRes"),
        ("voice", "lanSilentModuleVoice"),
        ("asr", "aiModuleAsr"),
    ]

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        let targetDeviceId: String? = selectedDeviceId.isEmpty ? nil : selectedDeviceId

        JHSettingsForm {
            Section(l10n.t("aiTargetDevice")) {
                Picker(l10n.t("aiTargetDevice"), selection: $selectedDeviceId) {
                    Text(l10n.t("aiLocalDevice")).tag("")
                    ForEach(connectedDevices) { device in
                        Text(device.name).tag(device.deviceId)
                    }
                }
                .pickerStyle(.menu)
            }

            if models.isEmpty && isLoading {
                Section { ProgressView(l10n.t("loading")) }
            } else {
                ForEach(Self.areaOrder, id: \.area) { entry in
                    let group = models.filter { $0.area == entry.area }
                    if !group.isEmpty {
                        Section(l10n.t(entry.titleKey)) {
                            if entry.area == "superResolution" {
                                ForEach(srArchitectureOrder, id: \.self) { arch in
                                    let archModels = group.filter { ($0.architecture ?? "CNN") == arch }
                                    if !archModels.isEmpty {
                                        DisclosureGroup(
                                            isExpanded: Binding(
                                                get: { expandedSrArchs.contains(arch) },
                                                set: { open in
                                                    if open { expandedSrArchs.insert(arch) }
                                                    else { expandedSrArchs.remove(arch) }
                                                }
                                            )
                                        ) {
                                            ForEach(archModels) { model in
                                                AIModelInlineRow(
                                                    client: client,
                                                    model: model,
                                                    targetDeviceId: targetDeviceId
                                                ) {
                                                    await reloadModels()
                                                }
                                            }
                                        } label: {
                                            Text("\(srArchitectureTitle(arch, l10n: l10n)) (\(archModels.count))")
                                                .font(.subheadline.weight(.semibold))
                                        }
                                    }
                                }
                            } else {
                                ForEach(group) { model in
                                    AIModelInlineRow(
                                        client: client,
                                        model: model,
                                        targetDeviceId: targetDeviceId
                                    ) {
                                        await reloadModels()
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("aiModelManagement"))
        .task(id: selectedDeviceId) {
            await client.refreshLanStatus()
            #if os(iOS)
            if !didInitializeDevice {
                didInitializeDevice = true
                if selectedDeviceId.isEmpty {
                    let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
                    if let aiStatus = try? await client.getAIStatus(),
                       let preferred = aiStatus.inference["inferenceDeviceId"]?.stringValue,
                       !preferred.isEmpty,
                       connected.contains(where: { $0.deviceId == preferred }) {
                        selectedDeviceId = preferred
                        return
                    }
                    if let first = connected.first?.deviceId {
                        selectedDeviceId = first
                        return
                    }
                }
            }
            #else
            didInitializeDevice = true
            #endif
            await reloadModels()
            guard !selectedDeviceId.isEmpty else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await reloadModels()
            }
        }
        .onChange(of: client.aiModelProgress) { oldValue, newValue in
            guard selectedDeviceId.isEmpty else { return }
            let changed = newValue.contains { key, event in
                ["installed", "failed", "not_installed"].contains(event.status)
                    && oldValue[key]?.status != event.status
            }
            if changed {
                Task { await reloadModels() }
            }
        }
    }

    private func reloadModels() async {
        defer { isLoading = false }
        let deviceId: String? = selectedDeviceId.isEmpty ? nil : selectedDeviceId
        do {
            models = try await client.listAIModels(deviceId: deviceId)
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
    @State private var expandedArchs: Set<String> = ["SPAN", "CNN"]
    @State private var inferenceDeviceId: String = ""

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    private var activeDeviceId: String? {
        let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        if !inferenceDeviceId.isEmpty && connected.contains(where: { $0.deviceId == inferenceDeviceId }) {
            return inferenceDeviceId
        }
        return nil
    }

    public var body: some View {
        let l10n = client.l10n
        #if os(iOS)
        let currentEngine = "onnx"
        #else
        let currentEngine = values["engine"]?.stringValue ?? SuperResolutionModelType.defaultEngine
        #endif
        let selectedModel = SuperResolutionModelType.fromPersistedIndex(
            values["model"]?.intValue ?? SuperResolutionModelType.CUGAN.persistedIndex
        )
        let activeOnnxId = values["onnxModelId"]?.stringValue ?? ""
        let connectedDevices = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        let targetId = activeDeviceId

        JHSettingsForm {
            Section(l10n.t("aiInferenceDevice")) {
                Picker(
                    l10n.t("aiInferenceDevice"),
                    selection: Binding(
                        get: { inferenceDeviceId },
                        set: { next in
                            let prev = inferenceDeviceId
                            SettingsWrite.commit(
                                client: client,
                                apply: { inferenceDeviceId = next },
                                restore: { inferenceDeviceId = prev },
                                save: {
                                    try await client.updateAIConfig(
                                        area: "inference",
                                        values: ["inferenceDeviceId": .string(next)]
                                    )
                                }
                            )
                        }
                    )
                ) {
                    Text(l10n.t("aiLocalDevice")).tag("")
                    ForEach(connectedDevices) { device in
                        Text(device.name).tag(device.deviceId)
                    }
                }
                #if os(iOS)
                if targetId == nil && !connectedDevices.isEmpty {
                    Text(l10n.t("aiSwitchHostForSuperRes"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                #endif
            }

            Section(l10n.t("engineAndModel")) {
                #if !os(iOS)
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
                    Text(l10n.t("superResEngineOnnx")).tag("onnx")
                    Text(l10n.t("superResEngineVulkan")).tag("ncnnVulkan")
                }
                #endif

                if currentEngine == "onnx" {
                    let srModels = models.filter { $0.area == "superResolution" }
                    ForEach(srArchitectureOrder, id: \.self) { arch in
                        let archModels = srModels.filter { ($0.architecture ?? "CNN") == arch }
                        if !archModels.isEmpty {
                            DisclosureGroup(
                                isExpanded: Binding(
                                    get: { expandedArchs.contains(arch) },
                                    set: { open in
                                        if open { expandedArchs.insert(arch) }
                                        else { expandedArchs.remove(arch) }
                                    }
                                )
                            ) {
                                ForEach(archModels) { model in
                                    VStack(alignment: .leading, spacing: 4) {
                                        AIModelInlineRow(client: client, model: model, targetDeviceId: targetId) {
                                            await reloadModels()
                                        }
                                        let live = targetId == nil ? client.aiModelProgress["\(model.area):\(model.id)"] : nil
                                        let isInstalled: Bool = {
                                            if let live {
                                                if live.status == "installed" { return true }
                                                if live.status == "not_installed" { return false }
                                            }
                                            return model.isInstalled
                                        }()
                                        if isInstalled {
                                            let isSelected = targetId == nil
                                                ? (!activeOnnxId.isEmpty ? activeOnnxId == model.id : model.isSelected)
                                                : model.isSelected
                                            HStack {
                                                Spacer()
                                                if isSelected {
                                                    Text(l10n.t("lanModelActiveBadge"))
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(Color.accentColor)
                                                } else {
                                                    Button(l10n.t("lanModelUse")) {
                                                        let previousId = values["onnxModelId"]
                                                        let previousModels = models
                                                        values["onnxModelId"] = .string(model.id)
                                                        models = models.map {
                                                            $0.area == model.area ? $0.withSelected($0.id == model.id) : $0
                                                        }
                                                        Task {
                                                            do {
                                                                _ = try await client.selectAIModel(id: model.id, area: model.area, deviceId: targetId)
                                                            } catch {
                                                                if values["onnxModelId"] == .string(model.id) {
                                                                    values["onnxModelId"] = previousId
                                                                    models = previousModels
                                                                }
                                                                client.showLocalToast(error.localizedDescription)
                                                            }
                                                            await reloadModels()
                                                        }
                                                    }
                                                    .buttonStyle(.bordered)
                                                    .controlSize(.mini)
                                                }
                                            }
                                        }
                                    }
                                }
                            } label: {
                                Text("\(srArchitectureTitle(arch, l10n: l10n)) (\(archModels.count))")
                                    .font(.subheadline.weight(.semibold))
                            }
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
        .onChange(of: inferenceDeviceId) { _, _ in
            Task { await reloadModels() }
        }
        .onChange(of: client.aiModelProgress) { oldValue, newValue in
            guard activeDeviceId == nil else { return }
            let changed = newValue.contains { key, event in
                ["installed", "failed", "not_installed"].contains(event.status)
                    && oldValue[key]?.status != event.status
            }
            if changed {
                Task { await reloadModels() }
            }
        }
        .task(id: activeDeviceId) {
            guard activeDeviceId != nil else { return }
            await reloadModels()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await reloadModels()
            }
        }
        .task {
            await client.refreshLanStatus()
            if let aiStatus = try? await client.getAIStatus() {
                inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                values = aiStatus.superResolution
            }
            await reloadModels()
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "inferenceDeviceSwitched" else { return }
            Task {
                if let aiStatus = try? await client.getAIStatus() {
                    inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                    values = aiStatus.superResolution
                }
                await reloadModels()
            }
        }
        .jhUnavailableInLite(client, title: l10n.t("superResolution"))
    }

    private func reloadModels() async {
        do {
            models = try await client.listAIModels(deviceId: activeDeviceId)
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
    public let targetDeviceId: String?
    public let onMutated: () async -> Void

    @State private var isConfirmingDelete = false

    public init(
        client: JHenTaiBridgeClient,
        model: AIModelItemDTO,
        targetDeviceId: String? = nil,
        onMutated: @escaping () async -> Void
    ) {
        self.client = client
        self.model = model
        self.targetDeviceId = targetDeviceId
        self.onMutated = onMutated
    }

    public var body: some View {
        let l10n = client.l10n
        let live = targetDeviceId == nil ? client.aiModelProgress["\(model.area):\(model.id)"] : nil
        let isInstalled: Bool = {
            if let live {
                if live.status == "installed" { return true }
                if live.status == "not_installed" { return false }
            }
            return model.isInstalled
        }()
        let isDownloading = live?.isActive ?? model.isDownloading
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
                    if isDisplayableModelDescription(model.description), let desc = model.description {
                        Text(desc)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer()

                if isDownloading {
                    AIModelDownloadProgressLabel(client: client, model: model, live: live, isLocal: targetDeviceId == nil)
                } else if isInstalled {
                    Button(l10n.t("modelDeleteAction"), role: .destructive) {
                        isConfirmingDelete = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .confirmationDialog(
                        model.name,
                        isPresented: $isConfirmingDelete.gated(by: client.isLocked),
                        titleVisibility: .visible
                    ) {
                        Button(l10n.t("modelDeleteAction"), role: .destructive) {
                            Task {
                                do {
                                    _ = try await client.deleteAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
                                } catch {
                                    client.showLocalToast(error.localizedDescription)
                                }
                                await onMutated()
                            }
                        }
                        Button(l10n.t("cancel"), role: .cancel) {}
                    } message: {
                        Text(l10n.t("modelDeleteConfirm"))
                    }
                } else {
                    #if os(iOS)
                    if targetDeviceId == nil && model.area == "voice" {
                        Text(l10n.t("lanVoiceHostOnly"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    } else {
                        Button(l10n.t("modelDownloadAction")) {
                            Task {
                                do {
                                    _ = try await client.downloadAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
                                } catch {
                                    client.showLocalToast(error.localizedDescription)
                                }
                                await onMutated()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    #else
                    Button(l10n.t("modelDownloadAction")) {
                        Task {
                            do {
                                _ = try await client.downloadAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await onMutated()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    #endif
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

/// Percentage, speed and a cancel button for a running model download.
@available(iOS 26.0, macOS 26.0, *)
struct AIModelDownloadProgressLabel: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let model: AIModelItemDTO
    let live: AIModelProgressEvent?
    /// Only downloads running on this device can be cancelled from here.
    let isLocal: Bool

    var body: some View {
        let l10n = client.l10n
        let isInstallingRuntime = live.map { $0.status == "installing_runtime" } ?? model.isInstallingRuntime
        let isVerifying = live.map { $0.status == "verifying" } ?? model.isVerifying
        let progress = live?.progress ?? model.progress

        HStack(spacing: 8) {
            VStack(alignment: .trailing, spacing: 1) {
                if isInstallingRuntime || isVerifying {
                    Text(l10n.t(isInstallingRuntime ? "voiceRuntimeInstalling" : "modelVerifying"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(Int((progress * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    if let speed = live?.formattedSpeed {
                        Text(speed)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                }
            }
            if isLocal {
                Button {
                    Task {
                        do {
                            _ = try await client.cancelAIModelDownload(id: model.id)
                        } catch {
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(l10n.t("cancel"))
                .help(l10n.t("cancel"))
            }
        }
    }
}

/// Shown under an installed voice model that nothing can run yet.
@available(iOS 26.0, macOS 26.0, *)
struct AIModelRuntimeHint: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let model: AIModelItemDTO
    let targetDeviceId: String?
    let onChanged: () async -> Void

    var body: some View {
        let l10n = client.l10n
        if model.runtimeReady == false {
            VStack(alignment: .leading, spacing: 2) {
                Label(
                    l10n.t(model.runtimeInstallable ? "voiceRuntimeNotInstalled" : "voiceRuntimeMissing"),
                    systemImage: "exclamationmark.triangle"
                )
                .foregroundStyle(.orange)
                if let error = model.runtimeError {
                    Text(error)
                        .foregroundStyle(.secondary)
                        .lineLimit(4)
                        .textSelection(.enabled)
                }
                if model.runtimeInstallable {
                    // Downloading an installed voice model adds only what it lacks.
                    Button(l10n.t("voiceRuntimeInstall")) {
                        Task {
                            do {
                                _ = try await client.downloadAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await onChanged()
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                } else if let command = model.runtimeCommand, !command.isEmpty {
                    Text(command)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
            .font(.caption2)
        }
    }
}

/// Fish Audio 3 & 2 voice inference configuration & model manager.
/// Mobile (iOS) requires an active LAN host connection; desktop (macOS) exposes
/// Recommended (expanded) and All (collapsed) model groups with single-select activation.
@available(iOS 26.0, macOS 26.0, *)
public struct FishAudioSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    @State private var models: [AIModelItemDTO] = []
    @State private var showRecommended = true
    @State private var showAll = false
    @State private var isLoading = true
    @State private var inferenceDeviceId: String = ""

    public init(client: JHenTaiBridgeClient, values: Binding<[String: JSONValue]>) {
        self.client = client
        self._values = values
    }

    private var activeVoiceHostId: String? {
        let connected = (client.cachedLanStatus?.trustedDevices ?? []).filter { $0.connected == true }
        if !inferenceDeviceId.isEmpty && connected.contains(where: { $0.deviceId == inferenceDeviceId }) {
            return inferenceDeviceId
        }
        #if os(iOS)
        return connected.first?.deviceId
        #else
        return nil
        #endif
    }

    public var body: some View {
        let l10n = client.l10n
        let voiceModels = models.filter { $0.area == "voice" }
        let recommendedModels = voiceModels.filter(\.recommended)
        let hostId = activeVoiceHostId
        let isHostConnected = hostId != nil

        JHSettingsForm {
            #if os(iOS)
            if !isHostConnected {
                Section(l10n.t("aiVoice")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(l10n.t("aiVoiceMobileHostRequired"), systemImage: "wifi.exclamationmark")
                            .font(.headline)
                        Text(l10n.t("aiVoiceMobileHostRequiredHint"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section(l10n.t("aiVoice")) {
                    Toggle(l10n.t("aiVoice"), isOn: boolBinding("enabled", defaultValue: false))
                    endpointField(l10n)
                }

                Section {
                    DisclosureGroup(isExpanded: $showRecommended) {
                        if recommendedModels.isEmpty && isLoading {
                            ProgressView()
                        } else {
                            ForEach(recommendedModels) { model in
                                voiceModelRow(model, targetDeviceId: hostId, l10n: l10n)
                            }
                        }
                    } label: {
                        Label("\(l10n.t("aiVoiceRecommended")) (\(recommendedModels.count))", systemImage: "sparkles")
                            .font(.headline)
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showAll) {
                        ForEach(voiceModels) { model in
                            voiceModelRow(model, targetDeviceId: hostId, l10n: l10n)
                        }
                    } label: {
                        Label("\(l10n.t("aiVoiceAllModels")) (\(voiceModels.count))", systemImage: "list.bullet")
                            .font(.headline)
                    }
                }
            }
            #else
            Section(l10n.t("aiVoice")) {
                Toggle(l10n.t("aiVoice"), isOn: boolBinding("enabled", defaultValue: false))
                endpointField(l10n)
                Picker(l10n.t("aiVoiceDownloadThreads"), selection: intBinding("downloadThreads", defaultValue: 6)) {
                    ForEach([2, 4, 6, 8, 12, 16], id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showRecommended) {
                    if recommendedModels.isEmpty && isLoading {
                        ProgressView()
                    } else {
                        ForEach(recommendedModels) { model in
                            voiceModelRow(model, targetDeviceId: nil, l10n: l10n)
                        }
                    }
                } label: {
                    Label("\(l10n.t("aiVoiceRecommended")) (\(recommendedModels.count))", systemImage: "sparkles")
                        .font(.headline)
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showAll) {
                    ForEach(voiceModels) { model in
                        voiceModelRow(model, targetDeviceId: nil, l10n: l10n)
                    }
                } label: {
                    Label("\(l10n.t("aiVoiceAllModels")) (\(voiceModels.count))", systemImage: "list.bullet")
                        .font(.headline)
                }
            }
            #endif
        }
        .navigationTitle(l10n.t("aiVoice"))
        .onChange(of: client.aiModelProgress) { oldValue, newValue in
            guard activeVoiceHostId == nil else { return }
            let changed = newValue.contains { key, event in
                ["installed", "failed", "not_installed"].contains(event.status)
                    && oldValue[key]?.status != event.status
            }
            if changed {
                Task { await loadModels() }
            }
        }
        .task(id: activeVoiceHostId) {
            guard activeVoiceHostId != nil else { return }
            await loadModels()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                if Task.isCancelled { break }
                await loadModels()
            }
        }
        .task {
            await client.refreshLanStatus()
            if let aiStatus = try? await client.getAIStatus() {
                inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                values = aiStatus.fishAudio
            }
            await loadModels()
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "ai", change?.key == "inferenceDeviceSwitched" else { return }
            Task {
                if let aiStatus = try? await client.getAIStatus() {
                    inferenceDeviceId = aiStatus.inference["inferenceDeviceId"]?.stringValue ?? ""
                    values = aiStatus.fishAudio
                }
                await loadModels()
            }
        }
        .jhUnavailableInLite(client, title: l10n.t("aiVoice"))
    }

    @ViewBuilder
    private func voiceModelRow(_ model: AIModelItemDTO, targetDeviceId: String?, l10n: JHL10n) -> some View {
        let live = targetDeviceId == nil ? client.aiModelProgress["\(model.area):\(model.id)"] : nil
        let isInstalled: Bool = {
            if let live {
                if live.status == "installed" { return true }
                if live.status == "not_installed" { return false }
            }
            return model.isInstalled
        }()
        let isDownloading = live?.isActive ?? model.isDownloading
        let isFailed = live?.status == "failed"
        let progress = live?.progress ?? model.progress
        let selectedId = values["selectedModelId"]?.stringValue ?? ""
        let isSelected = targetDeviceId == nil
            ? (!selectedId.isEmpty ? selectedId == model.id : model.isSelected)
            : model.isSelected

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if isInstalled {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                } else {
                    Image(systemName: isFailed ? "exclamationmark.circle" : "arrow.down.circle")
                        .foregroundStyle(isFailed ? .red : .secondary)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(model.name)
                        .font(.subheadline.weight(.medium))
                    Text([model.sizeLabel, model.recommendationReason].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                if isDownloading {
                    AIModelDownloadProgressLabel(client: client, model: model, live: live, isLocal: targetDeviceId == nil)
                } else if isInstalled {
                    if isSelected {
                        Text(l10n.t("lanModelActiveBadge"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                    } else {
                        Button(l10n.t("lanModelUse")) {
                            useVoiceModel(model, targetDeviceId: targetDeviceId)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                } else {
                    Button(l10n.t(isFailed ? "retry" : "download")) {
                        Task {
                            do {
                                _ = try await client.downloadAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await loadModels()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

            if isDownloading {
                ProgressView(value: min(1.0, max(0.0, progress)))
            }
            if isInstalled && !isDownloading {
                AIModelRuntimeHint(client: client, model: model, targetDeviceId: targetDeviceId) {
                    await loadModels()
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard isInstalled, !isSelected else { return }
            useVoiceModel(model, targetDeviceId: targetDeviceId)
        }
        .padding(.vertical, 2)
    }

    private func useVoiceModel(_ model: AIModelItemDTO, targetDeviceId: String?) {
        let previousId = values["selectedModelId"]
        let previousEnabled = values["enabled"]
        let previousModels = models
        values["selectedModelId"] = .string(model.id)
        values["enabled"] = .bool(true)
        models = models.map {
            $0.area == "voice" ? $0.withSelected($0.id == model.id) : $0
        }
        Task {
            do {
                _ = try await client.selectAIModel(id: model.id, area: model.area, deviceId: targetDeviceId)
            } catch {
                if values["selectedModelId"] == .string(model.id) {
                    values["selectedModelId"] = previousId
                    values["enabled"] = previousEnabled
                    models = previousModels
                }
                client.showLocalToast(error.localizedDescription)
            }
            await loadModels()
        }
    }

    private func loadModels() async {
        defer { isLoading = false }
        do {
            models = try await client.listAIModels(deviceId: activeVoiceHostId)
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }

    private func endpointField(_ l10n: JHL10n) -> some View {
        let binding = stringBinding("endpointUrl", defaultValue: "http://127.0.0.1:8080")
        return JHDraftTextField(title: l10n.t("aiVoiceEndpoint"), value: binding.wrappedValue) {
            binding.wrappedValue = $0
        }
        .jhURLInput()
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .bool(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .bool(next)]) }
                )
            }
        )
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .string(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .string(next)]) }
                )
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                let prev = values[key]
                SettingsWrite.commit(
                    id: "fishAudio.\(key)",
                    client: client,
                    apply: { values[key] = .int(next) },
                    restore: { values[key] = prev },
                    save: { try await client.updateAIConfig(area: "fishAudio", values: [key: .int(next)]) }
                )
            }
        )
    }
}
