import LocalAuthentication
import SwiftUI

#if os(macOS)
import Darwin
import IOKit

private struct SystemResourceSnapshot: Sendable {
    let cpuUsage: Double       // 0.0 ... 1.0
    let cpuCores: Int
    let gpuUsage: Double?      // 0.0 ... 1.0 (nil if unavailable)
    let memoryUsage: Double    // 0.0 ... 1.0
    let memoryUsedBytes: UInt64
    let memoryTotalBytes: UInt64

    static let empty = SystemResourceSnapshot(
        cpuUsage: 0,
        cpuCores: ProcessInfo.processInfo.activeProcessorCount,
        gpuUsage: nil,
        memoryUsage: 0,
        memoryUsedBytes: 0,
        memoryTotalBytes: ProcessInfo.processInfo.physicalMemory
    )
}

private final class SystemResourceSampler: @unchecked Sendable {
    private var prevTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?

    func sample() -> SystemResourceSnapshot {
        let cpu = sampleCPU()
        let (memRatio, memUsed, memTotal) = sampleMemory()
        let gpu = sampleGPU()
        return SystemResourceSnapshot(
            cpuUsage: cpu,
            cpuCores: ProcessInfo.processInfo.activeProcessorCount,
            gpuUsage: gpu,
            memoryUsage: memRatio,
            memoryUsedBytes: memUsed,
            memoryTotalBytes: memTotal
        )
    }

    private func sampleCPU() -> Double {
        var numCPUs: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCPUInfo: mach_msg_type_number_t = 0
        let err = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &numCPUs,
            &cpuInfo,
            &numCPUInfo
        )
        guard err == KERN_SUCCESS, let info = cpuInfo else {
            return 0
        }
        defer {
            let size = vm_size_t(numCPUInfo) * vm_size_t(MemoryLayout<integer_t>.size)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), size)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0
        let stride = Int(CPU_STATE_MAX)
        for i in 0..<Int(numCPUs) {
            user += UInt64(info[i * stride + Int(CPU_STATE_USER)])
            system += UInt64(info[i * stride + Int(CPU_STATE_SYSTEM)])
            idle += UInt64(info[i * stride + Int(CPU_STATE_IDLE)])
            nice += UInt64(info[i * stride + Int(CPU_STATE_NICE)])
        }

        defer { prevTicks = (user, system, idle, nice) }
        guard let prev = prevTicks else { return 0 }
        let dUser = user &- prev.user
        let dSys = system &- prev.system
        let dIdle = idle &- prev.idle
        let dNice = nice &- prev.nice
        let total = dUser + dSys + dIdle + dNice
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(dUser + dSys + dNice) / Double(total)))
    }

    private func sampleMemory() -> (Double, UInt64, UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS, total > 0 else {
            return (0, 0, total)
        }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let p = UInt64(pageSize)
        let used = (UInt64(vmStats.active_count) + UInt64(vmStats.wire_count) + UInt64(vmStats.compressor_page_count)) * p
        let ratio = min(1.0, max(0.0, Double(used) / Double(total)))
        return (ratio, used, total)
    }

    private func sampleGPU() -> Double? {
        guard let matching = IOServiceMatching("IOAccelerator") else { return nil }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return nil
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var properties: Unmanaged<CFMutableDictionary>?
            guard IORegistryEntryCreateCFProperties(service, &properties, kCFAllocatorDefault, 0) == KERN_SUCCESS,
                  let dict = properties?.takeRetainedValue() as? [String: Any],
                  let perf = dict["PerformanceStatistics"] as? [String: Any] else {
                continue
            }
            if let util = perf["Device Utilization %"] as? NSNumber {
                return min(1.0, max(0.0, util.doubleValue / 100.0))
            }
            if let util = perf["GPU Activity(%)"] as? NSNumber {
                return min(1.0, max(0.0, util.doubleValue / 100.0))
            }
        }
        return nil
    }
}

private struct SilentModeModuleSection: Identifiable {
    let area: String
    let titleKey: String
    let systemImage: String

    var id: String { area }
}

private let silentModeModules: [SilentModeModuleSection] = [
    SilentModeModuleSection(area: "ocr", titleKey: "lanSilentModuleOcr", systemImage: "text.viewfinder"),
    SilentModeModuleSection(area: "detection", titleKey: "lanSilentModuleDetection", systemImage: "rectangle.dashed"),
    SilentModeModuleSection(area: "inpaint", titleKey: "lanSilentModuleInpaint", systemImage: "eraser.line.dashed"),
    SilentModeModuleSection(area: "translation", titleKey: "lanSilentModuleTranslation", systemImage: "character.bubble"),
    SilentModeModuleSection(area: "superResolution", titleKey: "lanSilentModuleSuperRes", systemImage: "wand.and.stars"),
    SilentModeModuleSection(area: "voice", titleKey: "lanSilentModuleVoice", systemImage: "waveform"),
]

@available(macOS 26.0, *)
public struct LanSilentModeView: View {
    @ObservedObject var client: JHenTaiBridgeClient
    let onExit: () -> Void

    @State private var stats: LanHostDashboardStatsDTO?
    @State private var models: [AIModelItemDTO] = []
    @State private var resources: SystemResourceSnapshot = .empty
    @State private var sampler = SystemResourceSampler()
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
        VStack(spacing: 0) {
            // Clean standalone header bar — zero sidebar toggle or back buttons.
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    Image(systemName: "moon.stars.fill")
                        .foregroundStyle(.green)
                    Text(l10n.t("lanSilentMode"))
                        .font(.title3.weight(.semibold))
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 12)
                Button {
                    Task { await refresh() }
                } label: {
                    Label(l10n.t("refresh"), systemImage: "arrow.clockwise")
                        .lineLimit(1)
                }
                .buttonStyle(.bordered)
                .fixedSize(horizontal: true, vertical: false)
                Button {
                    Task { await handleExitTapped() }
                } label: {
                    Label(l10n.t("lanExitSilentMode"), systemImage: "rectangle.portrait.and.arrow.right")
                        .lineLimit(1)
                }
                .buttonStyle(.borderedProminent)
                .fixedSize(horizontal: true, vertical: false)
                .disabled(isAuthenticatingExit)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity)

            Divider()

            GeometryReader { geo in
                let availableWidth = max(320, geo.size.width - 48)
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
                        resourceRingsSection(l10n: l10n)
                        statsGrid(l10n: l10n, availableWidth: availableWidth)
                        connectedDevicesSection(l10n: l10n)
                        taskQueueSection(l10n: l10n)
                        categorizedModelBlocksSection(l10n: l10n, availableWidth: availableWidth)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .toolbar(.hidden, for: .windowToolbar)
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
        .task {
            do {
                _ = try await client.setLanSilentMode(true)
            } catch {
                client.showLocalToast(error.localizedDescription)
            }
            resources = sampler.sample()
            await refresh()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { break }
                resources = sampler.sample()
                await refresh()
            }
        }
        .onChange(of: client.aiModelProgress) { _, _ in
            Task { await refresh() }
        }
        .onReceive(client.$lastSettingsChange) { change in
            guard change?.section == "lan" else { return }
            Task { await refresh() }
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
        let activeCount = stats?.activeTaskCount ?? 0
        let queuedCount = stats?.queuedTaskCount ?? 0
        let isBusy = activeCount > 0 || queuedCount > 0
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
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Circle()
                    .fill(isBusy ? Color.orange : Color.secondary.opacity(0.6))
                    .frame(width: 7, height: 7)
                if isBusy {
                    Text("\(l10n.t("lanTaskRunning")) \(activeCount) · \(l10n.t("lanTaskQueued")) \(queuedCount)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.orange)
                } else {
                    Text(l10n.t("lanHostIdle"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background((isBusy ? Color.orange : Color.secondary).opacity(0.14))
            .clipShape(Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jhGlassCard(cornerRadius: 16)
    }

    @ViewBuilder
    private func resourceRingsSection(l10n: JHL10n) -> some View {
        let usedGB = Double(resources.memoryUsedBytes) / 1_073_741_824.0
        let totalGB = Double(resources.memoryTotalBytes) / 1_073_741_824.0
        HStack(spacing: 14) {
            ringCard(
                title: "CPU",
                value: resources.cpuUsage,
                centerText: "\(Int((resources.cpuUsage * 100).rounded()))%",
                subtitle: "\(resources.cpuCores) Cores",
                tint: .blue
            )
            ringCard(
                title: "GPU",
                value: resources.gpuUsage ?? 0,
                centerText: resources.gpuUsage.map { "\(Int(($0 * 100).rounded()))%" } ?? "N/A",
                subtitle: resources.gpuUsage == nil ? "Idle / Integrated" : "Accelerator",
                tint: .purple
            )
            ringCard(
                title: "RAM",
                value: resources.memoryUsage,
                centerText: "\(Int((resources.memoryUsage * 100).rounded()))%",
                subtitle: String(format: "%.1f / %.0f GB", usedGB, totalGB),
                tint: .green
            )
        }
    }

    private func ringCard(
        title: String,
        value: Double,
        centerText: String,
        subtitle: String,
        tint: Color
    ) -> some View {
        VStack(spacing: 10) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ZStack {
                Circle()
                    .stroke(tint.opacity(0.18), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: min(1.0, max(0.0, value)))
                    .stroke(
                        tint,
                        style: StrokeStyle(lineWidth: 10, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .animation(.easeInOut(duration: 0.35), value: value)
                Text(centerText)
                    .font(.headline.monospacedDigit())
            }
            .frame(width: 82, height: 82)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .jhGlassCard(cornerRadius: 16)
    }

    @ViewBuilder
    private func statsGrid(l10n: JHL10n, availableWidth: CGFloat) -> some View {
        let columnCount = availableWidth >= 720 ? 4 : 2
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: columnCount)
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
                    value: formatTraffic(stats?.totalTransferredBytes ?? 0),
                    detail: "\(l10n.t("lanUiSent")) \(formatTraffic(stats?.sentBytes ?? 0)) · \(l10n.t("lanUiReceived")) \(formatTraffic(stats?.receivedBytes ?? 0))",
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
                                Text("\(l10n.t("lanUiSent")) \(formatTraffic(device.sentBytes)) · \(l10n.t("lanUiReceived")) \(formatTraffic(device.receivedBytes))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text("\(l10n.t("lanSendRate")) \(formatTraffic(device.sendBytesPerSecond ?? 0))/s")
                                Text("\(l10n.t("lanReceiveRate")) \(formatTraffic(device.receiveBytesPerSecond ?? 0))/s")
                            }
                            .font(.caption.weight(.medium).monospacedDigit())
                        }
                        .padding(12)
                        .jhGlassCard(cornerRadius: 12)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func taskQueueSection(l10n: JHL10n) -> some View {
        let tasks = stats?.tasks ?? []
        let activeCount = stats?.activeTaskCount ?? tasks.filter { $0.status == "running" }.count
        let queuedCount = stats?.queuedTaskCount ?? tasks.filter { $0.status == "queued" }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(l10n.t("lanTaskQueueTitle")) (\(tasks.count))")
                    .font(.headline)
                Spacer()
                if tasks.isEmpty {
                    Text(l10n.t("lanHostIdle"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("\(l10n.t("lanTaskRunning")) \(activeCount) · \(l10n.t("lanTaskQueued")) \(queuedCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.orange)
                    Button(role: .destructive) {
                        Task {
                            await client.cancelAllLanTasks()
                            await refresh()
                        }
                    } label: {
                        Label(l10n.t("lanTerminateAll"), systemImage: "stop.circle.fill")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            if tasks.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle")
                        .foregroundStyle(.secondary)
                    Text(l10n.t("lanNoActiveTasks"))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .jhGlassCard(cornerRadius: 14)
            } else {
                VStack(spacing: 8) {
                    ForEach(tasks) { task in
                        taskQueueRow(task, l10n: l10n)
                    }
                }
            }
        }
    }

    private func taskQueueRow(_ task: LanHostTaskItemDTO, l10n: JHL10n) -> some View {
        let isRunning = task.status == "running"
        let icon: String = switch task.kind {
        case "compute": "cpu"
        case "inference": "sparkles"
        case "download": "arrow.down.circle"
        case "modelDownload": "square.and.arrow.down"
        default: "gearshape"
        }
        let kindLabel: String = switch task.kind {
        case "compute": l10n.t("lanTaskKindCompute")
        case "inference": l10n.t("lanTaskKindInference")
        case "download": l10n.t("lanTaskKindDownload")
        case "modelDownload": l10n.t("lanTaskKindModelDownload")
        default: task.kind
        }
        return HStack(spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(isRunning ? Color.orange : Color.secondary)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(task.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text(kindLabel)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.14))
                        .clipShape(Capsule())
                }
                if let subtitle = task.subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if let progress = task.progress, isRunning {
                ProgressView(value: min(1.0, max(0.0, progress)))
                    .frame(width: 96)
            }
            Text(l10n.t(isRunning ? "lanTaskRunning" : "lanTaskQueued"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(isRunning ? Color.orange : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background((isRunning ? Color.orange : Color.secondary).opacity(0.14))
                .clipShape(Capsule())
                .fixedSize(horizontal: true, vertical: false)
            Button(role: .destructive) {
                Task {
                    await client.cancelLanTask(taskId: task.id)
                    await refresh()
                }
            } label: {
                Label(l10n.t("lanTerminate"), systemImage: "stop.circle.fill")
                    .font(.caption.weight(.semibold))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .jhGlassCard(cornerRadius: 12)
    }

    @ViewBuilder
    private func categorizedModelBlocksSection(l10n: JHL10n, availableWidth: CGFloat) -> some View {
        let columnCount = availableWidth >= 1020 ? 3 : (availableWidth >= 640 ? 2 : 1)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
        VStack(alignment: .leading, spacing: 14) {
            Text(l10n.t("lanQuickModelDownloads"))
                .font(.headline)

            if models.isEmpty && isLoading {
                ProgressView()
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                    ForEach(silentModeModules) { module in
                        let groupModels = models.filter { $0.area == module.area }
                        if !groupModels.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(l10n.t(module.titleKey), systemImage: module.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                    .padding(.horizontal, 4)

                                if module.area == "superResolution" {
                                    let archOrder = ["HAT", "DAT", "PLKSR", "SPAN", "CNN"]
                                    ForEach(archOrder, id: \.self) { arch in
                                        let archModels = groupModels.filter { ($0.architecture ?? "CNN") == arch }
                                        if !archModels.isEmpty {
                                            Text(arch)
                                                .font(.caption.weight(.bold))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 4)
                                                .padding(.top, 4)
                                            ForEach(archModels) { model in
                                                modelBlockRow(model, l10n: l10n)
                                            }
                                        }
                                    }
                                } else {
                                    ForEach(groupModels) { model in
                                        modelBlockRow(model, l10n: l10n)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(14)
                            .jhGlassCard(cornerRadius: 14)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func modelBlockRow(_ model: AIModelItemDTO, l10n: JHL10n) -> some View {
        let live = client.aiModelProgress["\(model.area):\(model.id)"]
        let isInstalled: Bool = {
            if let live {
                if live.status == "installed" { return true }
                if live.status == "not_installed" { return false }
            }
            return model.isInstalled
        }()
        let isDownloading = live?.isActive ?? model.isDownloading
        let isFailed = live?.status == "failed"
        let progress = live?.progress ?? model.progress
        let isSelected = model.isSelected && isInstalled

        HStack(spacing: 12) {
            if isInstalled {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            } else {
                Image(systemName: isFailed ? "exclamationmark.circle" : "arrow.down.circle")
                    .foregroundStyle(isFailed ? .red : .secondary)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(model.name)
                        .font(.subheadline.weight(.medium))
                    if model.recommended {
                        Text(l10n.t("aiVoiceRecommended"))
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.15))
                            .clipShape(Capsule())
                    }
                }
                let descFallback = (model.description?.hasPrefix("onnxModelDesc") == false) ? model.description : nil
                Text([model.sizeLabel, model.recommendationReason ?? descFallback].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if isFailed, let err = live?.error, !err.isEmpty {
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(.red)
                }
            }

            Spacer()

            if isDownloading {
                VStack(alignment: .trailing, spacing: 2) {
                    ProgressView(value: min(1.0, max(0.0, progress)))
                        .frame(width: 90)
                    AIModelDownloadProgressLabel(client: client, model: model, live: live, isLocal: true)
                }
            } else if isInstalled {
                if isSelected {
                    Text(l10n.t("lanModelActiveBadge"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.accentColor)
                } else {
                    Button(l10n.t("lanModelUse")) {
                        Task { await selectModel(model) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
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
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            if isInstalled && !isSelected {
                Task { await selectModel(model) }
            }
        }
    }

    private func selectModel(_ model: AIModelItemDTO) async {
        models = models.map {
            $0.area == model.area ? $0.withSelected($0.id == model.id) : $0
        }
        do {
            _ = try await client.selectAIModel(id: model.id, area: model.area)
        } catch {
            client.showLocalToast(error.localizedDescription)
        }
        await refresh()
    }

    private func refresh() async {
        defer { isLoading = false }
        var firstError: String?
        do {
            stats = try await client.getLanHostDashboardStats()
        } catch {
            firstError = error.localizedDescription
        }
        do {
            models = try await client.listAIModels()
        } catch {
            if firstError == nil {
                firstError = error.localizedDescription
            }
        }
        loadError = firstError
    }

    /// 1024-based, like the traffic shown on the other platforms.
    private func formatTraffic(_ bytes: Int) -> String {
        guard bytes > 0 else { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .binary)
    }

    private func formatBytes(_ bytes: Int) -> String {
        guard bytes > 0 else { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
#endif
