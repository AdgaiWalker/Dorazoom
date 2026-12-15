import Foundation

/// Pure deterministic per-app drawing habit projection (~35 lines).
///
/// Uses the most recent 20 events for `appID`. Two consecutive explicit manual
/// overrides to the same `(tool, color)` immediately self-correct the preset.
enum HabitProjection {
    struct Preset: Equatable, Hashable, Sendable {
        var tool: AnnotationTool
        var color: AnnotationColor
    }

    private static let adaptableTools: [String: AnnotationTool] = [
        "pen": .pen, "line": .line, "rectangle": .rectangle, "ellipse": .ellipse,
        "arrow": .arrow, "highlighter": .highlighter, "blur": .blur,
        "redact": .redact, "numberedCallout": .numberedCallout
    ]

    static func toolName(_ tool: AnnotationTool) -> String { "\(tool)" }

    static func recommendedPreset(forAppID appID: String, events: [PersonalContextEvent]) -> Preset? {
        guard !appID.isEmpty, !PersonalContextStore.isBlacklisted(bundleID: appID) else { return nil }
        let recent: [(preset: Preset, overrode: Bool)] = events
            .filter { $0.scene.appID == appID }
            .compactMap { evt in
                guard let h = evt.habit,
                      let tool = adaptableTools[h.tool],
                      let color = AnnotationColor(rawValue: h.color) else { return nil }
                return (Preset(tool: tool, color: color), h.overrodePreset)
            }
            .suffix(20)
        guard !recent.isEmpty else { return nil }

        // 2-override immediate self-correction rule
        if recent.count >= 2 {
            let last = recent[recent.count - 1]
            let prev = recent[recent.count - 2]
            if last.overrode && prev.overrode && last.preset == prev.preset {
                return last.preset
            }
        }

        // Recency-weighted mode (recent entries weigh more; explicit overrides weigh 1.5x)
        var scores: [Preset: Double] = [:]
        for (idx, item) in recent.enumerated() {
            let recency = 1.0 + Double(idx) * 0.08
            let weight = recency * (item.overrode ? 1.5 : 1.0)
            scores[item.preset, default: 0] += weight
        }
        return scores.max { a, b in a.value < b.value }?.key
    }
}
