# Working in LumaDeck

- Keep the old client, prototypes, preferences, registration, Dock and checkouts intact. Build only from Git objects in this project's ignored directories. No sudo, paid tools or services.
- Coordinate with the owner before every live console test. Never wake or take over an active session for testing. Use `--offline`, `--smoke` or gated `--measure` for console-free launches. Both `--verify-standby` and `--verify-wake-and-quit` contact the console and require owner coordination. Never open a normal launch just to verify packaging.
- Keep personal identifiers, account data, secrets, registration material, private addresses, screenshots, recordings, private logs and signing identities out of Git and diagnostics. Never dump preferences or Keychain contents. Enter pairing information in the app only.
- Read [HANDOFF.md](HANDOFF.md) and [TESTING.md](TESTING.md) first. The SwiftPM target needs `Scripts/deps.sh` and `Scripts/neural.sh` before compilation. Keep pin checks and derivative license notices current.
- Keep Swift in charge of lifecycle, C in charge of libchiaki lifetimes, and decoded pixels within Core Video and Metal. A stop completes only after join. Gamepad callbacks enqueue input. The audio render callback must remain allocation-free and lock-free.
- Preserve actual presentation instrumentation. Never use swap calls, command completion, or “one presentation per display tick” as proof that every source frame reached the screen.
- Assign independent reviewers for lifecycle, media and measurement changes. Verify findings in source and tests. Keep edits disjoint. Stop builds and competing GPU tasks before running the serialized idle gate. Never stop someone else's processes.
- Record trial boundaries, failures and unknowns. Keep the roadmap, handoff, decisions and measurements accurate before ending a milestone.
