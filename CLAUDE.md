# Chalkcast

Native macOS 15+ lesson recorder. Read `docs/chalkcast-tech-spec.md` for behavior and `docs/module-contracts.md` for module APIs.

## Commands

- `make test PACKAGES=CaptureKit` runs one package's tests; `make test` runs all. Warnings are errors.
- `make build` generates the Xcode project and builds `build/Build/Products/Debug/Chalkcast.app`.
- `make format` before committing; `make lint` must pass.

## Rules

- Feature packages never import each other (only `AnnotationRender` imports `AnnotationKit`). `AppShell` does all wiring. `App/` stays a thin target.
- Swift 6 strict concurrency. Use `@unchecked Sendable` or `nonisolated(unsafe)` only with a comment stating what makes it safe.
- No main-thread work in any per-frame path.
- Dependencies: Apple frameworks, `KeyboardShortcuts` and `Sparkle` only.
- Never log file names, window titles or recording content.
- Use Swift Testing. Test behavior, not implementation.

## Testing on a developer machine

- Never trigger a permission prompt, change TCC, or switch on the real camera or microphone from a test or script. Use the synthetic sources.
- Tests never touch the real `~/Movies/Chalkcast`, `UserDefaults.standard` or Application Support; inject temporary locations.
- This Mac may have granted the signed app access to screen, camera and microphone, so no prompt will stop a mistake. Launch a built app only as `open -n <app> --args --sandbox <temporary folder>`, adding `--real-screen` only when the real screen is what you test. Quit only the instance you started.
- A test must not leave a window, process or event-capturing overlay behind.
