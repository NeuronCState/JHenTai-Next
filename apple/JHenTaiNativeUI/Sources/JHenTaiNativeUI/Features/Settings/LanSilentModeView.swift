import LocalAuthentication
import SwiftUI

#if os(macOS)
@available(macOS 26.0, *)
public struct LanSilentModeView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let onExit: () -> Void

    @State private var stats: LanHostDashboardStatsDTO?
    @State private var models: [AIModelItemDTO] = []
    @State private var isLoading = true
    @State private var isAuthenticatingExit = false

    public init(client: JHenTaiBridgeClient, onExit: @escaping () -> Void) {
        self.client = client
        self.onExit = onExit
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    statusBanner(l10n: l10n)
                    statsGrid(l10n: l10n)
                    connectedDevicesSection(l10n: l10n)
                    quickModelDownloadsSection(l10n: l10n)
                }
                .padding(24)
                .frame(maxWidth: 920)
                .frame(maxWidth: .infinity)
            }
            .background(Color(nsColor: .windowBackgroundColor))
            .navigationTitle(l10n.t("lanSilentMode"))
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        Task { await refresh() }
                    } label: {
                        Label(l10n.t("refresh"), systemImage: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await handleExitTapped() }
                    } label: {
                        Label(l10n.t("lanExitSilentMode"), systemImage: "rectangle.portrait.and.arrow.right")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isAuthenticatingExit)
                }
            }
        }
        .task {
            _ = try? await client.setLanSilentMode(true)
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                await refresh()
            }
        }
    }

    @MainActor
    private func handleExitTapped() async {
        guard !isAuthenticatingExit else { return }
        if client.bootstrapState.lockEnabled {
            isAuthenticatingExit = true
            defer { isAuthenticatingExit = false }

            let context = LAContext()
            var authError: NSError?
            let policy: LAPolicy = .deviceOwnerAuthentication
            guard context.canEvaluatePolicy(policy, error: &authError) else {
                client.showLocalToast(authError?.localizedDescription ?? client.t("appLocked"))
                return
            }
            do {
                let success = try await context.evaluatePolicy(
                    policy,
                    localizedReason: client.t("lanExitSilentMode")
                )
                guard success else { return }
            } catch {
                client.showLocalToast(error.localizedDescription)
                return
            }
        }

        _ = try? await client.setLanSilentMode(false)
        onExit()
    }

    @ViewBuilder
    private func statusBanner(l10n: JHL10n) -> some View {
        HStack(spacing: 12) {
            Circle()
                .fill(Color.green)
                .frame(width: 10, height: 10)
            VStack(alignment: .leading, spacing: 2) {
                Text(l10n.t("lanSilentModeActiveTitle"))
                    .font(.headline)
                Text(l10n.t("lanSilentModeActiveHint"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(16)
        .jhGlassCard(cornerRadius: 16)
    }

    @ViewBuilder
    private func statsGrid(l10n: JHL10n) -> some View {
        let columns = [GridItem(.adaptive(minimum: 185), spacing: 12)]
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("lanHostStorageOverview"))
                .font(.headline)

            LazyVGrid(columns: columns, spacing: 12) {
                metricCard(
                    title: l10n.t("lanLocalGalleryCount"),
                    value: "\(stats?.totalGalleryCount ?? 0)",
                    detail: "\(l10n.t("download")): \(stats?.downloadedGalleryCount ?? 0) · \(l10n.t("local")): \(stats?.localGalleryCount ?? 0)",
                    systemImage: "books.vertical"
                )
                metricCard(
                    title: l10n.t("lanLocalFileSize"),
                    value: formatBytes(stats?.localDownloadBytes ?? 0),
                    detail: l10n.t("download"),
                    systemImage: "folder"
                )
                metricCard(
                    title: l10n.t("cacheSize"),
                    value: formatBytes(stats?.localCacheBytes ?? 0),
                    detail: l10n.t("lanShareImageCache"),
                    systemImage: "internaldrive"
                )
                metricCard(
                    title: l10n.t("lanTrafficTotal"),
                    value: formatBytes(stats?.totalTransferredBytes ?? 0),
                    detail: "↑ \(formatBytes(stats?.sentBytes ?? 0)) · ↓ \(formatBytes(stats?.receivedBytes ?? 0))",
                    systemImage: "arrow.up.arrow.down.circle"
                )
            }
        }
    }

    private func metricCard(title: String, value: String, detail: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold))
            Text(detail)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .jhGlassCard(cornerRadius: 14)
    }

    @ViewBuilder
    private func connectedDevicesSection(l10n: JHL10n) -> some View {
        let devices = stats?.connectedDevices ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text("\(l10n.t("lanConnectedDevices")) (\(devices.count))")
                .font(.headline)

            if devices.isEmpty {
                HStack(spacing: 10) {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 8, height: 8)
                    Text(l10n.t("lanNoConnectedDevices"))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
                .jhGlassCard(cornerRadius: 14)
            } else {
                VStack(spacing: 8) {
                    ForEach(devices) { device in
                        HStack(spacing: 12) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 8, height: 8)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.subheadline.weight(.semibold))
                                Text("↑ \(formatBytes(device.sentBytes)) · ↓ \(formatBytes(device.receivedBytes))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(formatBytes(device.transferredBytes))
                                .font(.subheadline.weight(.medium))
                        }
                        .padding(12)
                        .jhGlassCard(cornerRadius: 12)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func quickModelDownloadsSection(l10n: JHL10n) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(l10n.t("lanQuickModelDownloads"))
                .font(.headline)

            if models.isEmpty && isLoading {
                ProgressView()
            } else {
                VStack(spacing: 8) {
                    ForEach(models) { model in
                        let liveProgress = client.aiModelProgress["\(model.area):\(model.id)"]
                        let progress = liveProgress?.progress ?? model.progress
                        let downloading = model.isDownloading || (liveProgress != nil && progress < 1.0)
                        HStack(spacing: 12) {
                            Image(systemName: model.isInstalled ? "checkmark.circle.fill" : "arrow.down.circle")
                                .foregroundStyle(model.isInstalled ? .green : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name)
                                    .font(.subheadline.weight(.medium))
                                Text([model.area, model.sizeLabel].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if model.isInstalled {
                                Text(l10n.t("lanModelInstalled"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            } else if downloading {
                                ProgressView(value: min(1.0, max(0.0, progress)))
                                    .frame(width: 90)
                            } else {
                                Button(l10n.t("download")) {
                                    Task {
                                        _ = try? await client.downloadAIModel(id: model.id, area: model.area)
                                        await refresh()
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                            }
                        }
                        .padding(12)
                        .jhGlassCard(cornerRadius: 12)
                    }
                }
            }
        }
    }

    private func refresh() async {
        defer { isLoading = false }
        async let loadedStats = try? client.getLanHostDashboardStats()
        async let loadedModels = try? client.listAIModels()
        let (s, m) = await (loadedStats, loadedModels)
        if let s { stats = s }
        if let m { models = m }
    }

    private func formatBytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
#endif
