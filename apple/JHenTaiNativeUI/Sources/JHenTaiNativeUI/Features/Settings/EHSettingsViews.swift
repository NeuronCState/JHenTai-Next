import SwiftUI

/// EH Settings page + My Tags / Tag Sets navigation.
@available(iOS 26.0, macOS 26.0, *)
public struct EHSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var isLoading = true

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("ehAndTagSets")) {
                Picker(
                    l10n.t("activeSite"),
                    selection: Binding(
                        get: { values["site"]?.stringValue ?? client.bootstrapState.site },
                        set: { next in
                            values["site"] = .string(next)
                            Task {
                                _ = try? await client.updateDetailedSettingsSection("eh", values: ["site": .string(next)])
                            }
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
                    isOn: boolBinding("enableTagTranslation", defaultValue: true)
                )
            }
        }
        .navigationTitle(l10n.t("ehSettings"))
        .task {
            defer { isLoading = false }
            if let res = try? await client.getDetailedSettingsSection("eh") {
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
                    _ = try? await client.updateDetailedSettingsSection("eh", values: [key: .bool(next)])
                }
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
                                            _ = try? await client.updateTagSet(tagSetNo: tagSetNo, enable: next)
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
                                            _ = try? await client.updateTagSet(
                                                tagSetNo: tagSetNo,
                                                tagId: tag.tagId,
                                                watched: !tag.watched
                                            )
                                            await load()
                                        }
                                    } label: {
                                        Image(systemName: tag.watched ? "eye.fill" : "eye.slash")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        Task {
                                            _ = try? await client.deleteTagSetEntry(
                                                tagSetNo: tagSetNo,
                                                watchedTagId: tag.tagId
                                            )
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
