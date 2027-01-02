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

Launching with `-uiTesting` uses a fresh library location and an in-memory
Keychain, so it never touches your real library or Keychain.
`-uiTestingRefusal <reason>` (debug builds) starts on a refusal screen, for
example `damaged` or `waiting`.

Re-run `cargo xtask xcframework` after changing Rust code, and
`xcodegen generate` after adding or removing files.

## Signing and the Keychain

The app's data is a library in kafkade-core's shared store
([spec 003](../../specs/003-shared-store-keys/spec.md)), in
`Application Support/brega/libraries/<id>/`, out of device backups. Its key is
made on the device and kept only in this device's Keychain, behind Face ID,
Touch ID or the passcode, in the access group `$(AppIdentifierPrefix)com.kafkade.brega`.
That needs a build signed with a development team, on a Mac or in the
Simulator; without one the app says it can't keep the key and stops there
(tests and `-uiTesting` launches use an in-memory Keychain instead). The vault
key also goes to iCloud Keychain, so another device can join from iCloud.

A library that can't be opened (a missing key, another key, damage, a newer
version, or an earlier build's vault) is explained and kept; nothing is
created over it. The owner can erase this device's copy after confirming,
then open the vault from iCloud or restore a backup.

To sign with your team (a free Personal Team is enough for your own Mac):

```sh
BREGA_DEVELOPMENT_TEAM=<your team ID> xcodegen generate
open Brega.xcodeproj   # first build from Xcode registers this Mac with the team
```

Simulator builds don't need a team to build and run their tests.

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
| `Sources/Brega/Core` | App state and unlock flow, `CoreClient` over `BregaSwift`, `LibraryKeyStore` and `LibraryLocation` (the library's key and folder), `VaultKeyStore` (the synced vault key), biometrics |
| `Sources/Brega/Features`, `Navigation`, `Components`, `Theme` | Screens and shared views |
| `Sources/Brega/Core/Sync` | Sync loop (`SyncCoordinator`), the iCloud feed layout over a `SyncDatabase` (`CloudKitSyncTransport`, `VaultDirectory`), and the in-memory zone for tests |
| `Tests/BregaTests` | Unit tests: unlock flow, tasks and areas through the Rust core, list rules, Keychain store, sync, joining and recovering from iCloud |
| `Tests/BregaUITests` | UI tests (iOS Simulator): onboarding and recovery-code confirmation, adding and completing a task, sync status in Settings, the refusal screens |

The simulator slice of the Rust core is arm64 only, so simulator builds
exclude x86_64.
