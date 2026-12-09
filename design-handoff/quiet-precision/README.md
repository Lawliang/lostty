# Lostty implementation package

1. Extract this folder somewhere on your Mac that Claude Code can read, preferably inside the Lostty repository under `design-handoff/quiet-precision/`.
2. Open `quiet-precision.html` in a browser for the final interactive reference.
3. In your Lostty Claude terminal, paste:

> Read `design-handoff/quiet-precision/CLAUDE.md` in full, then inspect `design-handoff/quiet-precision/quiet-precision.html` in full. Implement the approved Quiet Precision terminal design in the actual Lostty application, following the handoff and acceptance criteria. Inspect the existing architecture first, preserve all unrelated functionality and actual Ghostty sessions, and verify the result by building and testing. Do not redesign or use mock data in production. Report any blockers and deviations.

Adjust the path if you extracted elsewhere. The HTML is an exact copy of the final approved prototype, not a new design. All four inline scripts passed `node --check`. Browser interaction testing was not performed.

HTML SHA-256: `89666d7151ccca475ad6f9ae89abf36be3cee72e9c66116500faa1c5148802e4`
