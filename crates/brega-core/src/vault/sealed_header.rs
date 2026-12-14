//! The vault header sealed for iCloud (ADR-024, spec 001).
//!
//! A fresh device needs the vault header (it carries the recovery slot)
//! before it can open anything, but iCloud may hold only ciphertext. The
//! header is therefore stored twice, sealed under a key derived from the
//! recovery code (`header-r`) and under one derived from the Vault Key
//! (`header-k`):
//!
//! ```text
//! sealed = 0x01 ‖ salt[32] ‖ nonce[12] ‖ AES-256-GCM(key, nonce, aad, header.to_bytes())
//! key    = HKDF-SHA256(code | VK, salt, "brega/v1/icloud-header-recovery" | "brega/v1/icloud-header-key")
//! aad    = "brega-icloud-header" ‖ 0x01 ‖ b'r' | b'k'
//! ```
//!
//! The recovery code carries 128 random bits, so HKDF is enough (as for the
//! recovery slot, ADR-022 §3). Only the salt is in clear.

use brega_crypto::aead::{self, Key as AeadKey, Nonce};
use brega_crypto::kdf::{hkdf_sha256, hkdf_sha256_32};
use uuid::Uuid;

use crate::Error;
use crate::vault::header::VaultHeader;
use crate::vault::keys::VaultKey;
use crate::vault::recovery::RecoveryCode;

/// Version byte of a sealed header this build writes and reads.
pub const SEALED_HEADER_VERSION: u8 = 1;

const RECOVERY_INFO: &[u8] = b"brega/v1/icloud-header-recovery";
const KEY_INFO: &[u8] = b"brega/v1/icloud-header-key";
const TAG_INFO: &[u8] = b"brega/v1/icloud-vault-tag";
const AAD_PREFIX: &[u8] = b"brega-icloud-header";
const SLOT_RECOVERY: u8 = b'r';
const SLOT_KEY: u8 = b'k';
const SALT_LEN: usize = 32;
const NONCE_LEN: usize = 12;
const PREFIX_LEN: usize = 1 + SALT_LEN + NONCE_LEN;

/// Seal `header` under a key derived from the recovery code (`header-r`).
///
/// # Errors
/// [`Error::Crypto`] on RNG or AEAD failure.
pub fn seal_header_with_code(header: &VaultHeader, code: &RecoveryCode) -> Result<Vec<u8>, Error> {
    seal(header, SLOT_RECOVERY, |salt| {
        code.derive_key(salt, RECOVERY_INFO)
    })
}

/// Open a `header-r` record with the recovery code.
///
/// # Errors
/// - [`Error::UnsupportedVaultVersion`] for a newer sealed-header version.
/// - [`Error::InvalidVaultOrCredentials`] for a wrong code or a damaged
///   record, indistinguishably.
pub fn open_header_with_code(sealed: &[u8], code: &RecoveryCode) -> Result<VaultHeader, Error> {
    open(sealed, SLOT_RECOVERY, |salt| {
        code.derive_key(salt, RECOVERY_INFO)
    })
}

/// Seal `header` under a key derived from the Vault Key (`header-k`).
///
/// # Errors
/// [`Error::Crypto`] on RNG or AEAD failure.
pub fn seal_header_with_key(header: &VaultHeader, vk: &VaultKey) -> Result<Vec<u8>, Error> {
    seal(header, SLOT_KEY, |salt| key_from_vk(vk, salt))
}

/// Open a `header-k` record with the Vault Key.
///
/// # Errors
/// As [`open_header_with_code`].
pub fn open_header_with_key(sealed: &[u8], vk: &VaultKey) -> Result<VaultHeader, Error> {
    open(sealed, SLOT_KEY, |salt| key_from_vk(vk, salt))
}

/// An opaque 16-byte tag for `vault_id`, so a device can tell whether iCloud
/// holds its vault without revealing the id.
#[must_use]
pub fn vault_tag(vault_id: Uuid) -> [u8; 16] {
    let mut tag = [0_u8; 16];
    // HKDF-SHA256 accepts any output up to 8160 bytes, so 16 can't fail.
    if hkdf_sha256(vault_id.as_bytes(), &[], TAG_INFO, &mut tag).is_err() {
        tag = [0; 16];
    }
    tag
}

fn key_from_vk(vk: &VaultKey, salt: &[u8; SALT_LEN]) -> Result<AeadKey, Error> {
    Ok(AeadKey::from_secret(hkdf_sha256_32(
        vk.as_secret().expose_secret(),
        salt,
        KEY_INFO,
    )?))
}

fn aad(slot: u8) -> Vec<u8> {
    let mut aad = AAD_PREFIX.to_vec();
    aad.push(SEALED_HEADER_VERSION);
    aad.push(slot);
    aad
}

fn seal(
    header: &VaultHeader,
    slot: u8,
    key: impl FnOnce(&[u8; SALT_LEN]) -> Result<AeadKey, Error>,
) -> Result<Vec<u8>, Error> {
    let mut salt = [0_u8; SALT_LEN];
    brega_crypto::random::fill_random(&mut salt)?;
    let nonce = Nonce::try_random()?;
    let ct = aead::seal(&key(&salt)?, &nonce, &aad(slot), &header.to_bytes())?;
    let mut out = Vec::with_capacity(PREFIX_LEN + ct.len());
    out.push(SEALED_HEADER_VERSION);
    out.extend_from_slice(&salt);
    out.extend_from_slice(nonce.as_bytes());
    out.extend_from_slice(&ct);
    Ok(out)
}

fn open(
    sealed: &[u8],
    slot: u8,
    key: impl FnOnce(&[u8; SALT_LEN]) -> Result<AeadKey, Error>,
) -> Result<VaultHeader, Error> {
    let (&version, rest) = sealed
        .split_first()
        .ok_or(Error::InvalidVaultOrCredentials)?;
    if version > SEALED_HEADER_VERSION {
        return Err(Error::UnsupportedVaultVersion {
            required: u16::from(version),
            supported: u16::from(SEALED_HEADER_VERSION),
        });
    }
    if version != SEALED_HEADER_VERSION || rest.len() < SALT_LEN + NONCE_LEN {
        return Err(Error::InvalidVaultOrCredentials);
    }
    let (salt, rest) = rest.split_at(SALT_LEN);
    let (nonce, ct) = rest.split_at(NONCE_LEN);
    let salt: [u8; SALT_LEN] = salt
        .try_into()
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let nonce: [u8; NONCE_LEN] = nonce
        .try_into()
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    let key = key(&salt).map_err(|_| Error::InvalidVaultOrCredentials)?;
    let pt = aead::open(&key, &Nonce::from_bytes(nonce), &aad(slot), ct)
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
    VaultHeader::from_bytes(&pt).map_err(|_| Error::InvalidVaultOrCredentials)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]

    use super::*;
    use crate::vault::header::{
        Argon2HeaderParams, FORMAT_VERSION, MAGIC, MIN_COMPAT_VERSION, STORAGE_LAYOUT_V1,
    };
    use crate::vault::keys::generate_vault_key;
    use time::OffsetDateTime;

    fn header(vk: &VaultKey, code: &RecoveryCode) -> VaultHeader {
        let mut h = VaultHeader {
            magic: MAGIC,
            format_version: FORMAT_VERSION,
            min_compatible_version: MIN_COMPAT_VERSION,
            vault_id: Uuid::from_bytes([7; 16]),
            account_id: Uuid::from_bytes([8; 16]),
            kdf_version: 1,
            kdf_salt: [0; 16],
            hkdf_salt: [0; 32],
            argon2: Argon2HeaderParams {
                t: 1,
                m_kib: 8,
                p: 1,
            },
            vk_wrap_nonce: [0; 12],
            vk_wrap_ct: Vec::new(),
            created_at: OffsetDateTime::from_unix_timestamp(1_700_000_000).unwrap(),
            storage_layout: STORAGE_LAYOUT_V1.to_string(),
            recovery: None,
        };
        h.recovery = Some(code.wrap(vk, &h).unwrap());
        h
    }

    #[test]
    fn round_trips_with_the_code_and_with_the_key() {
        let vk = generate_vault_key().unwrap();
        let code = RecoveryCode::generate().unwrap();
        let h = header(&vk, &code);

        let r = seal_header_with_code(&h, &code).unwrap();
        let opened = open_header_with_code(&r, &code).unwrap();
        assert_eq!(opened.to_bytes(), h.to_bytes());
        // The header from iCloud recovers the Vault Key through its slot.
        assert_eq!(code.unwrap(&opened).unwrap().as_secret(), vk.as_secret());

        let k = seal_header_with_key(&h, &vk).unwrap();
        assert_eq!(
            open_header_with_key(&k, &vk).unwrap().to_bytes(),
            h.to_bytes()
        );
    }

    #[test]
    fn wrong_secret_tamper_and_swapped_slot_fail_alike() {
        let vk = generate_vault_key().unwrap();
        let code = RecoveryCode::generate().unwrap();
        let h = header(&vk, &code);
        let r = seal_header_with_code(&h, &code).unwrap();
        let k = seal_header_with_key(&h, &vk).unwrap();

        let other_code = RecoveryCode::generate().unwrap();
        let other_vk = generate_vault_key().unwrap();
        let mut tampered = r.clone();
        *tampered.last_mut().unwrap() ^= 1;
        let mut short = r.clone();
        short.truncate(PREFIX_LEN - 1);

        for result in [
            open_header_with_code(&r, &other_code),
            open_header_with_key(&k, &other_vk),
            open_header_with_code(&tampered, &code),
            open_header_with_code(&short, &code),
            open_header_with_code(&[], &code),
            // A header-k record presented as header-r (and vice versa).
            open_header_with_code(&k, &code),
            open_header_with_key(&r, &vk),
            open_header_with_code(&[0], &code),
        ] {
            assert!(matches!(result, Err(Error::InvalidVaultOrCredentials)));
        }
    }

    #[test]
    fn newer_version_is_reported_as_too_new() {
        let vk = generate_vault_key().unwrap();
        let code = RecoveryCode::generate().unwrap();
        let mut r = seal_header_with_code(&header(&vk, &code), &code).unwrap();
        r[0] = 2;
        assert!(matches!(
            open_header_with_code(&r, &code),
            Err(Error::UnsupportedVaultVersion { required: 2, .. })
        ));
    }

    #[test]
    fn each_seal_uses_a_fresh_salt_and_nonce() {
        let vk = generate_vault_key().unwrap();
        let code = RecoveryCode::generate().unwrap();
        let h = header(&vk, &code);
        let a = seal_header_with_key(&h, &vk).unwrap();
        let b = seal_header_with_key(&h, &vk).unwrap();
        assert_eq!(a[0], SEALED_HEADER_VERSION);
        assert_ne!(a[1..PREFIX_LEN], b[1..PREFIX_LEN]);
        assert_ne!(a, b);
    }

    #[test]
    fn vault_tag_is_stable_and_opaque() {
        let id = Uuid::from_bytes([7; 16]);
        assert_eq!(vault_tag(id), vault_tag(id));
        assert_ne!(vault_tag(id), vault_tag(Uuid::from_bytes([9; 16])));
        assert_ne!(vault_tag(id)[..], id.as_bytes()[..]);
    }
}
