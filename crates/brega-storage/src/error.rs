//! Storage-layer errors.

use thiserror::Error as ThisError;

/// All errors produced by `brega-storage`.
#[derive(Debug, ThisError)]
#[non_exhaustive]
pub enum Error {
    /// File system, `SQLite`, or other I/O failure.
    #[error("i/o: {0}")]
    Io(#[from] std::io::Error),

    /// `SQLite` returned an error.
    #[error("sqlite: {0}")]
    Sqlite(#[from] rusqlite::Error),

    /// Vault file was not found at the given path.
    #[error("vault file not found")]
    NotFound,

    /// Requested operation is invalid for the current entity state.
    #[error("invalid state: {0}")]
    InvalidState(&'static str),

    /// Vault header was missing, malformed, didn't authenticate, or
    /// the wrong password was supplied. The three causes are
    /// intentionally indistinguishable to a caller.
    #[error("invalid vault or credentials")]
    InvalidVaultOrCredentials,

    /// Vault format is too new for this build.
    #[error("vault requires a newer version of brega")]
    UnsupportedVaultVersion,

    /// Vault uses a format older than v3 and must be re-initialized
    /// (export → re-init → import); there is no automatic migration
    /// (ADR-022).
    #[error(
        "vault uses an older format that this build does not open; export it with the build that created it, then re-initialize and import"
    )]
    VaultNeedsReinit,

    /// Migration framework refused to start: an already-applied
    /// migration's stored checksum no longer matches the embedded SQL.
    #[error("migration {version} checksum mismatch (developer/schema integrity check)")]
    MigrationChecksumMismatch {
        /// Migration version that failed the consistency check.
        version: u32,
    },

    /// Generic propagation from `brega-core`.
    #[error("core: {0}")]
    Core(#[from] brega_core::Error),

    /// Underlying cryptographic failure.
    #[error("crypto: {0}")]
    Crypto(#[from] brega_crypto::Error),

    /// Event log read encountered an event whose payload AEAD or
    /// signature did not verify.
    #[error("event log integrity check failed")]
    EventLogIntegrity,

    /// A sync blob is from a newer build (unknown envelope or wire
    /// version). Nothing after it is applied until the app is updated.
    #[error("sync data needs a newer version of brega")]
    SyncFormatTooNew,

    /// A sync blob failed authentication or could not be decoded. Nothing
    /// after it is applied.
    #[error("sync data could not be verified")]
    SyncDataInvalid,

    /// A local change is larger than a sync blob can hold, so it (and
    /// everything after it) can't be sent.
    #[error("a change is too large to sync")]
    SyncChangeTooLarge,

    /// The library can't be opened or created, for the reason given; every
    /// file and key was left as it was (spec 003).
    #[error("the library can't be opened: {0}")]
    Refused(crate::library::Refusal),

    /// The shared store's migration runner refused or failed. Its message
    /// names the step, never the library's content.
    #[error("migration: {0}")]
    Store(#[from] kafkade_store::StoreError),
}
