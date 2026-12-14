# DoraZoom Engineering Judgments

1. **Fail-Closed Privacy & Display P3**: Privacy tools (blur/redaction) must never fail open. If GPU/hardware rendering fails or returns `nil`, degrade deterministically in software or opaque redaction—never emit raw unredacted pixels. Preserve source wide-gamut color spaces (e.g. Display P3).
2. **Undo Over Confirmation Modals**: Never interrupt high-frequency canvas actions with confirmation modals; make destructive canvas edits recoverable via single-step Undo within the active overlay session, while isolating state cleanly across session `reset()`.
