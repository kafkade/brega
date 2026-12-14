# Contract: core (UniFFI) and Swift surfaces

Additions to the `brega-uniffi` surface and its `BregaSwift` wrappers. New
record fields use `#[uniffi(default = …)]` (AGENTS.md Conventions). Existing
functions keep their signatures.

## Rust: `brega-core::vault` (pure, no I/O)

```rust
pub fn seal_header_with_code(header: &VaultHeader, code: &RecoveryCode) -> Result<Vec<u8>, Error>;
pub fn open_header_with_code(sealed: &[u8], code: &RecoveryCode) -> Result<VaultHeader, Error>;
pub fn seal_header_with_key(header: &VaultHeader, vk: &VaultKey) -> Result<Vec<u8>, Error>;
pub fn open_header_with_key(sealed: &[u8], vk: &VaultKey) -> Result<VaultHeader, Error>;
pub fn vault_tag(vault_id: Uuid) -> [u8; 16];
```

## Rust: `brega-storage`

```rust
// vault.rs: new device in an existing vault; sets pending reconcile.
pub fn join(path: &Path, header: VaultHeader, vk: VaultKey, label: Option<&str>) -> Result<OpenVault, Error>;
impl OpenVault {
    // Replace the recovery slot with `header`'s if the identity fields match.
    pub fn adopt_recovery_slot(&mut self, header: &VaultHeader) -> Result<bool, Error>;
}
// sync/transport.rs: forget the cursor, relay every event, pull fully before pushing.
pub fn feed_reset(vault: &OpenVault) -> Result<(), Error>;
```

## UniFFI exports

| Export | Purpose | Errors |
| --- | --- | --- |
| `join_vault_with_key(path, sealed_header_k, vault_key, device_label) -> Workspace` | Join with the synced key (Story 1). | `InvalidCredentials` (wrong key or tampered), `InvalidInput` (path exists) |
| `join_vault_with_code(path, sealed_header_r, recovery_code, device_label) -> BregaVaultRecovered { workspace, vault_key }` | Recover from iCloud (Story 3); returns VK so the app stores it. | `InvalidCredentials` |
| `sealed_header_vault_id(sealed_header_k, vault_key) -> String` | Which vault a synced key opens, before joining. | `InvalidCredentials` |
| `Workspace.seal_icloud_headers(recovery_code) -> BregaSealedHeaders { recovery, key }` | Seal the current header for upload. Checks that the code unwraps this vault's recovery slot first. | `InvalidCredentials` (code doesn't match) |
| `Workspace.seal_icloud_header_key() -> Vec<u8>` | Seal `header-k` alone, for a claim without the code (R13). | — |
| `Workspace.adopt_header(sealed_header_k) -> bool` | Adopt a newer recovery slot (R10). | `InvalidCredentials` |
| `Workspace.vault_tag() -> Vec<u8>` | For the D4 check. | — |
| `Workspace.sync_feed_reset()` | After a feed reset (R2) or a claim. | `StorageError` |

`header-r` can only be sealed while the recovery code is known (research
R13). The app calls `seal_icloud_headers` right after create and after a
reset, while it still holds the code it is showing. For a vault created before
this feature it asks the owner to type the code once, or to reset it. Sealed
headers are ciphertext, so the app may keep them in `UserDefaults` until they
are uploaded.

## Swift: transport

As implemented (plan Revision 2):

```swift
struct SyncPage: Sendable {
    let blobs: [Data]
    let cursor: Data
    let hasMore: Bool
    var feedReset: Bool = false      // true → resetSyncFeed(), pull from the start
}

protocol SyncDatabase: Sendable {        // CKDatabase in signed builds (T025); InMemorySyncDatabase in debug/tests
    func fetch(_ names: [String]) async throws -> [String: SyncRecord]
    func save(_ writes: [SyncWrite]) async throws   // atomic; all conditional (absent/unchanged) or all `any`
    func createZone() async throws
    func ensureSubscription() async throws
    func accountID() async throws -> String
}

actor CloudKitSyncTransport: SyncTransport   // throws SyncTransportError.feedMissing / .gap / .needsNewerVersion / .busy

struct VaultDirectory {                       // discovery, claim, reseal
    func remoteVault() async throws -> RemoteVault?            // nil: no vault in the zone
    func claim(tag: Data, headerR: Data?, headerK: Data) async throws -> ClaimResult  // .claimed(created:) | .otherVault
    func resealHeaders(headerR: Data?, headerK: Data?) async throws
}
```

`SyncCoordinator` adds `status: SyncStatus` (`idle`, `syncing`,
`paused(SyncPauseReason)`), `pause(_:)`, and three hooks the app sets:
`beforeRound` (account and vault-tag checks), `onFeedMissing` (claim the
zone; the round then calls `resetSyncFeed()`), and `afterRound` (upload a
new `header-r`, adopt a changed `header-k`).

`AppState` keeps its phases; first launch adds `iCloudCheck` (`unavailable`,
`checking`, `empty`, `found(RemoteVault, joinableVaultId:)`, `failed`) on
`.welcome`, and `vaultConflict` while unlocked. Methods: `checkICloud()`,
`joinICloudVault()`, `recoverFromICloud(code:)`, `createVault(confirmed:)`,
`setUpICloudRecovery(code:)`, `useICloudVault(code:)`, `keepLocalVault()`,
`iCloudDidChange()`.

BregaSwift wrappers: `BregaWorkspace.sealedHeaderVaultId(sealedHeaderK:vaultKey:)`,
`join(path:sealedHeaderK:vaultKey:deviceLabel:)`,
`join(path:sealedHeaderR:recoveryCode:deviceLabel:)`, and on a workspace
`sealICloudHeaders(recoveryCode:)`, `sealICloudHeaderKey()`,
`adoptHeader(_:)`, `vaultTag()`, `resetSyncFeed()`.
