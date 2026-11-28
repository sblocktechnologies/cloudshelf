# Contributing

Bug reports and pull requests are welcome.

- **Server (Go 1.24+):** `go vet ./... && go test ./...`
- **Android:** `cd android && ./gradlew testDebugUnitTest assembleDebug`. Reader device tests: see `docs/android-architecture.md`.
- **macOS app:** `cd macos && xcodegen generate`, then build in Xcode. See `docs/macos-app.md`.

Keep pull requests small, one change each, with a test where it fits. Test with public-domain books (Standard Ebooks is a good source), never with copyrighted files. By sending a pull request you agree it is released under this repo's licence.
