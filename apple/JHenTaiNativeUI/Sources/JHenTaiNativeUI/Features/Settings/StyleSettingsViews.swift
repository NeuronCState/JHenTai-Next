import SwiftUI

/// Style & Appearance settings + PageListStyle subpage.
@available(iOS 26.0, macOS 26.0, *)
public struct StyleSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?

    @AppStorage(JHAccentColorPreset.storageKey) private var accentColorKey: String = JHAccentColorPreset.system.rawValue
    @State private var selectedTheme: String = "system"
    @State private var suppressThemeSave = false
    @State private var isSwitchingUI = false

    public init(
        client: JHenTaiBridgeClient,
        onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)? = nil
    ) {
        self.client = client
        self.onRequestSwitchToFlutter = onRequestSwitchToFlutter
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section {
                Picker(
                    l10n.t("uiStyleMode"),
                    selection: Binding(
                        get: { selectedUiStyleMode },
                        set: { newMode in
                            applyUiStyleMode(newMode)
                        }
                    )
                ) {
                    Text(l10n.t("uiStyleDefaultFlutter")).tag("defaultFlutter")
                    Text(l10n.t("uiStyleAppleFlutter")).tag("appleFlutter")
                    Text(l10n.t("uiStyleAppleSwiftUI")).tag("swiftUI")
                }
                .disabled(isSwitchingUI)
            } header: {
                Text(l10n.t("styleAndAppearance"))
            }

            Section(l10n.t("themeMode")) {
                Picker(l10n.t("themeMode"), selection: $selectedTheme) {
                    Text(l10n.t("themeSystem")).tag("system")
                    Text(l10n.t("themeLight")).tag("light")
                    Text(l10n.t("themeDark")).tag("dark")
                }
                .pickerStyle(.segmented)
                .onChange(of: selectedTheme) { previousMode, newMode in
                    if suppressThemeSave {
                        suppressThemeSave = false
                        return
                    }
                    Task {
                        do {
                            _ = try await client.setThemeMode(newMode)
                        } catch {
                            suppressThemeSave = true
                            selectedTheme = previousMode
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                }

                NavigationLink {
                    PageListStyleSettingsView(client: client)
                } label: {
                    Label(l10n.t("pageListStyle"), systemImage: "rectangle.grid.2x2")
                }
            }

            Section(l10n.t("accentColor")) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(JHAccentColorPreset.allCases) { preset in
                            let isSelected = accentColorKey == preset.rawValue
                            Button {
                                accentColorKey = preset.rawValue
                            } label: {
                                VStack(spacing: 6) {
                                    ZStack {
                                        Circle()
                                            .fill(preset.swatchColor)
                                            .frame(width: 30, height: 30)
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(preset == .monochrome ? Color.gray : Color.white)
                                        }
                                    }
                                    .overlay {
                                        if isSelected {
                                            Circle()
                                                .strokeBorder(preset.swatchColor.opacity(0.45), lineWidth: 2.5)
                                                .frame(width: 38, height: 38)
                                        }
                                    }
                                    Text(l10n.t(preset.l10nKey))
                                        .font(.caption2)
                                        .foregroundStyle(isSelected ? .primary : .secondary)
                                }
                                .padding(.vertical, 4)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, 4)
                }
            }
        }
        .navigationTitle(l10n.t("styleAndAppearance"))
        .onAppear {
            let current = client.bootstrapState.themeMode.isEmpty ? "system" : client.bootstrapState.themeMode
            if selectedTheme != current {
                suppressThemeSave = true
                selectedTheme = current
            }
        }
    }

    private var selectedUiStyleMode: String {
        if client.bootstrapState.effectiveUseNativeAppleUI {
            return "swiftUI"
        }
        return client.bootstrapState.appleVisualStyle ? "appleFlutter" : "defaultFlutter"
    }

    private func applyUiStyleMode(_ mode: String) {
        guard mode != selectedUiStyleMode else { return }
        Task {
            isSwitchingUI = true
            defer { isSwitchingUI = false }
            do {
                switch mode {
                case "defaultFlutter":
                    _ = try await client.setAppleVisualStyle(false, preferNativeUI: false)
                    onRequestSwitchToFlutter?()
                case "appleFlutter":
                    _ = try await client.setAppleVisualStyle(true, preferNativeUI: false)
                    onRequestSwitchToFlutter?()
                default:
                    _ = try await client.setAppleVisualStyle(true, preferNativeUI: true)
                }
            } catch {
                client.showLocalToast(error.localizedDescription)
            }
        }
    }
}

/// Global defaults and independent per-page overrides share Dart's route keys.
@available(iOS 26.0, macOS 26.0, *)
public struct PageListStyleSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var isSaving = false
    private let sources: [GallerySource] = [.gallery, .search, .popular, .ranklist, .favorite, .watched, .history]

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("defaultGalleryListMode")) {
                Picker(l10n.t("defaultGalleryListMode"), selection: modeBinding(for: nil)) {
                    modeOptions(for: nil)
                }
            }
            Section(l10n.t("pageListStyle")) {
                ForEach(sources) { source in
                    Picker(l10n.sourceTitle(source), selection: modeBinding(for: source)) {
                        Text(l10n.t("global")).tag("global")
                        modeOptions(for: source)
                    }
                }
            }
        }
        .disabled(isSaving)
        .navigationTitle(l10n.t("pageListStyle"))
    }

    private func modeOptions(for source: GallerySource?) -> some View {
        ForEach(NativeGalleryListMode.availableModes(for: source ?? .gallery)) { mode in
            Text(client.t(mode.titleKey)).tag(mode.rawValue)
        }
    }

    private func modeBinding(for source: GallerySource?) -> Binding<String> {
        Binding(
            get: {
                if let source { return client.bootstrapState.pageListMode?[source.styleRoute] ?? "global" }
                return client.bootstrapState.listMode
            },
            set: { next in
                Task {
                    isSaving = true
                    defer { isSaving = false }
                    let update: [String: JSONValue]
                    if let source {
                        update = ["pageListMode": .object([source.styleRoute: .string(next)])]
                    } else {
                        update = ["listMode": .string(next)]
                    }
                    do {
                        try await client.updateDetailedSettingsSection("style", values: update)
                    } catch {
                        client.showLocalToast(error.localizedDescription)
                    }
                }
            }
        )
    }
}
