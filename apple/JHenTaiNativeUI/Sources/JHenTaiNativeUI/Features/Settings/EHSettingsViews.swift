import SwiftUI

/// EH Settings page + My Tags / Tag Sets navigation.
@available(iOS 26.0, macOS 26.0, *)
public struct EHSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true
    @State private var loadError: String?
    @State private var imageLimits: ImageLimitsDTO?
    @State private var isLoadingImageLimits = false
    @State private var isResettingImageLimits = false
    @State private var imageLimitsError: String?
    @State private var isConfirmingResetLimits = false

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadEH() } }
                }
            }
            Section(l10n.t("ehAndTagSets")) {
                Picker(
                    l10n.t("activeSite"),
                    selection: Binding(
                        get: { values["site"]?.stringValue ?? client.bootstrapState.site },
                        set: { next in
                            let previous = values["site"]
                            SettingsWrite.commit(
                                client: client,
                                apply: { values["site"] = .string(next) },
                                restore: { values["site"] = previous },
                                save: { try await client.updateDetailedSettingsSection("eh", values: ["site": .string(next)]) }
                            )
                        }
                    )
                ) {
                    Text("E-Hentai").tag("EH")
                    Text("ExHentai").tag("EX")
                }
                .pickerStyle(.segmented)

                NavigationLink {
                    TagSetsView(client: client)
                } label: {
                    Label(l10n.t("myTagSets"), systemImage: "tag.fill")
                }
            }

            Section(l10n.t("ehConfig")) {
                Toggle(
                    l10n.t("redirectToEH"),
                    isOn: boolBinding("redirect2Eh", defaultValue: true)
                )
                Toggle(
                    l10n.t("enableTagTranslation"),
                    isOn: boolBinding("enableTagTranslation", defaultValue: false)
                )
            }

            Section(l10n.t("imageLimits")) {
                if !client.bootstrapState.hasLoggedIn {
                    Text(l10n.t("guest"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(l10n.t("imageLimits"))
                            if let limits = imageLimits {
                                if limits.isDonator {
                                    Text("\(l10n.t("resetCost")) \(limits.resetCost) GP")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text(l10n.t("isNotDonator"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else if let imageLimitsError {
                                Text(imageLimitsError)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .lineLimit(2)
                            }
                        }
                        Spacer()
                        if isLoadingImageLimits || isResettingImageLimits {
                            ProgressView()
                                .controlSize(.small)
                        } else if let limits = imageLimits, limits.isDonator {
                            Text("\(limits.currentConsumption) / \(limits.totalLimit)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task { await loadImageLimits() }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .buttonStyle(.borderless)
                        .disabled(isLoadingImageLimits || isResettingImageLimits)
                    }

                    if let limits = imageLimits, limits.isDonator {
                        let safeTotal = max(limits.totalLimit, 1)
                        ProgressView(
                            value: Double(min(limits.currentConsumption, safeTotal)),
                            total: Double(safeTotal)
                        )
                        Button(role: .destructive) {
                            isConfirmingResetLimits = true
                        } label: {
                            Label(l10n.t("resetImageQuota"), systemImage: "arrow.counterclockwise")
                        }
                        .disabled(isLoadingImageLimits || isResettingImageLimits || limits.currentConsumption == 0)
                    } else if imageLimitsError != nil && !isLoadingImageLimits {
                        Button(l10n.t("retry")) {
                            Task { await loadImageLimits() }
                        }
                    }
                }
            }
        }
        .navigationTitle(l10n.t("ehSettings"))
        .alert(
            l10n.t("resetImageQuota"),
            isPresented: $isConfirmingResetLimits.gated(by: client.isLocked)
        ) {
            Button(l10n.t("cancel"), role: .cancel) {}
            Button(l10n.t("resetImageQuota"), role: .destructive) {
                Task { await resetImageLimits() }
            }
        } message: {
            if let limits = imageLimits {
                Text("\(l10n.t("resetCost")) \(limits.resetCost) GP")
            }
        }
        .task {
            await loadEH()
            if client.bootstrapState.hasLoggedIn {
                await loadImageLimits()
            }
        }
    }

    private func loadEH() async {
        isLoading = true
        defer { isLoading = false }
        do {
            values = try await client.getDetailedSettingsSection("eh").values
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func loadImageLimits() async {
        guard !isLoadingImageLimits else { return }
        isLoadingImageLimits = true
        imageLimitsError = nil
        defer { isLoadingImageLimits = false }
        do {
            imageLimits = try await client.getImageLimits()
        } catch {
            imageLimitsError = error.localizedDescription
        }
    }

    private func resetImageLimits() async {
        guard !isResettingImageLimits else { return }
        isResettingImageLimits = true
        defer { isResettingImageLimits = false }
        do {
            imageLimits = try await client.resetImageLimits()
            imageLimitsError = nil
        } catch {
            client.showLocalToast("\(client.t("fetchImageQuotaFailed")): \(error.localizedDescription)")
        }
    }

    private func boolBinding(_ key: String, defaultValue: Bool) -> Binding<Bool> {
        Binding(
            get: { values[key]?.boolValue ?? defaultValue },
            set: { next in
                let previous = values[key]
                SettingsWrite.commit(
                    id: "eh.\(key)",
                    client: client,
                    apply: { values[key] = .bool(next) },
                    restore: { values[key] = previous },
                    save: { try await client.updateDetailedSettingsSection("eh", values: [key: .bool(next)]) }
                )
            }
        )
    }
}

/// Native Tag Sets manager backed by `eh.getTagSets`, `eh.updateTagSet`, and `eh.deleteTagSet`.
@available(iOS 26.0, macOS 26.0, *)
public struct TagSetsView: View {
    @ObservedObject var client: JHenTaiBridgeClient

    @State private var tagSetNo: Int = 1
    @State private var data: TagSetsResponse?
    @State private var isLoading = true
    @State private var errorMessage: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && data == nil {
                ProgressView(l10n.t("loading"))
            } else if let errorMessage, data == nil {
                ContentUnavailableView {
                    Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(l10n.t("retry")) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if let data {
                List {
                    if !data.tagSetNames.isEmpty {
                        Section(l10n.t("tagSet")) {
                            Picker(l10n.t("activeSet"), selection: $tagSetNo) {
                                ForEach(Array(data.tagSetNames.enumerated()), id: \.offset) { idx, name in
                                    Text(name).tag(idx + 1)
                                }
                            }
                            Toggle(
                                l10n.t("enableTagSet"),
                                isOn: Binding(
                                    get: { data.enabled },
                                    set: { next in
                                        Task {
                                            do {
                                                _ = try await client.updateTagSet(tagSetNo: tagSetNo, enable: next)
                                            } catch {
                                                client.showLocalToast(error.localizedDescription)
                                            }
                                            await load()
                                        }
                                    }
                                )
                            )
                        }
                    }

                    Section("\(l10n.t("tags")) (\(data.tags.count))") {
                        if data.tags.isEmpty {
                            Text(l10n.t("noTagsInSet"))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(data.tags) { tag in
                                HStack {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(tag.tagName ?? "\(tag.namespace):\(tag.key)")
                                            .font(.subheadline.weight(.medium))
                                        HStack(spacing: 8) {
                                            Text("\(l10n.t("weight")): \(tag.weight)")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                            if tag.watched {
                                                Text(l10n.t("watched"))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.green)
                                            }
                                            if tag.hidden {
                                                Text(l10n.t("hidden"))
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(.red)
                                            }
                                        }
                                    }
                                    Spacer()
                                    Button {
                                        Task {
                                            do {
                                                _ = try await client.updateTagSet(
                                                    tagSetNo: tagSetNo,
                                                    tagId: tag.tagId,
                                                    watched: !tag.watched
                                                )
                                            } catch {
                                                client.showLocalToast(error.localizedDescription)
                                            }
                                            await load()
                                        }
                                    } label: {
                                        Image(systemName: tag.watched ? "eye.fill" : "eye.slash")
                                            .jhTouchTarget()
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(l10n.t(tag.watched ? "unwatchTag" : "watchTag"))
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        Task {
                                            do {
                                                _ = try await client.deleteTagSetEntry(
                                                    tagSetNo: tagSetNo,
                                                    watchedTagId: tag.tagId
                                                )
                                            } catch {
                                                client.showLocalToast(error.localizedDescription)
                                            }
                                            await load()
                                        }
                                    } label: {
                                        Label(l10n.t("delete"), systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(l10n.t("myTagSets"))
        .task(id: tagSetNo) {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            data = try await client.getTagSets(tagSetNo: tagSetNo)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
