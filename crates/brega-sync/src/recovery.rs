//! Password and Vault Key rotation.
//!
//! The recovery code lives in `brega_core::vault::recovery` (ADR-022).
//!
//! ## Password rotation
//!
//! Re-derives MK and MEK from the new password and re-wraps VK.
//! Does not change VK itself — all item keys remain valid.
//!
//! ## Full VK rotation (plan only)
//!
//! Generates a new VK. All items encrypted under the old VK must be
//! re-encrypted, so this returns a [`RotationPlan`] that the caller
//! executes transactionally.

use brega_core::vault::header::VaultHeader;
use brega_core::vault::keys::{KeyHierarchy, VaultKey, generate_vault_key};
use brega_crypto::SecretKey;
use uuid::Uuid;

use crate::Error;

// ── Password rotation ────────────────────────────────────────────────

/// Rotate the vault password.
///
/// Re-derives the Unlock Root Key (2SKD) from the **new** password and
/// the unchanged account [`SecretKey`], then re-derives MEK and re-wraps
/// VK in the header. Does **not** change VK — all item keys remain
/// valid. The Secret Key is unchanged by a password rotation.
///
/// Returns the updated header with new `kdf_salt`, `hkdf_salt`,
/// `vk_wrap_nonce`, and `vk_wrap_ct`.
///
/// # Errors
/// - [`Error::Crypto`] on KDF / AEAD failure.
/// - [`Error::Core`] if the old password/Secret Key fail to unwrap VK.
pub fn rotate_password(
    #[allow(clippy::similar_names)] old_password: &[u8],
    new_password: &[u8],
    secret_key: &SecretKey,
    header: &VaultHeader,
) -> Result<VaultHeader, Error> {
    // Unwrap VK with the old password + Secret Key.
    let old_urk = KeyHierarchy::derive_unlock_root_key(old_password, secret_key, header)?;
    let old_enc = KeyHierarchy::derive_mek(&old_urk, header)?;
    let vk = KeyHierarchy::unwrap_vk(&old_enc, header)?;

    // Generate new salts.
    let mut kdf_salt = [0_u8; 16];
    let mut hkdf_salt = [0_u8; 32];
    brega_crypto::random::fill_random(&mut kdf_salt)?;
    brega_crypto::random::fill_random(&mut hkdf_salt)?;

    // Build new header skeleton with new salts.
    let mut new_header = header.clone();
    new_header.kdf_salt = kdf_salt;
    new_header.hkdf_salt = hkdf_salt;

    // Derive new URK, MEK and re-wrap VK.
    let new_urk = KeyHierarchy::derive_unlock_root_key(new_password, secret_key, &new_header)?;
    let new_enc = KeyHierarchy::derive_mek(&new_urk, &new_header)?;
    let (nonce, ct) = KeyHierarchy::wrap_vk(&new_enc, &vk, &new_header)?;
    new_header.vk_wrap_nonce = *nonce.as_bytes();
    new_header.vk_wrap_ct = ct;

    Ok(new_header)
}

// ── Full VK rotation (plan only) ─────────────────────────────────────

/// An entity that needs re-encryption during VK rotation.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RotationItem {
    /// Entity kind (e.g. "task", "habit").
    pub entity_kind: String,
    /// Entity UUID.
    pub entity_id: Uuid,
}

/// A plan for full VK rotation.
///
/// The caller must re-encrypt each item in [`items`] under keys
/// derived from the new VK, then atomically commit the new header
/// and re-encrypted items. This struct does **not** perform the
/// rotation — it only describes what needs to happen.
#[derive(Debug)]
pub struct RotationPlan {
    /// The new vault key.
    pub new_vault_key: VaultKey,
    /// Items that must be re-encrypted.
    pub items: Vec<RotationItem>,
}

/// Plan a full VK rotation.
///
/// Generates a new VK and returns the plan. The caller provides the
/// list of all entity (kind, id) pairs that exist in the vault.
///
/// # Errors
/// Returns [`Error::Crypto`] on RNG failure.
pub fn plan_vault_key_rotation(entities: Vec<RotationItem>) -> Result<RotationPlan, Error> {
    let new_vk = generate_vault_key()?;
    Ok(RotationPlan {
        new_vault_key: new_vk,
        items: entities,
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]

    use super::*;
    use brega_core::vault::generate_vault_key;
    use brega_core::vault::header::{
        Argon2HeaderParams, FORMAT_VERSION, MAGIC, MIN_COMPAT_VERSION, STORAGE_LAYOUT_V1,
    };
    use brega_crypto::SecretKey;
    use time::OffsetDateTime;

    const fn fast_argon() -> Argon2HeaderParams {
        Argon2HeaderParams {
            t: 1,
            m_kib: 8,
            p: 1,
        }
    }

    fn test_secret_key() -> SecretKey {
        SecretKey::from_bytes([0x33; 16])
    }

    fn test_header() -> VaultHeader {
        VaultHeader {
            magic: MAGIC,
            format_version: FORMAT_VERSION,
            min_compatible_version: MIN_COMPAT_VERSION,
            vault_id: Uuid::from_bytes([1; 16]),
            account_id: Uuid::from_bytes([2; 16]),
            kdf_version: 1,
            kdf_salt: [2; 16],
            hkdf_salt: [3; 32],
            argon2: fast_argon(),
            vk_wrap_nonce: [0; 12],
            vk_wrap_ct: Vec::new(),
            created_at: OffsetDateTime::from_unix_timestamp(1_700_000_000).expect("ts"),
            storage_layout: STORAGE_LAYOUT_V1.to_string(),
            recovery: None,
        }
    }

    fn header_with_wrapped_vk(password: &[u8]) -> (VaultHeader, VaultKey) {
        let header_skel = test_header();
        let sk = test_secret_key();
        let urk = KeyHierarchy::derive_unlock_root_key(password, &sk, &header_skel).expect("urk");
        let mek = KeyHierarchy::derive_mek(&urk, &header_skel).expect("mek");
        let vk = generate_vault_key().expect("vk");
        let (nonce, ct) = KeyHierarchy::wrap_vk(&mek, &vk, &header_skel).expect("wrap");
        let header = VaultHeader {
            vk_wrap_nonce: *nonce.as_bytes(),
            vk_wrap_ct: ct,
            ..header_skel
        };
        (header, vk)
    }

    // ── Crockford Base32 ─────────────────────────────────────────────

    // ── Recovery key ─────────────────────────────────────────────────

    // ── Password rotation ────────────────────────────────────────────

    #[test]
    #[allow(clippy::similar_names)]
    fn password_rotation_roundtrip() {
        let (header, original_vk) = header_with_wrapped_vk(b"old-password");
        let sk = test_secret_key();

        // Rotate.
        let new_header =
            rotate_password(b"old-password", b"new-password", &sk, &header).expect("rotate");

        // Old password should fail.
        let old_urk =
            KeyHierarchy::derive_unlock_root_key(b"old-password", &sk, &new_header).expect("urk");
        let old_enc = KeyHierarchy::derive_mek(&old_urk, &new_header).expect("mek");
        assert!(KeyHierarchy::unwrap_vk(&old_enc, &new_header).is_err());

        // New password should succeed and recover same VK.
        let new_urk =
            KeyHierarchy::derive_unlock_root_key(b"new-password", &sk, &new_header).expect("urk");
        let new_enc = KeyHierarchy::derive_mek(&new_urk, &new_header).expect("mek");
        let recovered = KeyHierarchy::unwrap_vk(&new_enc, &new_header).expect("unwrap");
        assert_eq!(
            recovered.as_secret().expose_secret(),
            original_vk.as_secret().expose_secret()
        );
    }

    #[test]
    fn password_rotation_wrong_old_password_fails() {
        let (header, _vk) = header_with_wrapped_vk(b"correct");
        let sk = test_secret_key();
        assert!(rotate_password(b"wrong", b"new", &sk, &header).is_err());
    }

    // ── VK rotation plan ─────────────────────────────────────────────

    #[test]
    fn rotation_plan_lists_all_entities() {
        let items = vec![
            RotationItem {
                entity_kind: "task".into(),
                entity_id: Uuid::from_bytes([1; 16]),
            },
            RotationItem {
                entity_kind: "habit".into(),
                entity_id: Uuid::from_bytes([2; 16]),
            },
        ];
        let plan = plan_vault_key_rotation(items.clone()).expect("plan");
        assert_eq!(plan.items, items);
        // New VK should differ from any fixed value.
        assert_ne!(plan.new_vault_key.as_secret().expose_secret(), &[0; 32]);
    }
}
