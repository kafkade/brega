//! Error type exposed through the `UniFFI` boundary.
//!
//! Maps internal `brega-storage` and `brega-core` errors into a
//! Swift-friendly enum with safe, non-leaking messages.

/// Errors returned by the brega FFI layer.
///
/// Variants are chosen to give Swift callers enough granularity to
/// present useful UI without leaking cryptographic internals.
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum BregaError {
    /// The vault file was not found at the given path.
    #[error("vault not found at the specified path")]
    VaultNotFound,

    /// The password was wrong or the vault metadata was tampered with.
    #[error("invalid credentials or corrupted vault")]
    InvalidCredentials,

    /// The requested entity (task, project, habit, …) does not exist.
    #[error("entity not found")]
    NotFound,

    /// The workspace has been locked and cannot service requests.
    #[error("workspace is locked")]
    Locked,

    /// The operation is invalid for the entity's current state.
    #[error("invalid state: {message}")]
    InvalidState {
        /// Human-readable explanation.
        message: String,
    },

    /// A storage-layer failure (`SQLite`, I/O, migration).
    #[error("storage error: {message}")]
    StorageError {
        /// Human-readable explanation.
        message: String,
    },

    /// The caller supplied an invalid argument.
    #[error("invalid input: {message}")]
    InvalidInput {
        /// Human-readable explanation.
        message: String,
    },

    /// An unexpected internal error.
    #[error("internal error: {message}")]
    InternalError {
        /// Human-readable explanation.
        message: String,
    },

    /// The library wasn't opened or created, for `reason`; every file and
    /// key was left as it was (spec 003).
    #[error("the library can't be opened: {reason:?}")]
    Refused {
        /// Why.
        reason: BregaRefusal,
    },
}

/// Why a library wasn't opened or created (contracts/ffi-library.md). None
/// carries a key, a code or content.
#[derive(Clone, Copy, Debug, PartialEq, Eq, uniffi::Enum)]
pub enum BregaRefusal {
    /// This device's key doesn't open the library.
    WrongKey,
    /// The library is damaged, or isn't brega's.
    Damaged,
    /// The key doesn't fit, or the library is damaged.
    WrongKeyOrDamaged,
    /// The files aren't an encrypted brega library.
    NotEncrypted,
    /// A newer version of brega made the library.
    NewerVersion,
    /// An earlier test build's vault is at the old location.
    EarlierBuild,
    /// Another process is using the library.
    Busy,
    /// The library's folder can't be written.
    CantWrite,
}

impl From<brega_storage::library::Refusal> for BregaRefusal {
    fn from(r: brega_storage::library::Refusal) -> Self {
        use brega_storage::library::Refusal;
        match r {
            Refusal::WrongKey => Self::WrongKey,
            Refusal::Damaged => Self::Damaged,
            Refusal::WrongKeyOrDamaged => Self::WrongKeyOrDamaged,
            Refusal::NotEncrypted => Self::NotEncrypted,
            Refusal::NewerVersion => Self::NewerVersion,
            Refusal::EarlierBuild => Self::EarlierBuild,
            Refusal::Busy => Self::Busy,
            Refusal::CantWrite => Self::CantWrite,
        }
    }
}

impl From<brega_storage::Error> for BregaError {
    fn from(e: brega_storage::Error) -> Self {
        match e {
            brega_storage::Error::NotFound => Self::NotFound,
            brega_storage::Error::InvalidVaultOrCredentials => Self::InvalidCredentials,
            brega_storage::Error::UnsupportedVaultVersion => Self::StorageError {
                message: "vault requires a newer version of brega".into(),
            },
            brega_storage::Error::InvalidState(msg) => Self::InvalidState {
                message: msg.into(),
            },
            brega_storage::Error::Refused(reason) => Self::Refused {
                reason: reason.into(),
            },
            brega_storage::Error::MigrationChecksumMismatch { version } => Self::StorageError {
                message: format!("migration {version} checksum mismatch"),
            },
            other => Self::StorageError {
                message: other.to_string(),
            },
        }
    }
}

impl From<brega_sync::Error> for BregaError {
    fn from(e: brega_sync::Error) -> Self {
        match e {
            brega_sync::Error::WireFormat(message) => Self::InvalidInput {
                message: message.into(),
            },
            other => Self::StorageError {
                message: other.to_string(),
            },
        }
    }
}
