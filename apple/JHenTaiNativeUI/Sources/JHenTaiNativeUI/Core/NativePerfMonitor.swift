import CoreFoundation
import Darwin
import Foundation
import os
import QuartzCore

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Classifies the primary cause of a SwiftUI frame hitch using main-thread
/// active run-loop time vs. total frame interval.
public enum HitchCause: String, Sendable, Equatable {
    case mainThread = "main_thread"
    case renderOrGPU = "render_or_gpu"
    case mixed = "mixed"
}

/// Pure evaluation result for a single display-link frame sample.
public struct FrameSampleEvaluation: Sendable, Equatable {
    public let frameMs: Double
    public let expectedMs: Double
    public let mainBusyMs: Double
    public let droppedFrames: Int
    public let isHitch: Bool
    public let isSevere: Bool
    public let cause: HitchCause

    public init(
        frameMs: Double,
        expectedMs: Double,
        mainBusyMs: Double,
        droppedFrames: Int,
        isHitch: Bool,
        isSevere: Bool,
        cause: HitchCause
    ) {
        self.frameMs = frameMs
        self.expectedMs = expectedMs
        self.mainBusyMs = mainBusyMs
        self.droppedFrames = droppedFrames
        self.isHitch = isHitch
        self.isSevere = isSevere
        self.cause = cause
    }
}

/// Process-, thread-, and render-thread-aware performance & jank monitor for
/// SwiftUI on iOS and macOS.
///
/// Writes structured lines to `{logDirPath}/{timestamp}_{filePrefix}.log` on a
/// background `.utility` queue so logs appear automatically in `LogListView`,
/// `logs.clearAll`, and LAN log upload without adding main-thread I/O overhead.
public final class NativePerfMonitor: @unchecked Sendable {
    public static let shared = NativePerfMonitor()

    public static let maxBufferedLines = 200
    public static let maxFileSizeBytes: Int64 = 5 * 1024 * 1024 // 5 MB
    public static let hitchLogThrottleSeconds: TimeInterval = 0.25
    public static let windowSummaryIntervalSeconds: TimeInterval = 5.0
    public static let watchdogIntervalMs: Int = 150
    public static let hangThresholdMs: Double = 250.0
    public static let hangLogThrottleSeconds: TimeInterval = 1.0
    public static let slowRpcThresholdMs: Double = 150.0
    public static let eventBurstThresholdPerSecond: Int = 60

    private static let osLogger = os.Logger(subsystem: "top.jtmonster.jhentai", category: "perf")
    private static let pid = ProcessInfo.processInfo.processIdentifier

    private struct InFlightRPC: Sendable {
        let method: String
        let startedAt: CFTimeInterval
    }

    private struct WindowStats: Sendable {
        var startedAt: CFTimeInterval = CACurrentMediaTime()
        var frames: Int = 0
        var hitches: Int = 0
        var dropped: Int = 0
        var maxFrameMs: Double = 0
        var maxMainBusyMs: Double = 0
        var mainThreadHitches: Int = 0
        var renderOrGpuHitches: Int = 0
    }

    private struct SharedState {
        var logDirectoryPath: String?
        var sessionFileName: String?
        var bufferedLines: [String] = []
        var currentContext: String = "root"
        var isRunning: Bool = false
        var isActive: Bool = true
        var lastHitchLogAt: CFTimeInterval = 0
        var lastHangLogAt: CFTimeInterval = 0
        var cachedMemoryMB: Int = 0
        var lastMemorySampleAt: CFTimeInterval = 0
        var inFlightRPCs: [UUID: InFlightRPC] = [:]
        var eventWindowStartedAt: CFTimeInterval = 0
        var eventCountsInWindow: [String: Int] = [:]
        var totalEventsInWindow: Int = 0
        var lastBurstLogAt: CFTimeInterval = 0
        var windowStats = WindowStats()
        var hangStartedAt: CFTimeInterval?
        var pendingPingID: UInt64 = 0
        var ackedPingID: UInt64 = 0
    }

    private let filePrefix: String
    private let state = OSAllocatedUnfairLock(initialState: SharedState())
    private let writeQueue = DispatchQueue(label: "top.jtmonster.jhentai.native_perf.writer", qos: .utility)
    private let watchdogQueue = DispatchQueue(label: "top.jtmonster.jhentai.native_perf.watchdog", qos: .utility)

    private var watchdogTimer: DispatchSourceTimer?
    private let watchdogLock = OSAllocatedUnfairLock()

    // Main-actor-only monitoring state.
    @MainActor private var displayLink: CADisplayLink?
    @MainActor private var displayLinkProxy: PerfDisplayLinkProxy?
    @MainActor private var runLoopObserver: CFRunLoopObserver?
    @MainActor private var lastTickTimestamp: CFTimeInterval?
    @MainActor private var runLoopActiveStart: CFTimeInterval?
    @MainActor private var accumulatedMainBusySeconds: CFTimeInterval = 0

    public init(filePrefix: String = "swiftui_perf") {
        self.filePrefix = filePrefix
    }

    // MARK: - Pure Frame Evaluation

    /// Evaluates a frame sample and classifies whether it is a hitch, whether
    /// it is severe, and whether the bottleneck is the main thread or rendering/GPU.
    public static func evaluateFrame(
        frameMs: Double,
        expectedMs: Double,
        mainBusyMs: Double
    ) -> FrameSampleEvaluation {
        let rawExpected = (expectedMs.isFinite && expectedMs > 0) ? expectedMs : (1000.0 / 60.0)
        let clampedExpected = min(max(rawExpected, 4.0), 50.0)
        let safeFrame = max(0.0, frameMs.isFinite ? frameMs : 0.0)
        let safeBusy = max(0.0, mainBusyMs.isFinite ? mainBusyMs : 0.0)

        let droppedFrames = max(0, Int((safeFrame / clampedExpected).rounded()) - 1)
        let isHitch = droppedFrames >= 1 || safeFrame > clampedExpected * 1.25
        let isSevere = droppedFrames >= 2 || safeFrame >= max(clampedExpected * 2.0, 32.0)

        let cause: HitchCause
        if safeBusy >= clampedExpected * 0.7 {
            cause = .mainThread
        } else if safeBusy < clampedExpected * 0.5 {
            cause = .renderOrGPU
        } else {
            cause = .mixed
        }

        return FrameSampleEvaluation(
            frameMs: safeFrame,
            expectedMs: clampedExpected,
            mainBusyMs: safeBusy,
            droppedFrames: droppedFrames,
            isHitch: isHitch,
            isSevere: isSevere,
            cause: cause
        )
    }

    // MARK: - Configuration & File Output

    /// Configures (or updates) the target `logs/` directory and flushes any
    /// lines buffered before bootstrap completed.
    public func configure(logDirectoryPath: String?) {
        let trimmed = logDirectoryPath?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return }

        let toFlush: [String] = state.withLock { s in
            let changed = s.logDirectoryPath != trimmed
            s.logDirectoryPath = trimmed
            if changed || s.sessionFileName == nil {
                s.sessionFileName = "\(Self.sessionTimestampString())_\(filePrefix).log"
            }
            let pending = s.bufferedLines
            s.bufferedLines.removeAll(keepingCapacity: false)
            return pending
        }

        if !toFlush.isEmpty {
            enqueueWrite(toFlush)
        }
    }

    /// Blocks until all queued file writes complete (primarily for unit tests).
    public func flushForTesting() {
        writeQueue.sync {}
    }

    /// Updates the current UI context label attached to every log line.
    public func updateContext(_ context: String) {
        let sanitized = context.replacingOccurrences(of: "\n", with: " ")
        state.withLock { s in
            s.currentContext = sanitized.isEmpty ? "root" : sanitized
        }
    }

    // MARK: - Lifecycle (MainActor)

    @MainActor
    public func start() {
        let shouldStart = state.withLock { s -> Bool in
            if s.isRunning { return false }
            s.isRunning = true
            s.windowStats = WindowStats()
            return true
        }
        guard shouldStart else { return }

        installRunLoopObserver()
        startDisplayLink()
        startWatchdog()
    }

    @MainActor
    public func stop() {
        let shouldStop = state.withLock { s -> Bool in
            if !s.isRunning { return false }
            s.isRunning = false
            return true
        }
        guard shouldStop else { return }

        stopWatchdog()
        stopDisplayLink()
        removeRunLoopObserver()
    }

    @MainActor
    public func setActive(_ active: Bool) {
        state.withLock { s in
            s.isActive = active
            if !active {
                s.hangStartedAt = nil
            }
        }
        displayLink?.isPaused = !active
        if !active {
            lastTickTimestamp = nil
            accumulatedMainBusySeconds = 0
            runLoopActiveStart = nil
        }
    }

    // MARK: - Custom Events

    public func logCustomEvent(_ event: String, details: String) {
        emit(event: event, details: details, logToOS: false)
    }

    // MARK: - Bridge RPC & Event Storm Tracking

    public func beginBridgeRPC(method: String) -> UUID {
        let id = UUID()
        let now = CACurrentMediaTime()
        state.withLock { s in
            s.inFlightRPCs[id] = InFlightRPC(method: method, startedAt: now)
        }
        return id
    }

    public func endBridgeRPC(_ id: UUID, method: String, error: String? = nil) {
        let now = CACurrentMediaTime()
        let (durationMs, remaining) = state.withLock { s -> (Double, Int) in
            let entry = s.inFlightRPCs.removeValue(forKey: id)
            let start = entry?.startedAt ?? now
            return ((now - start) * 1000.0, s.inFlightRPCs.count)
        }

        if let error, !error.isEmpty {
            let safeError = error.replacingOccurrences(of: "\n", with: " ")
            emit(
                event: "BRIDGE_SLOW_RPC",
                details: String(
                    format: "method=%@ durationMs=%.1f inFlight=%d error=%@",
                    method,
                    durationMs,
                    remaining,
                    safeError
                ),
                logToOS: true
            )
        } else if durationMs >= Self.slowRpcThresholdMs {
            emit(
                event: "BRIDGE_SLOW_RPC",
                details: String(
                    format: "method=%@ durationMs=%.1f inFlight=%d",
                    method,
                    durationMs,
                    remaining
                ),
                logToOS: true
            )
        }
    }

    public func recordBridgeEvent(type: String) {
        let now = CACurrentMediaTime()
        let burstInfo: (count: Int, topTypes: String)? = state.withLock { s in
            if s.eventWindowStartedAt == 0 || now - s.eventWindowStartedAt >= 1.0 {
                s.eventWindowStartedAt = now
                s.eventCountsInWindow.removeAll(keepingCapacity: true)
                s.totalEventsInWindow = 0
            }
            s.totalEventsInWindow += 1
            s.eventCountsInWindow[type, default: 0] += 1

            guard s.totalEventsInWindow >= Self.eventBurstThresholdPerSecond,
                  now - s.lastBurstLogAt >= 1.0
            else {
                return nil
            }
            s.lastBurstLogAt = now
            let top = s.eventCountsInWindow
                .sorted { $0.value > $1.value }
                .prefix(3)
                .map { "\($0.key):\($0.value)" }
                .joined(separator: ",")
            return (s.totalEventsInWindow, top)
        }

        if let burstInfo {
            emit(
                event: "BRIDGE_EVENT_BURST",
                details: "count=\(burstInfo.count) topTypes=[\(burstInfo.topTypes)]",
                logToOS: true
            )
        }
    }

    // MARK: - DisplayLink & RunLoop Observer

    @MainActor
    private func installRunLoopObserver() {
        guard runLoopObserver == nil else { return }
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.afterWaiting.rawValue
        let unmanagedSelf = Unmanaged.passUnretained(self)
        var context = CFRunLoopObserverContext(
            version: 0,
            info: unmanagedSelf.toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let observer = CFRunLoopObserverCreate(
            kCFAllocatorDefault,
            activities,
            true,
            0,
            { _, activity, info in
                guard let info else { return }
                let monitor = Unmanaged<NativePerfMonitor>.fromOpaque(info).takeUnretainedValue()
                MainActor.assumeIsolated {
                    monitor.handleRunLoopActivity(activity)
                }
            },
            &context
        )
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
            runLoopObserver = observer
        }
    }

    @MainActor
    private func removeRunLoopObserver() {
        if let observer = runLoopObserver {
            CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
            runLoopObserver = nil
        }
        runLoopActiveStart = nil
        accumulatedMainBusySeconds = 0
    }

    @MainActor
    private func handleRunLoopActivity(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        if activity == .afterWaiting {
            runLoopActiveStart = now
        } else if activity == .beforeWaiting, let started = runLoopActiveStart {
            let delta = now - started
            if delta > 0 && delta < 10.0 {
                accumulatedMainBusySeconds += delta
            }
            runLoopActiveStart = nil
        }
    }

    @MainActor
    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastTickTimestamp = nil
        accumulatedMainBusySeconds = 0

        let proxy = PerfDisplayLinkProxy { [weak self] link in
            MainActor.assumeIsolated {
                self?.handleDisplayLinkTick(link)
            }
        }

        #if os(iOS)
        let link: CADisplayLink? = CADisplayLink(
            target: proxy,
            selector: #selector(PerfDisplayLinkProxy.step(_:))
        )
        #elseif os(macOS)
        let link: CADisplayLink? = NSScreen.main?.displayLink(
            target: proxy,
            selector: #selector(PerfDisplayLinkProxy.step(_:))
        )
        #else
        let link: CADisplayLink? = nil
        #endif

        guard let link else { return }
        link.add(to: .main, forMode: .common)
        let isActive = state.withLock { $0.isActive }
        link.isPaused = !isActive
        displayLinkProxy = proxy
        displayLink = link
    }

    @MainActor
    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
        lastTickTimestamp = nil
        accumulatedMainBusySeconds = 0
    }

    @MainActor
    private func handleDisplayLinkTick(_ link: CADisplayLink) {
        let timestamp = link.timestamp
        let busySeconds = accumulatedMainBusySeconds
        accumulatedMainBusySeconds = 0

        defer { lastTickTimestamp = timestamp }
        guard let previous = lastTickTimestamp else { return }

        let frameMs = (timestamp - previous) * 1000.0
        // Ignore app idle / background resume gaps; true foreground freezes are caught by the watchdog.
        guard frameMs > 0, frameMs < 500.0 else { return }

        let expectedMs: Double
        if link.targetTimestamp > link.timestamp {
            expectedMs = (link.targetTimestamp - link.timestamp) * 1000.0
        } else if link.duration > 0 {
            expectedMs = link.duration * 1000.0
        } else {
            expectedMs = 1000.0 / 60.0
        }

        let mainBusyMs = busySeconds * 1000.0
        let eval = Self.evaluateFrame(
            frameMs: frameMs,
            expectedMs: expectedMs,
            mainBusyMs: mainBusyMs
        )

        let now = CACurrentMediaTime()
        let (shouldLogHitch, summaryToEmit) = state.withLock { s -> (Bool, String?) in
            s.windowStats.frames += 1
            if eval.isHitch {
                s.windowStats.hitches += 1
                s.windowStats.dropped += eval.droppedFrames
                if eval.frameMs > s.windowStats.maxFrameMs {
                    s.windowStats.maxFrameMs = eval.frameMs
                }
                if eval.mainBusyMs > s.windowStats.maxMainBusyMs {
                    s.windowStats.maxMainBusyMs = eval.mainBusyMs
                }
                switch eval.cause {
                case .mainThread:
                    s.windowStats.mainThreadHitches += 1
                case .renderOrGPU:
                    s.windowStats.renderOrGpuHitches += 1
                case .mixed:
                    break
                }
            }

            var logHitch = false
            if eval.isHitch && (eval.isSevere || now - s.lastHitchLogAt >= Self.hitchLogThrottleSeconds) {
                if now - s.lastHitchLogAt >= Self.hitchLogThrottleSeconds {
                    s.lastHitchLogAt = now
                    logHitch = true
                }
            }

            var summary: String?
            if now - s.windowStats.startedAt >= Self.windowSummaryIntervalSeconds {
                let stats = s.windowStats
                s.windowStats = WindowStats(startedAt: now)
                if stats.hitches > 0 {
                    summary = String(
                        format: "frames=%d hitches=%d dropped=%d maxFrameMs=%.1f maxMainBusyMs=%.1f mainThreadHitches=%d renderOrGpuHitches=%d",
                        stats.frames,
                        stats.hitches,
                        stats.dropped,
                        stats.maxFrameMs,
                        stats.maxMainBusyMs,
                        stats.mainThreadHitches,
                        stats.renderOrGpuHitches
                    )
                }
            }

            return (logHitch, summary)
        }

        if shouldLogHitch {
            emit(
                event: "FRAME_HITCH",
                details: String(
                    format: "frameMs=%.1f expectedMs=%.1f mainBusyMs=%.1f dropped=%d severe=%@ cause=%@",
                    eval.frameMs,
                    eval.expectedMs,
                    eval.mainBusyMs,
                    eval.droppedFrames,
                    eval.isSevere ? "true" : "false",
                    eval.cause.rawValue
                ),
                logToOS: eval.isSevere
            )
        }

        if let summaryToEmit {
            emit(event: "FRAME_WINDOW", details: summaryToEmit, logToOS: false)
        }
    }

    // MARK: - Hang Watchdog (Background Queue)

    private func startWatchdog() {
        watchdogLock.withLock {
            guard watchdogTimer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: watchdogQueue)
            timer.schedule(
                deadline: .now() + .milliseconds(Self.watchdogIntervalMs),
                repeating: .milliseconds(Self.watchdogIntervalMs),
                leeway: .milliseconds(25)
            )
            timer.setEventHandler { [weak self] in
                self?.watchdogTick()
            }
            watchdogTimer = timer
            timer.resume()
        }
    }

    private func stopWatchdog() {
        watchdogLock.withLock {
            watchdogTimer?.cancel()
            watchdogTimer = nil
        }
    }

    private func watchdogTick() {
        let now = CACurrentMediaTime()
        enum Action {
            case ping(UInt64)
            case logOngoing(Double, String)
            case none
        }

        let action: Action = state.withLock { s in
            guard s.isRunning && s.isActive else { return .none }
            if s.pendingPingID == s.ackedPingID {
                s.pendingPingID &+= 1
                s.hangStartedAt = now
                return .ping(s.pendingPingID)
            }

            let elapsedMs = (now - (s.hangStartedAt ?? now)) * 1000.0
            guard elapsedMs >= Self.hangThresholdMs,
                  now - s.lastHangLogAt >= Self.hangLogThrottleSeconds
            else {
                return .none
            }
            s.lastHangLogAt = now
            let rpcs = s.inFlightRPCs.values.prefix(5).map(\.method).joined(separator: ",")
            return .logOngoing(elapsedMs, rpcs)
        }

        switch action {
        case .ping(let pingID):
            DispatchQueue.main.async { [weak self] in
                self?.acknowledgePing(pingID)
            }
        case .logOngoing(let durationMs, let rpcs):
            emit(
                event: "MAIN_HANG",
                details: String(
                    format: "state=ongoing durationMs=%.1f inFlightRPCs=[%@]",
                    durationMs,
                    rpcs
                ),
                logToOS: true
            )
        case .none:
            break
        }
    }

    private func acknowledgePing(_ pingID: UInt64) {
        let now = CACurrentMediaTime()
        let recovered: (Double, String)? = state.withLock { s in
            s.ackedPingID = pingID
            guard let started = s.hangStartedAt else { return nil }
            s.hangStartedAt = nil
            let durationMs = (now - started) * 1000.0
            guard durationMs >= Self.hangThresholdMs else { return nil }
            let rpcs = s.inFlightRPCs.values.prefix(5).map(\.method).joined(separator: ",")
            return (durationMs, rpcs)
        }

        if let (durationMs, rpcs) = recovered {
            emit(
                event: "MAIN_HANG",
                details: String(
                    format: "state=recovered durationMs=%.1f inFlightRPCs=[%@]",
                    durationMs,
                    rpcs
                ),
                logToOS: true
            )
        }
    }

    // MARK: - Formatting & Async File Writing

    private func emit(event: String, details: String, logToOS: Bool) {
        let now = CACurrentMediaTime()
        let isMain = Thread.isMainThread
        var tid: UInt64 = 0
        pthread_threadid_np(nil, &tid)
        let tidHex = String(tid, radix: 16)
        let thermal = Self.thermalLabel()
        let timestamp = Self.lineTimestampString()

        let (context, memMB, shouldWriteNow): (String, Int, Bool) = state.withLock { s in
            if now - s.lastMemorySampleAt >= 1.0 || s.lastMemorySampleAt == 0 {
                s.cachedMemoryMB = Self.readMemoryFootprintMB()
                s.lastMemorySampleAt = now
            }
            return (s.currentContext, s.cachedMemoryMB, s.logDirectoryPath != nil)
        }

        let line = "\(timestamp) [PERF] [pid:\(Self.pid) tid:\(tidHex) \(isMain ? "main" : "bg") mem:\(memMB)MB thermal:\(thermal) ctx:\(context)] \(event) \(details)"

        if logToOS {
            Self.osLogger.warning("\(line, privacy: .public)")
        }

        if shouldWriteNow {
            enqueueWrite([line])
        } else {
            state.withLock { s in
                if s.bufferedLines.count >= Self.maxBufferedLines {
                    s.bufferedLines.removeFirst()
                }
                s.bufferedLines.append(line)
            }
        }
    }

    private func enqueueWrite(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        writeQueue.async { [weak self] in
            self?.writeLinesSync(lines)
        }
    }

    private func writeLinesSync(_ lines: [String]) {
        let (dirPath, fileName) = state.withLock { s -> (String?, String?) in
            (s.logDirectoryPath, s.sessionFileName)
        }
        guard let dirPath, let fileName else { return }

        let fm = FileManager.default
        let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
        if !fm.fileExists(atPath: dirURL.path) {
            try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        }

        let fileURL = dirURL.appendingPathComponent(fileName)
        if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int64,
           size >= Self.maxFileSizeBytes {
            return
        }

        let payload = lines.joined(separator: "\n") + "\n"
        guard let data = payload.data(using: .utf8) else { return }

        if fm.fileExists(atPath: fileURL.path),
           let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func readMemoryFootprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int(info.phys_footprint / (1024 * 1024))
    }

    private static func thermalLabel() -> String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    private static func sessionTimestampString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        return formatter.string(from: Date())
    }

    private static func lineTimestampString() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter.string(from: Date())
    }
}

private final class PerfDisplayLinkProxy: NSObject {
    private let onTick: (CADisplayLink) -> Void

    init(onTick: @escaping (CADisplayLink) -> Void) {
        self.onTick = onTick
    }

    @objc func step(_ link: CADisplayLink) {
        onTick(link)
    }
}
