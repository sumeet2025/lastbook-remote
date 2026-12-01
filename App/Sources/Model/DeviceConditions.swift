import Foundation
import Network

/// Device free space and whether the current path is cellular or Low Data Mode.
enum DeviceConditions {
    /// Bytes the system is willing to use for important storage, or nil if it cannot be read.
    static func importantFreeBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        guard let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]) else {
            return nil
        }
        return values.volumeAvailableCapacityForImportantUsage
    }

    /// First reading from `NWPathMonitor`. If nothing arrives quickly, treats the path as ordinary Wi-Fi.
    static func pathFlags() async -> (expensive: Bool, constrained: Bool) {
        await withCheckedContinuation { continuation in
            let monitor = NWPathMonitor()
            let queue = DispatchQueue(label: "org.lastbook.remote.path")
            var finished = false
            let finish: (Bool, Bool) -> Void = { expensive, constrained in
                guard !finished else { return }
                finished = true
                monitor.cancel()
                continuation.resume(returning: (expensive, constrained))
            }
            monitor.pathUpdateHandler = { path in
                finish(path.isExpensive, path.isConstrained)
            }
            monitor.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 1.5) {
                finish(false, false)
            }
        }
    }
}
