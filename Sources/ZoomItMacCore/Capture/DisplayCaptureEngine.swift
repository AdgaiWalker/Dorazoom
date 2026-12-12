import CoreGraphics
import Foundation
@preconcurrency import ScreenCaptureKit

/// Actor-backed TTL cache with in-flight request coalescing and generation
/// fencing. Prevents thundering-herd duplicate fetches, post-invalidation
/// cache resurrection, and pre-await stale timestamps.
actor CoalescingExpiringCache<Key: Hashable & Sendable, Value: Sendable> {
    private struct CacheEntry {
        let value: Value
        let timestamp: TimeInterval
    }

    private struct InFlightEntry {
        let generation: UInt64
        let task: Task<Value, Error>
    }

    private let ttl: TimeInterval
    private let clock: @Sendable () -> TimeInterval
    private let fetch: @Sendable (Key) async throws -> Value

    private var generation: UInt64 = 0
    private var cache: [Key: CacheEntry] = [:]
    private var inFlight: [Key: InFlightEntry] = [:]

    init(
        ttl: TimeInterval,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        fetch: @escaping @Sendable (Key) async throws -> Value
    ) {
        self.ttl = max(0, ttl)
        self.clock = clock
        self.fetch = fetch
    }

    func value(for key: Key, forceRefresh: Bool = false) async throws -> Value {
        let now = clock()
        if !forceRefresh,
           let entry = cache[key],
           now - entry.timestamp < ttl {
            return entry.value
        }

        if !forceRefresh,
           let running = inFlight[key],
           running.generation == generation {
            return try await running.task.value
        }

        let fetchGeneration = generation
        let fetcher = fetch
        let task = Task<Value, Error> {
            try await fetcher(key)
        }
        inFlight[key] = InFlightEntry(generation: fetchGeneration, task: task)

        do {
            let value = try await task.value
            if inFlight[key]?.generation == fetchGeneration {
                inFlight[key] = nil
            }
            if generation == fetchGeneration {
                cache[key] = CacheEntry(value: value, timestamp: clock())
            }
            return value
        } catch {
            if inFlight[key]?.generation == fetchGeneration {
                inFlight[key] = nil
            }
            throw error
        }
    }

    func invalidateAll() {
        generation &+= 1
        cache.removeAll()
        inFlight.removeAll()
    }
}

/// Unified ScreenCaptureKit shareable-content service consolidating all
/// display/window enumeration calls into a single entry point with short-lived
/// coalesced caching to avoid redundant WindowServer IPC bursts.
final class DisplayCaptureEngine: Sendable {
    static let shared = DisplayCaptureEngine()

    private struct ShareableContentBox: @unchecked Sendable {
        let content: SCShareableContent
    }

    private let cache: CoalescingExpiringCache<Bool, ShareableContentBox>

    init(ttl: TimeInterval = 0.25) {
        self.cache = CoalescingExpiringCache(ttl: ttl) { excludingDesktopWindows in
            let content = try await SCShareableContent.excludingDesktopWindows(
                excludingDesktopWindows,
                onScreenWindowsOnly: true
            )
            return ShareableContentBox(content: content)
        }
    }

    func shareableContent(excludingDesktopWindows: Bool, forceRefresh: Bool = false) async throws -> SCShareableContent {
        try await cache.value(for: excludingDesktopWindows, forceRefresh: forceRefresh).content
    }

    func invalidateCache() async {
        await cache.invalidateAll()
    }
}
