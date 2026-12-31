//! Recovery code: the user-held secret that unwraps the Vault Key from the
//! header's recovery slot on a new device (R-08, ADR-022).
//!
//! 128 bits of CSPRNG entropy, shown as 26 Crockford Base32 characters in
//! five groups (`XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX`). Input is accepted in any
//! case, with or without separators, and with the usual `O→0`, `I/L→1`
//! substitutions.
//!
//! ```text
//! RWK  = HKDF-SHA256(ikm = code entropy, salt = slot salt, info = "brega/v3/recovery-wrap")
//! slot = AES-256-GCM(RWK, nonce, VK, aad = header.identity_aad() || slot salt)
//! ```

use brega_crypto::SecretBytes;
use brega_crypto::aead::{self, Key as AeadKey, Nonce};
use brega_crypto::base32;
use brega_crypto::kdf::hkdf_sha256_32;
use zeroize::Zeroizing;

use crate::Error;
use crate::vault::header::{RecoveryWrap, VaultHeader};
use crate::vault::keys::VaultKey;

const RECOVERY_WRAP_INFO: &[u8] = b"brega/v3/recovery-wrap";

/// Characters in a recovery code, without separators.
pub const RECOVERY_CODE_LEN: usize = 26;

/// Length of [`RecoveryCode::to_display`]'s output: five groups and four dashes.
const DISPLAY_LEN: usize = RECOVERY_CODE_LEN + 4;

/// A recovery code. Never logged; `Debug` is redacted.
pub struct RecoveryCode(SecretBytes<16>);

impl RecoveryCode {
    /// Generate a fresh random recovery code.
    ///
    /// # Errors
    /// [`Error::Crypto`] on RNG failure.
    pub fn generate() -> Result<Self, Error> {
        Ok(Self(SecretBytes::try_random()?))
    }

    /// Parse a code typed or scanned by the user.
    ///
    /// # Errors
    /// [`Error::InvalidEncoding`] if it isn't exactly 26 valid characters.
    pub fn parse(input: &str) -> Result<Self, Error> {
        // Pre-sized and ASCII-only, so it never reallocates and leaves no
        // unwiped copy of the code behind.
        let mut normalized = Zeroizing::new(String::with_capacity(RECOVERY_CODE_LEN));
        for c in input.chars() {
            if matches!(c, '-' | ' ') {
                continue;
            }
            if !c.is_ascii() || normalized.len() == RECOVERY_CODE_LEN {
                return Err(Error::InvalidEncoding);
            }
            normalized.push(match c.to_ascii_uppercase() {
                'O' => '0',
                'I' | 'L' => '1',
                other => other,
            });
        }
        if normalized.len() != RECOVERY_CODE_LEN {
            return Err(Error::InvalidEncoding);
        }
        let bytes =
            Zeroizing::new(base32::decode(&normalized, 16).map_err(|_| Error::InvalidEncoding)?);
        let arr: [u8; 16] = bytes
            .as_slice()
            .try_into()
            .map_err(|_| Error::InvalidEncoding)?;
        let code = Self(SecretBytes::new(arr));
        // Reject non-zero padding bits so each code has one spelling.
        if *code.encode() != *normalized {
            return Err(Error::InvalidEncoding);
        }
        Ok(code)
    }

    /// The code for display: `XXXXX-XXXXX-XXXXX-XXXXX-XXXXXX`.
    #[must_use]
    pub fn to_display(&self) -> Zeroizing<String> {
        let raw = self.encode();
        // Pre-sized and filled in place: a reallocation would free an unwiped
        // partial copy of the code.
        let mut shown = Zeroizing::new(String::with_capacity(DISPLAY_LEN));
        for (i, (start, end)) in [(0, 5), (5, 10), (10, 15), (15, 20), (20, RECOVERY_CODE_LEN)]
            .into_iter()
            .enumerate()
        {
            if i > 0 {
                shown.push('-');
            }
            shown.push_str(&raw[start..end]);
        }
        shown
    }

    fn encode(&self) -> Zeroizing<String> {
        Zeroizing::new(base32::encode(self.0.expose_secret()))
    }

    fn wrapping_key(&self, salt: &[u8; 32]) -> Result<AeadKey, Error> {
        self.derive_key(salt, RECOVERY_WRAP_INFO)
    }

    /// An AES key derived from this code with HKDF-SHA256 (`salt`, `info`).
    pub(crate) fn derive_key(&self, salt: &[u8; 32], info: &[u8]) -> Result<AeadKey, Error> {
        let k = hkdf_sha256_32(self.0.expose_secret(), salt, info)?;
        Ok(AeadKey::from_secret(k))
    }

    /// Wrap `vk` for the recovery slot of `header` (whose identity fields
    /// must already be final).
    ///
    /// # Errors
    /// [`Error::Crypto`] on RNG or AEAD failure.
    pub fn wrap(&self, vk: &VaultKey, header: &VaultHeader) -> Result<RecoveryWrap, Error> {
        let mut salt = [0_u8; 32];
        brega_crypto::random::fill_random(&mut salt)?;
        let nonce = Nonce::try_random()?;
        let ct = aead::seal(
            &self.wrapping_key(&salt)?,
            &nonce,
            &slot_aad(header, &salt),
            vk.as_secret().expose_secret(),
        )?;
        Ok(RecoveryWrap {
            salt,
            nonce: *nonce.as_bytes(),
            ct,
        })
    }

    /// Unwrap VK from `header`'s recovery slot.
    ///
    /// # Errors
    /// [`Error::InvalidVaultOrCredentials`] for a missing slot, a wrong
    /// code, or a tampered header — indistinguishably.
    pub fn unwrap(&self, header: &VaultHeader) -> Result<VaultKey, Error> {
        let slot = header
            .recovery
            .as_ref()
            .ok_or(Error::InvalidVaultOrCredentials)?;
        let pt: Zeroizing<Vec<u8>> = aead::open(
            &self
                .wrapping_key(&slot.salt)
                .map_err(|_| Error::InvalidVaultOrCredentials)?,
            &Nonce::from_bytes(slot.nonce),
            &slot_aad(header, &slot.salt),
            &slot.ct,
        )
        .map_err(|_| Error::InvalidVaultOrCredentials)?;
        let bytes: [u8; 32] = pt
            .as_slice()
            .try_into()
            .map_err(|_| Error::InvalidVaultOrCredentials)?;
        Ok(VaultKey::from_secret(SecretBytes::new(bytes)))
    }
}

impl core::fmt::Debug for RecoveryCode {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        f.write_str("RecoveryCode<REDACTED>")
    }
}

fn slot_aad(header: &VaultHeader, salt: &[u8; 32]) -> Vec<u8> {
    let mut aad = header.identity_aad();
    aad.extend_from_slice(salt);
    aad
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
    use uuid::Uuid;

    fn header() -> VaultHeader {
        VaultHeader {
            magic: MAGIC,
            format_version: FORMAT_VERSION,
            min_compatible_version: MIN_COMPAT_VERSION,
            vault_id: Uuid::from_bytes([1; 16]),
            account_id: Uuid::from_bytes([2; 16]),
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
        }
    }

    #[test]
    fn display_parses_back_in_any_spelling() {
        let code = RecoveryCode::generate().unwrap();
        let shown = code.to_display();
        assert_eq!(shown.len(), RECOVERY_CODE_LEN + 4);
        assert_eq!(shown.split('-').count(), 5);
        for variant in [
            shown.to_string(),
            shown.to_lowercase(),
            shown.replace('-', ""),
            shown.replace('-', " "),
            shown.replace('0', "O").replace('1', "l"),
        ] {
            let parsed = RecoveryCode::parse(&variant).unwrap();
            assert_eq!(*parsed.to_display(), *shown, "{variant}");
        }
    }

    #[test]
    fn display_is_built_in_one_allocation() {
        // A reallocation would free an unwiped partial copy of the code.
        let shown = RecoveryCode::generate().unwrap().to_display();
        assert_eq!(shown.len(), DISPLAY_LEN);
        assert_eq!(shown.capacity(), DISPLAY_LEN);
    }

    #[test]
    fn malformed_codes_are_rejected() {
        let shown = RecoveryCode::generate().unwrap().to_display();
        let raw = shown.replace('-', "");
        for bad in [
            String::new(),
            raw[..25].to_string(),
            format!("{raw}0"),
            format!("{}U", &raw[..25]),
            format!("{}Z", &raw[..25]), // non-zero padding bits
        ] {
            assert!(RecoveryCode::parse(&bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn wrap_unwrap_and_failures() {
        let vk = generate_vault_key().unwrap();
        let code = RecoveryCode::generate().unwrap();
        let mut h = header();
        h.recovery = Some(code.wrap(&vk, &h).unwrap());
        assert_eq!(code.unwrap(&h).unwrap().as_secret(), vk.as_secret());

        let other = RecoveryCode::generate().unwrap();
        assert!(matches!(
            other.unwrap(&h),
            Err(Error::InvalidVaultOrCredentials)
        ));

        let mut tampered = h.clone();
        tampered.vault_id = Uuid::from_bytes([9; 16]);
        assert!(matches!(
            code.unwrap(&tampered),
            Err(Error::InvalidVaultOrCredentials)
        ));

        // Rotating the password slot leaves the recovery slot valid.
        let mut rotated = h;
        rotated.kdf_salt = [7; 16];
        assert!(code.unwrap(&rotated).is_ok());

        assert!(matches!(
            code.unwrap(&header()),
            Err(Error::InvalidVaultOrCredentials)
        ));
    }
}
