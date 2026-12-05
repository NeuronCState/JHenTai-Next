import SwiftUI

/// Read Settings hub + TapZone, Keyboard Shortcuts, and Mouse Wheel subpages.
@available(iOS 26.0, macOS 26.0, *)
public struct ReadSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("readingMode")) {
                Picker(
                    l10n.t("readDirection"),
                    selection: stringBinding("readDirection", defaultValue: "top2bottomList")
                ) {
                    ForEach(NativeReadDirection.allCases) { direction in
                        Text(l10n.t(direction.rawValue)).tag(direction.rawValue)
                    }
                }

                Stepper(
                    "\(l10n.t("preloadPageCount")): \(values["preloadPageCount"]?.intValue ?? 2)",
                    value: intBinding("preloadPageCount", defaultValue: 2),
                    in: 1...10
                )

                Toggle(
                    l10n.t("displayFirstPageAlone"),
                    isOn: boolBinding("displayFirstPageAlone", defaultValue: true)
                )

                Toggle(
                    l10n.t("enableImmersiveMode"),
                    isOn: boolBinding("enableImmersiveMode", defaultValue: true)
                )

                Toggle(
                    l10n.t("keepScreenAwake"),
                    isOn: boolBinding("keepScreenAwakeWhenReading", defaultValue: true)
                )
            }

            Section(l10n.t("readSettings")) {
                #if os(iOS)
                Toggle(
                    l10n.t("volumeButtonPaging"),
                    isOn: boolBinding("enablePageTurnByVolumeKeys", defaultValue: false)
                )
                #endif

                Picker(l10n.t("readerBackground"), selection: stringBinding("readerBackground", defaultValue: "black")) {
                    ForEach(["black", "darkGrey", "white"], id: \.self) { background in
                        Text(l10n.t("readerBackground_\(background)")).tag(background)
                    }
                }

                Toggle(l10n.t("enablePageTurnAnime"), isOn: boolBinding("enablePageTurnAnime", defaultValue: true))
                if values["enablePageTurnAnime"]?.boolValue == false {
                    Toggle(l10n.t("enableSwipePageTurnAnimation"), isOn: boolBinding("enableSwipePageTurnAnimation", defaultValue: true))
                }

                Toggle(
                    l10n.t("doubleTapZoom"),
                    isOn: boolBinding("enableDoubleTapToScaleUp", defaultValue: true)
                )

                if values["enableDoubleTapToScaleUp"]?.boolValue ?? true {
                    let zoom = values["doubleTapZoomScale"]?.doubleValue ?? 2.5
                    Picker(l10n.t("doubleTapZoomScale"), selection: doubleBinding("doubleTapZoomScale", defaultValue: 2.5)) {
                        ForEach(Set([1.5, 2, 2.5, 3, 4, 5, zoom]).sorted(), id: \.self) { scale in
                            Text(String(format: "%.1f×", scale)).tag(scale)
                        }
                    }
                }

                Toggle(
                    l10n.t("showThumbnails"),
                    isOn: boolBinding("showThumbnails", defaultValue: true)
                )

                Toggle(
                    l10n.t("showStatusInfo"),
                    isOn: boolBinding("showStatusInfo", defaultValue: true)
                )

                Stepper(
                    "\(l10n.t("autoTurnPages")): \(String(format: "%.1fs", values["autoModeInterval"]?.doubleValue ?? 2.0))",
                    value: doubleBinding("autoModeInterval", defaultValue: 2.0),
                    in: 1.0...15.0,
                    step: 0.5
                )
            }

            Section {
                NavigationLink {
                    TapZoneSettingsView(client: client, values: $values)
                } label: {
                    Label(l10n.t("tapZones"), systemImage: "hand.tap")
                }

                #if os(macOS)
                NavigationLink {
                    KeyboardShortcutsSettingsView(client: client, values: $values)
                } label: {
                    Label(l10n.t("keyboardShortcuts"), systemImage: "keyboard")
                }

                NavigationLink {
                    MouseWheelSettingsView(client: client, values: $values)
                } label: {
                    Label(l10n.t("mouseWheel"), systemImage: "computermouse")
                }
                #endif
            }
        }
        .navigationTitle(l10n.t("readSettings"))
        .overlay {
            if isLoading && values.isEmpty {
                ProgressView()
            }
        }
        .task {
            defer { isLoading = false }
            if let res = try? await client.getDetailedSettingsSection("read") {
                values = res.values
            }
        }
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                values[key] = .bool(next)
                Task {
                    _ = try? await client.updateDetailedSettingsSection("read", values: [key: .bool(next)])
                }
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                values[key] = .int(next)
                Task {
                    _ = try? await client.updateDetailedSettingsSection("read", values: [key: .int(next)])
                }
            }
        )
    }

    private func doubleBinding(_ key: String, defaultValue: Double) -> Binding<Double> {
        Binding(
            get: { values[key]?.doubleValue ?? defaultValue },
            set: { next in
                values[key] = .double(next)
                Task {
                    _ = try? await client.updateDetailedSettingsSection("read", values: [key: .double(next)])
                }
            }
        )
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                values[key] = .string(next)
                Task {
                    _ = try? await client.updateDetailedSettingsSection("read", values: [key: .string(next)])
                }
            }
        )
    }
}

/// Interactive Tap Zone layout preview & configuration subpage.
@available(iOS 26.0, macOS 26.0, *)
public struct TapZoneSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("interactivePreview")) {
                HStack(spacing: 4) {
                    zoneBox(title: l10n.t("prev"), color: .blue)
                    zoneBox(title: l10n.t("hud"), color: .purple)
                    zoneBox(title: l10n.t("next"), color: .green)
                }
                .frame(height: 120)
                .padding(.vertical, 6)
            }

            Section(l10n.t("behavior")) {
                Toggle(
                    l10n.t("enableTapZoneTurn"),
                    isOn: Binding(
                        get: { values["enableTappingToTurnPage"]?.boolValue ?? true },
                        set: { next in
                            values["enableTappingToTurnPage"] = .bool(next)
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "read",
                                    values: ["enableTappingToTurnPage": .bool(next)]
                                )
                            }
                        }
                    )
                )
                Toggle(
                    l10n.t("reverseTapZonesRTL"),
                    isOn: Binding(
                        get: { values["reverseTurnPageDirection"]?.boolValue ?? false },
                        set: { next in
                            values["reverseTurnPageDirection"] = .bool(next)
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "read",
                                    values: ["reverseTurnPageDirection": .bool(next)]
                                )
                            }
                        }
                    )
                )
            }
        }
        .navigationTitle(l10n.t("tapZones"))
    }

    private func zoneBox(title: String, color: Color) -> some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(color.opacity(0.18))
            .overlay {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(color)
            }
    }
}

/// Keyboard shortcuts reference & configuration for iPadOS / macOS Reader.
@available(iOS 26.0, macOS 26.0, *)
public struct KeyboardShortcutsSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("readerShortcuts")) {
                LabeledContent(l10n.t("previousPage"), value: "← / ↑")
                LabeledContent(l10n.t("nextPage"), value: "→ / ↓ / Space")
                LabeledContent(l10n.t("closeReader"), value: "Esc")
                let binding = values["reloadImageBinding"]?.stringValue ?? "none"
                let presets = ["none", "r", "f5", "mouseButton4", "mouseButton5"]
                Picker(l10n.t("reloadCurrentImage"), selection: Binding(
                    get: { binding },
                    set: { next in
                        Task {
                            do {
                                _ = try await client.updateDetailedSettingsSection("read", values: ["reloadImageBinding": .string(next)])
                                values["reloadImageBinding"] = .string(next)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                        }
                    }
                )) {
                    Text(l10n.t("none")).tag("none")
                    Text("R").tag("r")
                    Text("F5").tag("f5")
                    Text(l10n.t("mouseButton4Name")).tag("mouseButton4")
                    Text(l10n.t("mouseButton5Name")).tag("mouseButton5")
                    if !presets.contains(binding) { Text(binding.uppercased()).tag(binding) }
                }
            }

            Section(l10n.t("behavior")) {
                Toggle(
                    l10n.t("enableKeyboardNav"),
                    isOn: Binding(
                        get: { values["enableKeyboardNavigation"]?.boolValue ?? true },
                        set: { next in
                            values["enableKeyboardNavigation"] = .bool(next)
                            Task {
                                _ = try? await client.updateDetailedSettingsSection(
                                    "read",
                                    values: ["enableKeyboardNavigation": .bool(next)]
                                )
                            }
                        }
                    )
                )
            }
        }
        .navigationTitle(l10n.t("keyboardShortcuts"))
    }
}

/// Mouse wheel scroll sensitivity subpage for macOS / iPadOS pointer devices.
@available(iOS 26.0, macOS 26.0, *)
public struct MouseWheelSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @Binding var values: [String: JSONValue]

    public var body: some View {
        let l10n = client.l10n
        let speed = values["wheelScrollSpeed"]?.doubleValue ?? values["mouseWheelSpeed"]?.doubleValue ?? 1.0
        JHSettingsForm {
            Section(l10n.t("scrollSpeed")) {
                VStack(alignment: .leading) {
                    Text("\(l10n.t("wheelMultiplier")): \(String(format: "%.1fx", speed))")
                        .font(.subheadline.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { speed },
                            set: { next in
                                values["wheelScrollSpeed"] = .double(next)
                                Task {
                                    _ = try? await client.updateDetailedSettingsSection(
                                        "read",
                                        values: ["wheelScrollSpeed": .double(next)]
                                    )
                                }
                            }
                        ),
                        in: 0.5...5.0,
                        step: 0.5
                    )
                }
            }
        }
        .navigationTitle(l10n.t("mouseWheel"))
    }
}
