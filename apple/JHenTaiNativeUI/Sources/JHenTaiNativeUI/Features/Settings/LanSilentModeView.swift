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
    @State private var isExitPinPresented = false
    @State private var exitPin = ""
    @State private var exitPinError: String?
    @State private var loadError: String?

    public init(client: JHenTaiBridgeClient, onExit: @escaping () -> Void) {
        self.client = client
        self.onExit = onExit
    }

    public var body: some View {
        let l10n = client.l10n
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let loadError {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loadError)
                                .font(.footnote)
                                .foregroundStyle(.red)
                            Button(l10n.t("retry")) { Task { await refresh() } }
                        }
                    }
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
            .alert(l10n.t("lanExitSilentMode"), isPresented: $isExitPinPresented) {
                SecureField(l10n.t("password"), text: $exitPin)
                Button(l10n.t("cancel"), role: .cancel) {
                    exitPin = ""
                    exitPinError = nil
                }
                Button(l10n.t("unlock")) {
                    Task { await confirmExitPin() }
                }
            } message: {
                Text(exitPinError ?? l10n.t("setPasswordHint"))
            }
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
            do {
                _ = try await client.setLanSilentMode(true)
            } catch {
                client.showLocalToast(error.localizedDescription)
            }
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
        let policy = client.bootstrapState.appLockPolicy
        guard policy.lockEnabled else {
            await leaveSilentMode()
            return
        }
        if policy.offersPassword {
            // An app PIN must not fall through to the device passcode.
            if policy.offersBiometric {
                let unlocked = await evaluateBiometric(hasAppPassword: true)
                if unlocked {
                    await leaveSilentMode()
                    return
                }
            }
            exitPin = ""
            exitPinError = nil
            isExitPinPresented = true
            return
        }
        isAuthenticatingExit = true
        defer { isAuthenticatingExit = false }
        let unlocked = await evaluateBiometric(hasAppPassword: false)
        guard unlocked else { return }
        await leaveSilentMode()
    }

    @MainActor
    private func confirmExitPin() async {
        let policy = client.bootstrapState.appLockPolicy
        guard AppLockPin.unlocks(pin: exitPin, encryptedPassword: policy.encryptedPassword) else {
            exitPinError = client.t("passwordNotMatchHint")
            exitPin = ""
            isExitPinPresented = true
            return
        }
        exitPin = ""
        exitPinError = nil
        await leaveSilentMode()
    }

    @MainActor
    private func evaluateBiometric(hasAppPassword: Bool) async -> Bool {
        guard let policy = AppLockPresentation.authenticationPolicy(
            enableBiometricAuth: true,
            hasAppPassword: hasAppPassword
        ) else { return false }
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(policy, error: &authError) else {
            if hasAppPassword { return false }
            client.showLocalToast(authError?.localizedDescription ?? client.t("appLocked"))
            return false
        }
        do {
            return try await context.evaluatePolicy(policy, localizedReason: client.t("lanExitSilentMode"))
        } catch {
            if !hasAppPassword {
                client.showLocalToast(error.localizedDescription)
            }
            return false
        }
    }

    @MainActor
    private func leaveSilentMode() async {
        do {
            _ = try await client.setLanSilentMode(false)
            onExit()
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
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
                        let live = client.aiModelProgress["\(model.area):\(model.id)"]
                        let isInstalled = (live?.status == "installed") || (live == nil && model.isInstalled)
                        let isDownloading = (live?.status == "downloading") || (live == nil && model.isDownloading)
                        let isFailed = live?.status == "failed"
                        let progress = live?.progress ?? model.progress
                        HStack(spacing: 12) {
                            Image(systemName: isInstalled ? "checkmark.circle.fill" : (isFailed ? "exclamationmark.circle" : "arrow.down.circle"))
                                .foregroundStyle(isInstalled ? .green : (isFailed ? .red : .secondary))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.name)
                                    .font(.subheadline.weight(.medium))
                                Text([model.area, model.sizeLabel].compactMap { $0 }.joined(separator: " · "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                if isFailed, let err = live?.error, !err.isEmpty {
                                    Text(err)
                                        .font(.caption2)
                                        .foregroundStyle(.red)
                                }
                            }
                            Spacer()
                            if isInstalled {
                                Text(l10n.t("lanModelInstalled"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.green)
                            } else if isDownloading {
                                ProgressView(value: min(1.0, max(0.0, progress)))
                                    .frame(width: 90)
                            } else {
                                Button(l10n.t(isFailed ? "retry" : "download")) {
                                    Task {
                                        do {
                                            _ = try await client.downloadAIModel(id: model.id, area: model.area)
                                        } catch {
                                            client.showLocalToast(error.localizedDescription)
                                        }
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
        do {
            async let loadedStats = client.getLanHostDashboardStats()
            async let loadedModels = client.listAIModels()
            stats = try await loadedStats
            models = try await loadedModels
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func formatBytes(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
#endif
