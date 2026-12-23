# Upstream Tracking

- **Source**: <https://github.com/kolbicz/WQFiles>
- **License**: GPL-3.0-or-later (`LICENSE`)
- **Pinned Version**: `0.9.75`
- **Pinned Commit**: `a5fb9c70839e4774e9614929529cb3bad83ba60e` (2026-12-19)

## Included Files & Local Adjustments

Trimmed to the `worse_query` + `hotd0g` sandbox-grant primitives and access logging:

- `Sources/WQAccess/include/WQAccess.h` (adds `wq_clear_grants`)
- `Sources/WQAccess/include/WQHotdog.h`
- `Sources/WQAccess/WQAccess.m` (simplified for single-directory serial grants; `[wqaccess]` log prefix)
- `Sources/WQAccess/WQAccessSafety.h` (simplified `flock` + `.wq-caches-preserved` swap recovery for iOS 17+)
- `Sources/WQAccess/WQHotdog.m` (fixes lock-imbalance bug on non-4097 XPC resolve errors)

Excluded from upstream: file browser UI, LaunchServices parser, SQLite locks, inode scanner, and app localization bundles.
