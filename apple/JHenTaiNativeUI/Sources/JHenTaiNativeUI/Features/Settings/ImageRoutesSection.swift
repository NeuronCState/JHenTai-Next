import SwiftUI

/// Answer of `network.getImageRoutes`.
struct ImageRoutesDTO: Sendable, Equatable, Codable {
    struct Row: Sendable, Equatable, Codable, Identifiable {
        /// Unique within its list.
        var id: String
        /// Missing for this device's own routes, which are named by `kind`.
        var name: String?
        /// `direct`, `system`, `http`, `socks5`, `socks4` or `node`.
        var kind: String
        /// Missing until the route was tested.
        var status: String?
        var latencyMs: Int?
        var bytesPerSecond: Double?
        var active: Bool
        var sameExit: Bool
        var pending: Bool
        var assignedAccount: String?
        var assignedSlotNumber: Int?
    }

    struct Subscription: Sendable, Equatable, Codable {
        var phase = "idle"
        var error: String?
        var host: String?
        var url: String?
        var coreProgress: Double = 0
        var nodeCount = 0
        var checkedCount = 0
        var testedAtMs: Int?
        var isRetesting = false
        var rows: [Row] = []

        var isBusy: Bool { phase != "idle" }
    }

    var concurrency = 1
    var maxConcurrency = 8
    var isMeasuring = false
    var testedAtMs: Int?
    var local: [Row] = []
    /// Missing where the proxy core cannot run.
    var subscription: Subscription?
}

/// Everything about parallel routes in one section: how many to use, this
/// device's own routes and the nodes of a proxy subscription.
@available(iOS 26.0, macOS 26.0, *)
struct ImageRoutesSection: View {
    private static let collapsedRows = 8

    @ObservedObject var client: JHenTaiBridgeClient

    @State private var state = ImageRoutesDTO()
    @State private var showProxy = false
    @State private var showAll = false
    @State private var url = ""
    @State private var syncedUrl: String?

    var body: some View {
        let l10n = client.l10n
        Section {
            concurrencyRow
                .task {
                    // Cancelled by SwiftUI when the page goes away.
                    while !Task.isCancelled {
                        await refresh()
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            if state.subscription != nil {
                Picker("", selection: $showProxy) {
                    Text(l10n.t("routesLocal")).tag(false)
                    Text(l10n.t("routesProxy")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if showProxy, let subscription = state.subscription {
                proxyRows(subscription)
            } else {
                ForEach(state.local) { routeRow($0) }
                footer(
                    source: nil,
                    testing: state.isMeasuring,
                    testedAtMs: state.testedAtMs,
                    action: "measureLocal"
                )
                if state.local.count > 1 {
                    note(l10n.t("routesDirectNote"))
                }
            }
        }
    }

    private var concurrencyRow: some View {
        let l10n = client.l10n
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("routesConcurrency")).font(.headline)
                note(
                    state.concurrency == 1
                        ? l10n.t("routesOff")
                        : l10n.t("routesOn").replacingOccurrences(
                            of: "@count",
                            with: "\(state.concurrency)"
                        )
                )
            }
            Picker(
                "",
                selection: Binding(
                    get: { state.concurrency },
                    set: { next in
                        state.concurrency = next
                        Task { await perform("setConcurrency", ["value": next]) }
                    }
                )
            ) {
                ForEach(1...max(1, state.maxConcurrency), id: \.self) { Text("\($0)").tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
    }

    @ViewBuilder
    private func proxyRows(_ subscription: ImageRoutesDTO.Subscription) -> some View {
        let l10n = client.l10n
        importRow(subscription)
        if subscription.isBusy {
            progressRow(subscription)
        } else if let error = subscription.error {
            Label(l10n.t("proxySubError_\(error)"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.red)
        }
        // Never hide a node that is in use.
        let collapsed = max(Self.collapsedRows, subscription.rows.filter(\.active).count)
        ForEach(showAll ? subscription.rows : Array(subscription.rows.prefix(collapsed))) {
            routeRow($0)
        }
        if subscription.rows.count > collapsed {
            Button(
                showAll
                    ? l10n.t("proxyShowLess")
                    : "\(l10n.t("proxyShowAll")) (\(subscription.rows.count))"
            ) {
                showAll.toggle()
            }
            .buttonStyle(.borderless)
        }
        if let host = subscription.host, !subscription.isBusy {
            footer(
                source: host,
                testing: subscription.isRetesting,
                testedAtMs: subscription.testedAtMs,
                action: "check",
                canDelete: true
            )
        }
    }

    private func importRow(_ subscription: ImageRoutesDTO.Subscription) -> some View {
        let l10n = client.l10n
        let hasSub = subscription.host != nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField(
                    l10n.t("proxySubscriptionUrl"),
                    text: $url,
                    prompt: Text(l10n.t("proxySubscriptionUrl"))
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .autocorrectionDisabled()
                .onSubmit {
                    // macOS may also submit when the field loses focus, which
                    // must not start the check of a saved link over again.
                    if !hasSub { submitLink(hasSub: false) }
                }
                Button(l10n.t(hasSub ? "reload" : "proxySubscriptionImport")) {
                    submitLink(hasSub: hasSub)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!hasSub && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .disabled(subscription.isBusy)
            if !hasSub {
                note(l10n.t("proxyEntryCost"))
            }
        }
    }

    private func progressRow(_ subscription: ImageRoutesDTO.Subscription) -> some View {
        let total = Double(subscription.nodeCount)
        let name = client.l10n.t("proxySubPhase_\(subscription.phase)")
        var value: Double?
        var detail = ""
        switch subscription.phase {
        case "downloadingCore":
            value = subscription.coreProgress
            detail = "\(Int(subscription.coreProgress * 100))%"
        case "checking" where total > 0:
            value = Double(subscription.checkedCount) / total
            detail = "\(subscription.checkedCount)/\(subscription.nodeCount)"
        default:
            break
        }
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("\(name) \(detail)")
                if let value {
                    ProgressView(value: min(1, max(0, value)))
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
            }
            Button(client.l10n.t("cancel")) {
                Task { await perform("cancel") }
            }
        }
    }

    /// Name on the left, latency and speed in columns on the right.
    private func routeRow(_ row: ImageRoutesDTO.Row) -> some View {
        let failed = isFailed(row)
        return HStack(spacing: 10) {
            Image(systemName: icon(row))
                .foregroundStyle(row.active ? Color.accentColor : Color.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title(row)).lineLimit(1)
                if let text = rowNote(row) {
                    Text(text)
                        .font(.caption)
                        .foregroundStyle(row.active ? Color.accentColor : Color.secondary)
                }
            }
            Spacer()
            if row.pending {
                ProgressView().controlSize(.small)
            } else {
                Text(row.latencyMs.map { "\($0) ms" } ?? "—")
                    .frame(width: 64, alignment: .trailing)
                Text(speedText(row.bytesPerSecond))
                    .frame(width: 84, alignment: .trailing)
            }
        }
        .monospacedDigit()
        .foregroundStyle(failed ? Color.secondary : Color.primary)
    }

    private func footer(
        source: String?,
        testing: Bool,
        testedAtMs: Int?,
        action: String,
        canDelete: Bool = false
    ) -> some View {
        let l10n = client.l10n
        let tested: String
        if testing {
            tested = l10n.t("imageRouteTesting")
        } else if let testedAtMs {
            let date = Date(timeIntervalSince1970: Double(testedAtMs) / 1000)
            tested = l10n.t("proxyTestedAt").replacingOccurrences(
                of: "@time",
                with: date.formatted(date: .abbreviated, time: .shortened)
            )
        } else {
            tested = l10n.t("proxyNeverTested")
        }
        return HStack {
            note(source.map { "\($0) · \(tested)" } ?? tested)
            Spacer()
            Button(l10n.t("routesTest")) {
                Task { await perform(action) }
            }
            .disabled(testing)
            if canDelete {
                Button(role: .destructive) {
                    Task { await perform("remove") }
                } label: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel(l10n.t("delete"))
            }
        }
        .buttonStyle(.borderless)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private func icon(_ row: ImageRoutesDTO.Row) -> String {
        switch row.kind {
        case "direct": return "arrow.right"
        case "node": return "globe"
        default: return "shield"
        }
    }

    private func title(_ row: ImageRoutesDTO.Row) -> String {
        switch row.kind {
        case "direct": return client.l10n.t("imageRouteDirect")
        case "node": return row.name ?? ""
        case "system": return client.l10n.t("routeSystemProxy")
        default: return client.l10n.t("\(row.kind)Proxy")
        }
    }

    private func isFailed(_ row: ImageRoutesDTO.Row) -> Bool {
        guard let status = row.status else { return false }
        return status != "usable" && status != "unknownExit"
    }

    private func rowNote(_ row: ImageRoutesDTO.Row) -> String? {
        let l10n = client.l10n
        if row.active {
            if let assigned = row.assignedAccount, !assigned.isEmpty {
                return "\(l10n.t("imageRouteInUse")) · \(assigned)"
            }
            return l10n.t("imageRouteInUse")
        }
        if isFailed(row), let status = row.status { return l10n.t("proxySubStatus_\(status)") }
        if let assigned = row.assignedAccount, !assigned.isEmpty {
            return assigned
        }
        return row.sameExit ? l10n.t("routesSameExit") : nil
    }

    private func speedText(_ speed: Double?) -> String {
        guard let speed else { return "—" }
        return "\(Int64(speed).formatted(.byteCount(style: .binary)))/s"
    }

    private func submitLink(hasSub: Bool) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed != state.subscription?.url?.trimmingCharacters(in: .whitespacesAndNewlines) {
            Task { await perform("import", ["url": trimmed]) }
        } else if hasSub {
            Task { await perform("check") }
        }
    }

    private func syncSubscriptionUrl(_ loaded: ImageRoutesDTO) {
        let remote = loaded.subscription?.url
        if remote != syncedUrl {
            syncedUrl = remote
            if let remote, !remote.isEmpty {
                url = remote
            } else {
                url = ""
            }
        }
    }

    private func refresh() async {
        guard let box = try? await client.transport.invoke(
            method: "network.getImageRoutes",
            arguments: [:]
        ), let loaded = try? box.decode(ImageRoutesDTO.self) else { return }
        if loaded != state {
            state = loaded
            syncSubscriptionUrl(loaded)
        }
    }

    private func perform(_ action: String, _ values: [String: any Sendable] = [:]) async {
        var args = values
        args["action"] = action
        do {
            let box = try await client.transport.invoke(
                method: "network.imageRouteAction",
                arguments: args
            )
            let loaded = try box.decode(ImageRoutesDTO.self)
            state = loaded
            syncSubscriptionUrl(loaded)
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
    }
}
