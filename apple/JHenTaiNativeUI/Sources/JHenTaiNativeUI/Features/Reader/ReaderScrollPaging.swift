import CoreGraphics
import Foundation

/// Turns trackpad and mouse-wheel scrolling into single page steps for the paged reader.
///
/// One trackpad swipe turns one page, however long it is, and its momentum is ignored.
/// Wheels have no gesture phases, so they are limited by time instead.
struct ReaderScrollPaging: Sendable {
    enum Phase: Sendable {
        case began, changed, ended, momentum
        /// Devices without gesture phases, such as mouse wheels.
        case unphased
    }

    static let threshold: CGFloat = 36
    static let turnInterval: TimeInterval = 0.2
    static let idleReset: TimeInterval = 0.3

    private var travel: CGSize = .zero
    private var hasTurned = false
    private var lastEventTime: TimeInterval = -.greatestFiniteMagnitude
    private var lastTurnTime: TimeInterval = -.greatestFiniteMagnitude

    init() {}

    /// Returns 1 for the next page, -1 for the previous one, or nil. `delta` is the
    /// distance the content moves: negative width shows what is to the right,
    /// negative height shows what is below.
    mutating func step(
        delta: CGSize,
        phase: Phase,
        isPrecise: Bool,
        time: TimeInterval,
        isRTL: Bool
    ) -> Int? {
        defer { lastEventTime = time }
        switch phase {
        case .momentum:
            return nil
        case .ended:
            travel = .zero
            return nil
        case .began:
            travel = .zero
            hasTurned = false
        case .changed:
            break
        case .unphased:
            hasTurned = false
            if time - lastEventTime > Self.idleReset { travel = .zero }
            guard time - lastTurnTime >= Self.turnInterval else {
                travel = .zero
                return nil
            }
        }
        guard !hasTurned else { return nil }

        travel.width += delta.width
        travel.height += delta.height
        let isHorizontal = abs(travel.width) > abs(travel.height)
        let distance = isHorizontal ? travel.width : travel.height
        // A wheel notch is one step; a trackpad has to travel a little first.
        guard distance != 0, !isPrecise || abs(distance) >= Self.threshold else { return nil }

        travel = .zero
        hasTurned = true
        lastTurnTime = time
        let forward = distance < 0
        return (isHorizontal && isRTL ? !forward : forward) ? 1 : -1
    }
}
