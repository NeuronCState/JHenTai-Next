import Foundation
import QuartzCore

#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Monitors display-synced frame cadence when opted in (`enablePerformanceGovernor`)
/// and adaptively lowers reader prefetch radius, concurrency, and warming count
/// under sustained frame drops.
@MainActor
public final class ReaderPerformanceGovernor: ObservableObject {
    public enum Tier: Int, Sendable, Equatable, Comparable {
        case normal = 0
        case degraded = 1
        case severe = 2

        public static func < (lhs: Tier, rhs: Tier) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    public static let slowFrameThresholdMs: Double = 24.0
    public static let smoothFrameThresholdMs: Double = 18.0
    public static let slowFramesToDegrade: Int = 5
    public static let slowFramesToSevere: Int = 10
    public static let smoothFramesToRecover: Int = 30

    @Published public private(set) var tier: Tier = .normal
    @Published public private(set) var isRunning: Bool = false

    private var consecutiveSlowFrames: Int = 0
    private var consecutiveSmoothFrames: Int = 0
    private var lastSampleTimestamp: CFTimeInterval?

    private var displayLink: CADisplayLink?
    private var displayLinkProxy: DisplayLinkProxy?

    public init() {}

    public var prefetchRadius: Int {
        switch tier {
        case .normal: return 3
        case .degraded: return 1
        case .severe: return 0
        }
    }

    public var maxConcurrentPrefetches: Int {
        switch tier {
        case .normal: return 2
        case .degraded: return 1
        case .severe: return 1
        }
    }

    public var warmPageCount: Int {
        switch tier {
        case .normal: return 3
        case .degraded: return 1
        case .severe: return 0
        }
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        lastSampleTimestamp = nil
        let proxy = DisplayLinkProxy { [weak self] timestamp in
            Task { @MainActor [weak self] in
                self?.handleTick(timestamp: timestamp)
            }
        }
        #if os(iOS)
        let link: CADisplayLink? = CADisplayLink(
            target: proxy,
            selector: #selector(DisplayLinkProxy.step(_:))
        )
        #elseif os(macOS)
        let link: CADisplayLink? = NSScreen.main?.displayLink(
            target: proxy,
            selector: #selector(DisplayLinkProxy.step(_:))
        )
        #else
        let link: CADisplayLink? = nil
        #endif
        guard let link else {
            isRunning = false
            return
        }
        link.add(to: .main, forMode: .common)
        self.displayLinkProxy = proxy
        self.displayLink = link
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        lastSampleTimestamp = nil
        displayLink?.invalidate()
        displayLink = nil
        displayLinkProxy = nil
        reset()
    }

    public func reset() {
        consecutiveSlowFrames = 0
        consecutiveSmoothFrames = 0
        tier = .normal
    }

    private func handleTick(timestamp: CFTimeInterval) {
        defer { lastSampleTimestamp = timestamp }
        guard let previous = lastSampleTimestamp else { return }
        let deltaMs = (timestamp - previous) * 1000.0
        // Ignore app backgrounding / very long idle gaps.
        guard deltaMs > 0, deltaMs < 250.0 else { return }
        recordFrameDuration(ms: deltaMs)
    }

    public func recordFrameDuration(ms: Double) {
        let oldTier = tier
        if ms > Self.slowFrameThresholdMs {
            consecutiveSmoothFrames = 0
            consecutiveSlowFrames += 1
            if tier == .normal && consecutiveSlowFrames >= Self.slowFramesToDegrade {
                tier = .degraded
            } else if tier == .degraded && consecutiveSlowFrames >= Self.slowFramesToSevere {
                tier = .severe
            }
        } else if ms <= Self.smoothFrameThresholdMs {
            consecutiveSlowFrames = 0
            consecutiveSmoothFrames += 1
            if consecutiveSmoothFrames >= Self.smoothFramesToRecover {
                consecutiveSmoothFrames = 0
                if tier == .severe {
                    tier = .degraded
                } else if tier == .degraded {
                    tier = .normal
                }
            }
        } else {
            // Neutral frame (between 18ms and 24ms) gently breaks streaks without flipping tiers.
            consecutiveSlowFrames = max(0, consecutiveSlowFrames - 1)
        }
        if tier != oldTier {
            NativePerfMonitor.shared.logCustomEvent(
                "READER_GOVERNOR",
                details: String(
                    format: "tier=%@->%@ lastFrameMs=%.1f prefetchRadius=%d",
                    String(describing: oldTier),
                    String(describing: tier),
                    ms,
                    prefetchRadius
                )
            )
        }
    }
}

private final class DisplayLinkProxy: NSObject {
    private let onTick: (CFTimeInterval) -> Void

    init(onTick: @escaping (CFTimeInterval) -> Void) {
        self.onTick = onTick
    }

    @objc func step(_ link: CADisplayLink) {
        onTick(link.timestamp)
    }
}
