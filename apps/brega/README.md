# brega app (iPhone + Mac)

One SwiftUI app target for iOS 26 and macOS 26 over the Rust core
([release-v1.md](../../docs/release-v1.md) N-04, N-05). The Xcode project is
generated from [`project.yml`](project.yml) with
[XcodeGen](https://github.com/yonaskolb/XcodeGen) and is not committed.

## Build and run

From the repository root:

```sh
cargo xtask xcframework          # Rust core -> bindings/swift/BregaFFI.xcframework
cd apps/brega
xcodegen generate                # writes Brega.xcodeproj
open Brega.xcodeproj             # run the "Brega" scheme on My Mac or a simulator
```

Command line:

```sh
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=-
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=26.5'
```

Re-run `cargo xtask xcframework` after changing Rust code, and
`xcodegen generate` after adding or removing files.

## Signing

Mac and simulator builds sign to run locally. Running on a device, or using
Keychain access groups and iCloud, needs a team: set it in Xcode
(Signing & Capabilities) or pass `DEVELOPMENT_TEAM=...` to `xcodebuild`.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/Brega/App` | App entry point |
| `Sources/Brega/Core` | App state, `CoreClient` over `BregaSwift`, Keychain, biometrics |
| `Sources/Brega/Features`, `Navigation`, `Components`, `Theme` | Screens and shared views |
| `Tests/BregaTests` | Unit tests, including a smoke test through the Rust core |

The simulator slice of the Rust core is arm64 only, so simulator builds
exclude x86_64.
