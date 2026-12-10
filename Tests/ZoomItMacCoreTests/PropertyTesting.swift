import CoreGraphics
import Foundation
import XCTest

/// Deterministic SplitMix64 PRNG so every property test failure is 100%
/// reproducible from its printed seed without external dependencies.
struct DeterministicRNG: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextBool(probabilityTrue: Double = 0.5) -> Bool {
        nextUnitDouble() < probabilityTrue
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        precondition(range.lowerBound <= range.upperBound)
        let span = UInt64(bitPattern: Int64(range.upperBound) &- Int64(range.lowerBound))
        if span == UInt64.max {
            return Int(bitPattern: UInt(truncatingIfNeeded: nextUInt64()))
        }
        let offset = nextUInt64() % (span &+ 1)
        return Int(Int64(range.lowerBound) &+ Int64(bitPattern: offset))
    }

    mutating func nextUnitDouble() -> Double {
        Double(nextUInt64() >> 11) / Double(1 << 53)
    }

    mutating func nextDouble(in range: ClosedRange<Double>) -> Double {
        range.lowerBound + nextUnitDouble() * (range.upperBound - range.lowerBound)
    }

    mutating func nextCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat(nextDouble(in: Double(range.lowerBound)...Double(range.upperBound)))
    }

    mutating func element<T>(from array: [T]) -> T {
        precondition(!array.isEmpty)
        return array[nextInt(in: 0...(array.count - 1))]
    }
}

enum PropertyTesting {
    /// Runs `trials` randomized checks. On failure, optionally shrinks the
    /// counterexample to a minimal failing case and fails the XCTest with the
    /// exact seed and minimized input.
    @MainActor
    static func forAll<T>(
        _ label: String,
        trials: Int = 200,
        seed: UInt64 = 0xD04A_2003_2026_0001,
        generate: (inout DeterministicRNG) -> T,
        shrink: ((T) -> [T])? = nil,
        file: StaticString = #filePath,
        line: UInt = #line,
        property: (T) -> String?
    ) {
        var rng = DeterministicRNG(seed: seed)
        for trial in 0..<trials {
            let input = generate(&rng)
            if var reason = property(input) {
                var minimal = input
                var shrinkSteps = 0
                if let shrink {
                    var improved = true
                    while improved && shrinkSteps < 64 {
                        improved = false
                        for candidate in shrink(minimal) {
                            if let candidateReason = property(candidate) {
                                minimal = candidate
                                reason = candidateReason
                                shrinkSteps += 1
                                improved = true
                                break
                            }
                        }
                    }
                }
                XCTFail(
                    """
                    Property '\(label)' failed on trial \(trial) (seed=\(seed), shrinks=\(shrinkSteps)):
                    Reason: \(reason)
                    Counterexample: \(minimal)
                    """,
                    file: file,
                    line: line
                )
                return
            }
        }
    }

    /// Exhaustively checks a property over an entire finite domain (formal
    /// brute-force proof with zero sampling gap).
    @MainActor
    static func proveExhaustively<T>(
        _ label: String,
        domain: [T],
        file: StaticString = #filePath,
        line: UInt = #line,
        property: (T) -> String?
    ) {
        XCTAssertFalse(domain.isEmpty, "Exhaustive proof '\(label)' has empty domain", file: file, line: line)
        for (index, element) in domain.enumerated() {
            if let reason = property(element) {
                XCTFail(
                    """
                    Exhaustive proof '\(label)' refuted at case #\(index)/\(domain.count):
                    Reason: \(reason)
                    Counterexample: \(element)
                    """,
                    file: file,
                    line: line
                )
                return
            }
        }
    }
}
