import SwiftUI

/// Style & Appearance settings + PageListStyle subpage.
@available(iOS 26.0, macOS 26.0, *)
public struct StyleSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let onRequestSwitchToFlutter: (@MainActor @Sendable () -> Void)?

    @AppStorage(JHAccentColorPreset.storageKey) private var accentColorKey: String = JHAccentColorPreset.system.rawValue
    @State private var selectedTheme: String = "system"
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
                Toggle(
                    l10n.t("appleVisualStyle"),
                    isOn: Binding(
                        get: { client.bootstrapState.appleVisualStyle },
                        set: { newValue in
                            Task {
                                isSwitchingUI = true
                                defer { isSwitchingUI = false }
                                _ = try? await client.setAppleVisualStyle(
                                    newValue,
                                    preferNativeUI: newValue
                                )
                                if !newValue {
                                    onRequestSwitchToFlutter?()
                                }
                            }
                        }
                    )
                )
                .disabled(isSwitchingUI)

                Button {
                    Task {
                        isSwitchingUI = true
                        defer { isSwitchingUI = false }
                        _ = try? await client.setAppleVisualStyle(false, preferNativeUI: false)
                        onRequestSwitchToFlutter?()
                    }
                } label: {
                    Label(l10n.t("switchToFlutterUI"), systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(isSwitchingUI)

                #if os(iOS)
                Button {
                    Task {
                        isSwitchingUI = true
                        defer { isSwitchingUI = false }
                        _ = try? await client.setAppleVisualStyle(true, preferNativeUI: false)
                        onRequestSwitchToFlutter?()
                    }
                } label: {
                    Label(l10n.t("switchToAppleFlutterUI"), systemImage: "sparkles.rectangle.stack")
                }
                .disabled(isSwitchingUI)
                #endif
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
                .onChange(of: selectedTheme) { _, newMode in
                    Task { _ = try? await client.setThemeMode(newMode) }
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
            selectedTheme = client.bootstrapState.themeMode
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
                    modeOptions
                }
            }
            Section(l10n.t("pageListStyle")) {
                ForEach(sources) { source in
                    Picker(l10n.sourceTitle(source), selection: modeBinding(for: source)) {
                        Text(l10n.t("global")).tag("global")
                        modeOptions
                    }
                }
            }
        }
        .disabled(isSaving)
        .navigationTitle(l10n.t("pageListStyle"))
    }

    private var modeOptions: some View {
        ForEach(NativeGalleryListMode.allCases) { mode in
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
