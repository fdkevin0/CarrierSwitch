# Upstream Tracking

- **Source**: <https://github.com/kolbicz/WQFiles>
- **License**: GPL-3.0-or-later (`LICENSE`)
- **Pinned Version**: `0.9.75`
- **Pinned Commit**: `a5fb9c70839e4774e9614929529cb3bad83ba60e` (2026-12-19)

## Included Files & Local Adjustments

Trimmed to the `worse_query` + `hotd0g` sandbox-grant primitives and access logging:

- `Sources/WQAccess/include/WQAccess.h` (adds `wq_clear_grants`)
- `Sources/WQAccess/include/WQHotdog.h`
- `Sources/WQAccess/WQAccess.m` (simplified for single-directory serial grants; `[wqaccess]` log prefix; `dispatch_once` initialization for log lock and `dlsym` loaders; releases held sandbox handles on `wq_clear_grants`; atomic `described` counter; shares `WQNormPath`, `WQSandboxConsume`, `WQSandboxRelease`, and `SecTask` externs via `WQAccessSafety.h`)
- `Sources/WQAccess/WQAccessSafety.h` (simplified `flock` + `.wq-caches-preserved` swap recovery for iOS 17+; cached Signulous regex; shared path/sandbox/SecTask helpers)
- `Sources/WQAccess/WQHotdog.m` (fixes lock-imbalance bug on non-4097 XPC resolve errors; unified TOC bookmark rewriter; resets inode cache & saved carrier bookmark on `wq_hotdog_reset`; device-only `#if` scoping without `-Wno-unused-function`; removes write-only `gProxy`, iOS 15/16 `LSApplicationProxy` fallback, and no-op `WQLocalized*` macros; consistent CarrierSwitch log text)

Excluded from upstream: file browser UI, LaunchServices parser, SQLite locks, inode scanner, and app localization bundles.
