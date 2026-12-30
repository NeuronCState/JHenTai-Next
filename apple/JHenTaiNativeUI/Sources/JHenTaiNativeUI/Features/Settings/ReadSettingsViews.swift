import SwiftUI

/// Dart read-setting defaults and the preload dropdown (`0, 1, 2, 3, 5, 8, 10`).
enum ReadSettingDefaults {
    static let preloadPageCounts = [0, 1, 2, 3, 5, 8, 10]
    static let doubleTapToScaleUpDefault = false

    /// Mobile (including iOS) uses `top2bottomList`; desktop uses `left2rightList`.
    static func readDirection(isMobile: Bool) -> String {
        isMobile ? "top2bottomList" : "left2rightList"
    }

    static func preloadOptions(including current: Int) -> [Int] {
        guard !preloadPageCounts.contains(current) else { return preloadPageCounts }
        return (preloadPageCounts + [current]).sorted()
    }
}

/// Read Settings hub + TapZone, Keyboard Shortcuts, and Mouse Wheel subpages.
@available(iOS 26.0, macOS 26.0, *)
public struct ReadSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        #if os(macOS)
        let defaultDirection = ReadSettingDefaults.readDirection(isMobile: false)
        #else
        let defaultDirection = ReadSettingDefaults.readDirection(isMobile: true)
        #endif
        let preloadCount = values["preloadPageCount"]?.intValue ?? 2
        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadRead() } }
                }
            }
            Section(l10n.t("readingMode")) {
                Picker(
                    l10n.t("readDirection"),
                    selection: Binding<String>(
                        get: {
                            let raw = values["readDirection"]?.stringValue ?? defaultDirection
                            if raw == NativeReadDirection.left2rightDoubleColumn.rawValue {
                                return NativeReadDirection.left2rightSinglePage.rawValue
                            }
                            if raw == NativeReadDirection.right2leftDoubleColumn.rawValue {
                                return NativeReadDirection.right2leftSinglePage.rawValue
                            }
                            return raw
                        },
                        set: { next in
                            let previous = values["readDirection"]
                            SettingsWrite.commit(
                                id: "read.readDirection",
                                client: client,
                                apply: { values["readDirection"] = .string(next) },
                                restore: { values["readDirection"] = previous },
                                save: { try await client.updateDetailedSettingsSection("read", values: ["readDirection": .string(next)]) }
                            )
                        }
                    )
                ) {
                    ForEach(NativeReadDirection.allCases.filter {
                        $0 != .left2rightDoubleColumn && $0 != .right2leftDoubleColumn
                    }) { direction in
                        Text(l10n.t(direction.rawValue)).tag(direction.rawValue)
                    }
                }

                Picker(
                    "\(l10n.t("preloadPageCount")): \(preloadCount)",
                    selection: intBinding("preloadPageCount", defaultValue: 2)
                ) {
                    ForEach(ReadSettingDefaults.preloadOptions(including: preloadCount), id: \.self) { count in
                        Text("\(count)").tag(count)
                    }
                }

                Toggle(
                    l10n.t("enableImmersiveMode"),
                    isOn: boolBinding("enableImmersiveMode", defaultValue: true)
                )

                Toggle(
                    l10n.t("keepScreenAwake"),
                    isOn: boolBinding("keepScreenAwakeWhenReading", defaultValue: true)
                )
            }

            Section(l10n.t("settingSecDisplay")) {
                Picker(l10n.t("readerBackground"), selection: stringBinding("readerBackground", defaultValue: "black")) {
                    ForEach(["black", "darkGrey", "white"], id: \.self) { background in
                        Text(l10n.t("readerBackground_\(background)")).tag(background)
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
            }

            Section(l10n.t("settingSecPaging")) {
                #if os(iOS)
                Toggle(
                    l10n.t("volumeButtonPaging"),
                    isOn: boolBinding("enablePageTurnByVolumeKeys", defaultValue: false)
                )
                #endif

                Toggle(l10n.t("enablePageTurnAnime"), isOn: boolBinding("enablePageTurnAnime", defaultValue: true))
                if values["enablePageTurnAnime"]?.boolValue == false {
                    Toggle(l10n.t("enableSwipePageTurnAnimation"), isOn: boolBinding("enableSwipePageTurnAnimation", defaultValue: true))
                }

                Toggle(
                    l10n.t("doubleTapZoom"),
                    isOn: boolBinding("enableDoubleTapToScaleUp", defaultValue: ReadSettingDefaults.doubleTapToScaleUpDefault)
                )

                if values["enableDoubleTapToScaleUp"]?.boolValue ?? ReadSettingDefaults.doubleTapToScaleUpDefault {
                    let zoom = values["doubleTapZoomScale"]?.doubleValue ?? 2.5
                    Picker(l10n.t("doubleTapZoomScale"), selection: doubleBinding("doubleTapZoomScale", defaultValue: 2.5)) {
                        ForEach(Set([1.5, 2, 2.5, 3, 4, 5, zoom]).sorted(), id: \.self) { scale in
                            Text(String(format: "%.1f×", scale)).tag(scale)
                        }
                    }
                }

                Stepper(
                    "\(l10n.t("autoTurnPages")): \(String(format: "%.1fs", values["autoModeInterval"]?.doubleValue ?? 3.0))",
                    value: doubleBinding("autoModeInterval", defaultValue: 3.0),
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
        .task { await loadRead() }
    }

    private func loadRead() async {
        isLoading = true
        defer { isLoading = false }
        do {
            values = try await client.getDetailedSettingsSection("read").values
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "read.\(key)",
                    client: client,
                    apply: { values[key] = .bool(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("read", values: [key: .bool(next)]) }
                )
            }
        )
    }

    private func intBinding(_ key: String, defaultValue: Int) -> Binding<Int> {
        Binding(
            get: { values[key]?.intValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "read.\(key)",
                    client: client,
                    apply: { values[key] = .int(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("read", values: [key: .int(next)]) }
                )
            }
        )
    }

    private func doubleBinding(_ key: String, defaultValue: Double) -> Binding<Double> {
        Binding(
            get: { values[key]?.doubleValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "read.\(key)",
                    client: client,
                    apply: { values[key] = .double(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("read", values: [key: .double(next)]) }
                )
            }
        )
    }

    private func stringBinding(_ key: String, defaultValue: String) -> Binding<String> {
        Binding(
            get: { values[key]?.stringValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "read.\(key)",
                    client: client,
                    apply: { values[key] = .string(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("read", values: [key: .string(next)]) }
                )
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
                            let previous = values["enableTappingToTurnPage"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["enableTappingToTurnPage"] = .bool(next) },
                                restore: { values["enableTappingToTurnPage"] = previous },
                                save: {
                                    try await client.updateDetailedSettingsSection(
                                        "read",
                                        values: ["enableTappingToTurnPage": .bool(next)]
                                    )
                                }
                            )
                        }
                    )
                )
                Toggle(
                    l10n.t("reverseTapZonesRTL"),
                    isOn: Binding(
                        get: { values["reverseTurnPageDirection"]?.boolValue ?? false },
                        set: { next in
                            let previous = values["reverseTurnPageDirection"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["reverseTurnPageDirection"] = .bool(next) },
                                restore: { values["reverseTurnPageDirection"] = previous },
                                save: {
                                    try await client.updateDetailedSettingsSection(
                                        "read",
                                        values: ["reverseTurnPageDirection": .bool(next)]
                                    )
                                }
                            )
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
                            let previous = values["enableKeyboardNavigation"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["enableKeyboardNavigation"] = .bool(next) },
                                restore: { values["enableKeyboardNavigation"] = previous },
                                save: {
                                    try await client.updateDetailedSettingsSection(
                                        "read",
                                        values: ["enableKeyboardNavigation": .bool(next)]
                                    )
                                }
                            )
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
        let speed = values["wheelScrollSpeed"]?.doubleValue ?? values["mouseWheelSpeed"]?.doubleValue ?? 5.0
        JHSettingsForm {
            Section(l10n.t("scrollSpeed")) {
                VStack(alignment: .leading) {
                    Text("\(l10n.t("wheelMultiplier")): \(String(format: "%.1fx", speed))")
                        .font(.subheadline.monospacedDigit())
                    Slider(
                        value: Binding(
                            get: { speed },
                            set: { next in
                                let previous = values["wheelScrollSpeed"]
                                SettingsWrite.commit(
                                    client: client,
                                    apply: { values["wheelScrollSpeed"] = .double(next) },
                                    restore: { values["wheelScrollSpeed"] = previous },
                                    save: {
                                        try await client.updateDetailedSettingsSection(
                                            "read",
                                            values: ["wheelScrollSpeed": .double(next)]
                                        )
                                    }
                                )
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
