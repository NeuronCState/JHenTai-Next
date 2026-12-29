import SwiftUI

/// Applies a settings change immediately, then restores the previous value if that write fails.
///
/// Each call site gets its own generation (`#fileID` + `#line`). A newer edit invalidates
/// an older failure, so a late error cannot roll the control back over a newer value.
@MainActor
enum SettingsWrite {
    private static var generations: [String: Int] = [:]

    static func commit(
        id: String = #fileID + "#" + String(#line),
        client: JHenTaiBridgeClient,
        apply: @MainActor () -> Void,
        restore: @escaping @MainActor () -> Void,
        save: @escaping @MainActor () async throws -> Void
    ) {
        let generation = nextGeneration(stored: generations[id] ?? 0)
        generations[id] = generation
        apply()
        Task { @MainActor in
            do {
                try await save()
            } catch {
                guard shouldRollBack(latest: generations[id] ?? generation, attempt: generation) else { return }
                restore()
                client.showLocalToast(error.localizedDescription)
            }
        }
    }

    static func nextGeneration(stored: Int) -> Int {
        stored &+ 1
    }

    static func shouldRollBack(latest: Int, attempt: Int) -> Bool {
        latest == attempt
    }
}

/// Dart `LocalBlockTargetEnum` / `LocalBlockAttributeEnum` / `LocalBlockPatternEnum` wire names.
/// Pattern lists are exactly `LocalBlockPatternEnum.attributes`.
enum BlockRuleCatalog {
    struct Attribute: Equatable, Sendable {
        let name: String
        let target: String
    }

    static let targets = ["gallery", "comment"]

    static let attributes: [Attribute] = [
        Attribute(name: "title", target: "gallery"),
        Attribute(name: "tag", target: "gallery"),
        Attribute(name: "uploader", target: "gallery"),
        Attribute(name: "gid", target: "gallery"),
        Attribute(name: "userName", target: "comment"),
        Attribute(name: "userId", target: "comment"),
        Attribute(name: "score", target: "comment"),
        Attribute(name: "content", target: "comment"),
    ]

    /// Enum `.name` → attribute names allowed by that pattern. Order matches Dart declaration order.
    static let patternAttributes: [String: Set<String>] = [
        "equal": ["tag", "uploader", "userName", "userId", "gid"],
        "gt": ["score"],
        "gte": ["score"],
        "st": ["score"],
        "ste": ["score"],
        "like": ["title", "tag", "uploader", "userName", "content"],
        "notContain": ["title", "tag", "uploader", "userName"],
        "regex": ["title", "tag", "uploader", "userName", "content"],
    ]

    static let patternOrder = ["equal", "gt", "gte", "st", "ste", "like", "notContain", "regex"]

    static func attributes(forTarget target: String) -> [String] {
        attributes.filter { $0.target == target }.map(\.name)
    }

    static func patterns(forAttribute attribute: String) -> [String] {
        patternOrder.filter { patternAttributes[$0]?.contains(attribute) == true }
    }

    static func isAllowed(target: String, attribute: String, pattern: String) -> Bool {
        guard attributes.contains(where: { $0.name == attribute && $0.target == target }) else { return false }
        return patternAttributes[pattern]?.contains(attribute) == true
    }

    static func normalized(target: String, attribute: String, pattern: String) -> (target: String, attribute: String, pattern: String) {
        let resolvedTarget = targets.contains(target) ? target : targets[0]
        let attrs = attributes(forTarget: resolvedTarget)
        let resolvedAttribute = attrs.contains(attribute) ? attribute : (attrs.first ?? "title")
        let patterns = patterns(forAttribute: resolvedAttribute)
        let resolvedPattern = patterns.contains(pattern) ? pattern : (patterns.first ?? "like")
        return (resolvedTarget, resolvedAttribute, resolvedPattern)
    }
}

/// Preference Settings page + Language selector + Local Blocking Rules management.
@available(iOS 26.0, macOS 26.0, *)
public struct PreferenceSettingsView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var values: [String: JSONValue] = [:]
    @State private var selectedLocale: String = "zh_CN"
    @State private var suppressLocaleSave = false
    @State private var isLoading = true
    @State private var loadError: String?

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
            if let loadError {
                Section {
                    Text(loadError).foregroundStyle(.red)
                    Button(l10n.t("retry")) { Task { await loadPreference() } }
                }
            }
            Section(l10n.t("language")) {
                Picker(l10n.t("language"), selection: $selectedLocale) {
                    ForEach(supportedLocales, id: \.code) { item in
                        Text(item.label).tag(item.code)
                    }
                }
                .onChange(of: selectedLocale) { previousLocale, nextLocale in
                    if suppressLocaleSave {
                        suppressLocaleSave = false
                        return
                    }
                    guard nextLocale != client.bootstrapState.locale else { return }
                    Task {
                        do {
                            _ = try await client.updateSetting(section: "preference", key: "locale", value: nextLocale)
                            _ = try await client.getLocalizedStrings()
                        } catch {
                            suppressLocaleSave = true
                            selectedLocale = previousLocale
                            client.showLocalToast(error.localizedDescription)
                        }
                    }
                }
            }

            Section(l10n.t("settingSecGallery")) {
                preferenceToggle("enableTagZHTranslation")
                tagOrderOptimizationRow(l10n: l10n)
                preferenceToggle("showAllGalleryTitles")
                preferenceToggle("showComments")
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
            let current = client.bootstrapState.locale.isEmpty ? "zh_CN" : client.bootstrapState.locale
            if selectedLocale != current {
                suppressLocaleSave = true
                selectedLocale = current
            }
        }
        .task { await loadPreference() }
    }

    private func preferenceToggle(_ key: String) -> some View {
        Toggle(
            client.l10n.t(key),
            isOn: Binding(
                get: { values[key]?.boolValue ?? false },
                set: { next in
                    let previous = values[key]
                    SettingsWrite.commit(
                        client: client,
                        apply: { values[key] = .bool(next) },
                        restore: { values[key] = previous },
                        save: { try await client.updateDetailedSettingsSection("preference", values: [key: .bool(next)]) }
                    )
                }
            )
        )
        .disabled(values.isEmpty)
    }

    private func tagOrderOptimizationRow(l10n: JHL10n) -> some View {
        let status = values["tagOrderOptimizationState"]?.stringValue ?? "idle"
        let version = values["tagOrderOptimizationVersion"]?.stringValue ?? ""
        let progress = values["tagOrderOptimizationProgress"]?.stringValue ?? ""
        let isEnabled = values["enableTagZHSearchOrderOptimization"]?.boolValue ?? false

        let subtitle: String = {
            if status == "loading" {
                return "\(l10n.t("downloadTagTranslationHint"))\(progress)"
            }
            if status == "success", !version.isEmpty {
                return "\(l10n.t("version")): \(version)"
            }
            if status == "error" {
                return l10n.t("downloadFailed")
            }
            return l10n.t("zhTagSearchOrderOptimizationHint")
        }()

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("zhTagSearchOrderOptimization"))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(status == "error" ? .red : .secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            if status == "loading" {
                ProgressView()
                    .controlSize(.small)
            } else {
                Button {
                    refreshTagOrderOptimization()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(values.isEmpty)
            }
            Toggle(
                "",
                isOn: Binding(
                    get: { isEnabled },
                    set: { next in
                        let previous = values["enableTagZHSearchOrderOptimization"]
                        SettingsWrite.commit(
                            client: client,
                            apply: { values["enableTagZHSearchOrderOptimization"] = .bool(next) },
                            restore: { values["enableTagZHSearchOrderOptimization"] = previous },
                            save: {
                                try await client.updateDetailedSettingsSection(
                                    "preference",
                                    values: ["enableTagZHSearchOrderOptimization": .bool(next)]
                                )
                            }
                        )
                        if next && status != "success" {
                            Task { await pollTagOrderOptimizationStatus() }
                        }
                    }
                )
            )
            .labelsHidden()
            .disabled(values.isEmpty)
        }
    }

    private func refreshTagOrderOptimization() {
        Task {
            do {
                _ = try await client.updateDetailedSettingsSection(
                    "preference",
                    values: ["refreshTagZHSearchOrderOptimization": .bool(true)]
                )
                await pollTagOrderOptimizationStatus()
            } catch {
                client.showLocalToast(error.localizedDescription)
            }
        }
    }

    private func pollTagOrderOptimizationStatus() async {
        for _ in 0..<20 {
            if let res = try? await client.getDetailedSettingsSection("preference") {
                values = res.values
                let state = res.values["tagOrderOptimizationState"]?.stringValue ?? "idle"
                if state != "loading" {
                    return
                }
            }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        }
    }

    private func loadPreference() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let res = try await client.getDetailedSettingsSection("preference")
            values = res.values
            loadError = nil
            if let loc = res.values["locale"]?.stringValue, !loc.isEmpty, loc != selectedLocale {
                suppressLocaleSave = true
                selectedLocale = loc
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

/// Blocking Rules list backed by `blocking.getRules`, `blocking.addRule`, and `blocking.deleteRule`.
@available(iOS 26.0, macOS 26.0, *)
public struct BlockingRulesView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    @State private var groups: [BlockingRuleGroupDTO] = []
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isAddSheetPresented = false
    @State private var groupPendingDelete: String?

    public init(client: JHenTaiBridgeClient) {
        self.client = client
    }

    public var body: some View {
        let l10n = client.l10n
        Group {
            if isLoading && groups.isEmpty {
                ProgressView(l10n.t("loading"))
            } else if let errorMessage, groups.isEmpty {
                ContentUnavailableView {
                    Label(l10n.t("unableToLoad"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button(l10n.t("retry")) { Task { await load() } }
                        .buttonStyle(.borderedProminent)
                }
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
                                groupPendingDelete = group.groupId
                            } label: {
                                Label(l10n.t("delete"), systemImage: "trash")
                            }
                        }
                    }
                }
                .confirmationDialog(
                    l10n.t("delete"),
                    isPresented: Binding(
                        get: { !client.isLocked && groupPendingDelete != nil },
                        set: { if !$0 { groupPendingDelete = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: groupPendingDelete
                ) { groupId in
                    Button(l10n.t("delete"), role: .destructive) {
                        Task {
                            do {
                                _ = try await client.deleteBlockingRule(groupId: groupId)
                            } catch {
                                client.showLocalToast(error.localizedDescription)
                            }
                            await load()
                        }
                    }
                    Button(l10n.t("cancel"), role: .cancel) {}
                } message: { _ in
                    Text(l10n.t("deleteRuleGroupConfirm"))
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
        .sheet(isPresented: $isAddSheetPresented.gated(by: client.isLocked)) {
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
        errorMessage = nil
        defer { isLoading = false }
        do {
            groups = try await client.getBlockingRules()
        } catch {
            errorMessage = error.localizedDescription
        }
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
    @State private var errorMessage: String?

    public init(client: JHenTaiBridgeClient, onSaved: @escaping () -> Void) {
        self.client = client
        self.onSaved = onSaved
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            JHSettingsForm {
                Picker(l10n.t("target"), selection: $target) {
                    ForEach(BlockRuleCatalog.targets, id: \.self) { name in
                        Text(l10n.t(name)).tag(name)
                    }
                }
                .onChange(of: target) { _, newValue in
                    let next = BlockRuleCatalog.normalized(target: newValue, attribute: attribute, pattern: pattern)
                    attribute = next.attribute
                    pattern = next.pattern
                }

                Picker(l10n.t("attribute"), selection: $attribute) {
                    ForEach(BlockRuleCatalog.attributes(forTarget: target), id: \.self) { name in
                        Text(l10n.t(name)).tag(name)
                    }
                }
                .onChange(of: attribute) { _, newValue in
                    let next = BlockRuleCatalog.normalized(target: target, attribute: newValue, pattern: pattern)
                    if pattern != next.pattern {
                        pattern = next.pattern
                    }
                }

                Picker(l10n.t("matchPattern"), selection: $pattern) {
                    ForEach(BlockRuleCatalog.patterns(forAttribute: attribute), id: \.self) { name in
                        Text(patternLabel(name, l10n: l10n)).tag(name)
                    }
                }

                TextField(l10n.t("expression"), text: $expression)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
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
                    .disabled(
                        expression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || isSaving
                            || !BlockRuleCatalog.isAllowed(target: target, attribute: attribute, pattern: pattern)
                    )
                }
            }
        }
        .jhSettingsSheet()
        .presentationDetents([.medium])
    }

    private func patternLabel(_ name: String, l10n: JHL10n) -> String {
        switch name {
        case "gt": return ">"
        case "gte": return ">="
        case "st": return "<"
        case "ste": return "<="
        case "equal": return l10n.t("patternExact")
        case "like": return l10n.t("patternContains")
        case "notContain": return l10n.t("patternNotContains")
        case "regex": return l10n.t("patternRegex")
        default: return name
        }
    }

    private func save() async {
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        let selection = BlockRuleCatalog.normalized(target: target, attribute: attribute, pattern: pattern)
        guard BlockRuleCatalog.isAllowed(target: selection.target, attribute: selection.attribute, pattern: selection.pattern) else {
            errorMessage = client.t("unableToLoad")
            return
        }
        do {
            let res = try await client.addBlockingRule(
                target: selection.target,
                attribute: selection.attribute,
                pattern: selection.pattern,
                expression: expression.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            if res.ok {
                onSaved()
            } else {
                errorMessage = client.t("unableToLoad")
                client.showLocalToast(errorMessage ?? "")
            }
        } catch {
            errorMessage = error.localizedDescription
            client.showLocalToast(error.localizedDescription)
        }
    }
}
