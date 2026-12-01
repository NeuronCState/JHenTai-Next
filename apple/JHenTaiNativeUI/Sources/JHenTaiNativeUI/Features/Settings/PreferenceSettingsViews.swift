import SwiftUI

/// Preference Settings page + Language selector + Local Blocking Rules management.
@available(iOS 26.0, macOS 26.0, *)
public struct PreferenceSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var selectedLocale: String = "zh_CN"
    @State private var isLoading = true

    private let supportedLocales: [(code: String, label: String)] = [
        ("zh_CN", "简体中文"),
        ("zh_TW", "繁體中文"),
        ("en_US", "English"),
        ("ko_KR", "한국어"),
        ("pt_BR", "Português"),
    ]

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        JHSettingsForm {
            Section(l10n.t("language")) {
                Picker(l10n.t("language"), selection: $selectedLocale) {
                    ForEach(supportedLocales, id: \.code) { item in
                        Text(item.label).tag(item.code)
                    }
                }
                .onChange(of: selectedLocale) { _, nextLocale in
                    guard nextLocale != client.bootstrapState.locale else { return }
                    Task {
                        _ = try? await client.updateSetting(section: "preference", key: "locale", value: nextLocale)
                        _ = try? await client.getLocalizedStrings()
                    }
                }
            }

            Section(l10n.t("blockingRules")) {
                NavigationLink {
                    BlockingRulesView(client: client)
                } label: {
                    Label(l10n.t("blockingRules"), systemImage: "hand.raised.fill")
                }
            }
        }
        .navigationTitle(l10n.t("preferenceAndBlocking"))
        .onAppear {
            selectedLocale = client.bootstrapState.locale.isEmpty ? "zh_CN" : client.bootstrapState.locale
        }
        .task {
            defer { isLoading = false }
            if let res = try? await client.getDetailedSettingsSection("preference") {
                values = res.values
                if let loc = res.values["locale"]?.stringValue, !loc.isEmpty {
                    selectedLocale = loc
                }
            }
        }
    }
}

/// Blocking Rules list backed by `blocking.getRules`, `blocking.addRule`, and `blocking.deleteRule`.
@available(iOS 26.0, macOS 26.0, *)
public struct BlockingRulesView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var groups: [BlockingRuleGroupDTO] = []
    @State private var isLoading = true
    @State private var isAddSheetPresented = false

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && groups.isEmpty {
                ProgressView(l10n.t("loading"))
            } else if groups.isEmpty {
                ContentUnavailableView(
                    l10n.t("noBlockingRules"),
                    systemImage: "hand.raised",
                    description: Text(l10n.t("noBlockingRulesHint"))
                )
            } else {
                List {
                    ForEach(groups) { group in
                        Section("\(l10n.t("group")) \(group.groupId.prefix(8))") {
                            ForEach(Array(group.rules.enumerated()), id: \.offset) { _, rule in
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(rule.target)
                                            .font(.caption.weight(.semibold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                        Text("\(rule.attribute) · \(rule.pattern)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(rule.expression)
                                        .font(.subheadline.monospaced())
                                }
                            }
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task {
                                    _ = try? await client.deleteBlockingRule(groupId: group.groupId)
                                    await load()
                                }
                            } label: {
                                Label(l10n.t("delete"), systemImage: "trash")
                            }
                        }
                    }
                }
                .refreshable { await load() }
            }
        }
        .navigationTitle(l10n.t("blockingRules"))
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    isAddSheetPresented = true
                } label: {
                    Label(l10n.t("addRule"), systemImage: "plus")
                }
            }
        }
        .sheet(isPresented: $isAddSheetPresented) {
            ConfigureBlockingRuleSheet(client: client) {
                isAddSheetPresented = false
                Task { await load() }
            }
        }
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false }
        groups = (try? await client.getBlockingRules()) ?? []
    }
}

/// Sheet to create a new local blocking rule (`blocking.addRule`).
@available(iOS 26.0, macOS 26.0, *)
public struct ConfigureBlockingRuleSheet: View {
    @ObservedObject var client: JHenTaiBridgeClient
    public let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var target: String = "gallery"
    @State private var attribute: String = "title"
    @State private var pattern: String = "like"
    @State private var expression: String = ""
    @State private var isSaving = false

    public init(client: JHenTaiBridgeClient, onSaved: @escaping () -> Void) {
        self.client = client
        self.onSaved = onSaved
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                Picker(l10n.t("target"), selection: $target) {
                    Text(l10n.t("gallery")).tag("gallery")
                    Text(l10n.t("comment")).tag("comment")
                }

                Picker(l10n.t("attribute"), selection: $attribute) {
                    Text(l10n.t("title")).tag("title")
                    Text(l10n.t("uploader")).tag("uploader")
                    Text(l10n.t("tag")).tag("tag")
                    Text(l10n.t("category")).tag("category")
                    Text(l10n.t("commentText")).tag("commentText")
                }

                Picker(l10n.t("matchPattern"), selection: $pattern) {
                    Text(l10n.t("patternContains")).tag("like")
                    Text(l10n.t("patternNotContains")).tag("notLike")
                    Text(l10n.t("patternExact")).tag("equal")
                    Text(l10n.t("patternRegex")).tag("regex")
                }

                TextField(l10n.t("expression"), text: $expression)
            }
            .navigationTitle(l10n.t("newBlockingRule"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(l10n.t("cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(l10n.t("save")) {
                        Task { await save() }
                    }
                    .disabled(expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        do {
            let res = try await client.addBlockingRule(
                target: target,
                attribute: attribute,
                pattern: pattern,
                expression: expression.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if res.ok {
                onSaved()
            }
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}
