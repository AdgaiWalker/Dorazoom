# DoraZoom Engineering Judgments

Automated checks (`swift test`, `Scripts/audit-architecture-invariants.py`, `Scripts/audit-appkit-localization.py`, `Scripts/verify-test-boundary.sh`) enforce module ownership, localization, MAS flags, and simulation boundaries. Keep human/agent judgment focused on what static checks cannot catch:

1. **Fail-Closed Privacy & Data Conservation**: Privacy tools (blur/redaction) and file exports must never fail open. If GPU/hardware rendering fails or returns `nil`, degrade deterministically in software or opaque redaction—never emit raw unredacted pixels or clobber existing user files. Preserve source wide-gamut color spaces (e.g. Display P3).
2. **Undo Over Confirmation Modals**: Never add confirmation dialogs to high-frequency canvas actions (such as Clear All); make destructive canvas edits recoverable via single-step Undo within the active overlay session, while isolating state cleanly across session `reset()`.
3. **Simulation-Only Automated Tests**: Tests must stay deterministic in-memory without touching real TCC, global event taps, real screen capture, or system pasteboard.

## Sandbox Build & Test Commands
```sh
HOME="$PWD/.spm_home" swift test --disable-sandbox
python3 Scripts/audit-architecture-invariants.py
Scripts/verify-test-boundary.sh
```
