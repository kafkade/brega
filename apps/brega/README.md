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

Command line (unit tests on both platforms; UI tests on the simulator):

```sh
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=macOS' CODE_SIGN_IDENTITY=-
xcodebuild test -project Brega.xcodeproj -scheme Brega \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=26.5'
xcodebuild test -project Brega.xcodeproj -scheme BregaUITests \
  -destination 'platform=iOS Simulator,name=iPhone 16,OS=26.5'
```

Launching with `-uiTesting` uses a fresh vault location and an in-memory key
store, so it never touches your real vault or Keychain.

Re-run `cargo xtask xcframework` after changing Rust code, and
`xcodegen generate` after adding or removing files.

## Signing and the Keychain

> This describes the current code. Under
> [ADR-025](../../docs/adr/ADR-025-shared-kafkade-vault-format.md) the app
> moves to the shared kafkade vault format: the database key stays on the
> device and the sync key stays out of iCloud Keychain unless you turn that on.

The app keeps the vault key in the Keychain (a Touch ID / Face ID-protected
copy on the device and an iCloud-synced copy). On macOS that needs a build
signed with a development team. Without one, the app still works, but it
warns that the key wasn't stored and you'll need the recovery code on every
launch.

To sign with your team (a free Personal Team is enough for your own Mac):

```sh
BREGA_DEVELOPMENT_TEAM=<your team ID> xcodegen generate
open Brega.xcodeproj   # first build from Xcode registers this Mac with the team
```

Simulator builds don't need a team.

## iCloud sync

Sync between devices goes through the owner's private iCloud
([ADR-024](../../docs/adr/ADR-024-icloud-sync-records.md), spec
[001](../../specs/001-icloud-sync/spec.md)). It is opt-in when generating the
project, because iCloud entitlements need a paid team's provisioning
profile and an unsigned build that has them doesn't launch on macOS:

```sh
BREGA_ICLOUD=YES BREGA_DEVELOPMENT_TEAM=<team ID> xcodegen generate
```

That includes [`icloud.yml`](icloud.yml): the CloudKit and push
entitlements, the iOS `remote-notification` background mode, and the
`BREGA_ICLOUD` compilation condition. Without it (CI, contributors) the app
builds as before and has no sync. The CloudKit adapter itself waits for the
Apple Developer Program (#249); until then the sync logic runs against an
in-memory zone in tests, and debug builds launched with
`-uiTesting -uiTestingICloud` use one too.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/Brega/App` | App entry point |
| `Sources/Brega/Core` | App state and unlock flow, `CoreClient` over `BregaSwift`, `VaultKeyStore` (Keychain), biometrics |
| `Sources/Brega/Features`, `Navigation`, `Components`, `Theme` | Screens and shared views |
| `Sources/Brega/Core/Sync` | Sync loop (`SyncCoordinator`), the iCloud feed layout over a `SyncDatabase` (`CloudKitSyncTransport`, `VaultDirectory`), and the in-memory zone for tests |
| `Tests/BregaTests` | Unit tests: unlock flow, tasks and areas through the Rust core, list rules, Keychain store, sync, joining and recovering from iCloud |
| `Tests/BregaUITests` | UI tests (iOS Simulator): onboarding and recovery-code confirmation, adding and completing a task, sync status in Settings |

The simulator slice of the Rust core is arm64 only, so simulator builds
exclude x86_64.
