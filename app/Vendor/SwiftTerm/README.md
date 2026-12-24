# SwiftTerm, vendored

The terminal emulator behind Recorder's Terminal view (021). MIT, see `LICENSE`.

- Upstream: https://github.com/migueldeicaza/SwiftTerm
- Tag: `v1.99.6`, commit `2ac12e98beadedc67cd56e622285a38f369075b8`

Vendored because upstream's build plugin runs only after it is trusted in Xcode on each machine, and versions without the plugin lack security fixes for hostile terminal output (GHSA-45h2-xwcc-qjvw, GHSA-5f3c-w4m7-9mfw, GHSA-9jmh-5x69-6m2p, GHSA-4fp8-c22g-v2h2).

## What is here
- `Sources/SwiftTerm`, `LICENSE`: upstream's, unmodified. Don't edit them.
- `Sources/Generated`: the two files the plugin would write.
- `Package.swift`: ours. Only the library target, for macOS. Left out: the build plugin and its generator, swift-png (used off Apple platforms only), swift-argument-parser, swift-docc-plugin, the other executables and the tests.

## Updating
1. Clone upstream at the new tag and read what changed in `Sources/SwiftTermBuildInfoGenerator` and `Package.swift`. Check the repo's security advisories.
2. Replace `Sources/SwiftTerm` and `LICENSE` with the tag's.
3. In the clone, build and run the generator:
   ```sh
   swiftc -o /tmp/gen Sources/SwiftTermBuildInfoGenerator/*.swift
   SWIFTTERM_BUILD_TAG=<tag> SWIFTTERM_BUILD_COMMIT=<commit> SWIFTTERM_BUILD_DIRTY=0 \
     /tmp/gen . <here>/Sources/Generated/SwiftTermBuildInfo.swift <here>/Sources/Generated/SwiftTermTerminfo.swift
   ```
4. Update the tag and commit above, then run the app's tests.
