//! The vault key and the v3 header, kept inside the encrypted library until
//! backups and sync move to the shared formats (spec 003, research R3;
//! data-model.md, "Interim vault key and header").
//!
//! Two `vault_meta` rows: `interim.vault_key` (32 bytes) and
//! `interim.header` (the serialized [`VaultHeader`]). No schema change, and
//! nothing outside the encrypted library.

use brega_core::vault::{VaultHeader, VaultKey};
use brega_crypto::SecretBytes;
use rusqlite::{Connection, OptionalExtension, params};
use zeroize::Zeroizing;

use crate::Error;

const VAULT_KEY: &str = "interim.vault_key";
const HEADER: &str = "interim.header";

/// Writes both rows, replacing any earlier ones.
pub fn write(conn: &Connection, vk: &VaultKey, header: &VaultHeader) -> Result<(), Error> {
    write_vault_key(conn, vk)?;
    write_header(conn, header)
}

fn write_vault_key(conn: &Connection, vk: &VaultKey) -> Result<(), Error> {
    conn.execute(
        "INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?1, ?2)",
        params![VAULT_KEY, &vk.as_secret().expose_secret()[..]],
    )?;
    Ok(())
}

/// Replaces the header row, as [`crate::vault::write_header`] replaces a
/// v3 package's `header` file.
pub fn write_header(conn: &Connection, header: &VaultHeader) -> Result<(), Error> {
    conn.execute(
        "INSERT OR REPLACE INTO vault_meta (key, value) VALUES (?1, ?2)",
        params![HEADER, header.to_bytes()],
    )?;
    Ok(())
}

/// Reads the vault key and the header. `None` when either row is missing,
/// which a library brega created never is.
pub fn read(conn: &Connection) -> Result<Option<(VaultKey, VaultHeader)>, Error> {
    let vk: Option<Zeroizing<Vec<u8>>> = conn
        .query_row(
            "SELECT value FROM vault_meta WHERE key = ?1",
            params![VAULT_KEY],
            |r| r.get::<_, Vec<u8>>(0).map(Zeroizing::new),
        )
        .optional()?;
    let header: Option<Vec<u8>> = conn
        .query_row(
            "SELECT value FROM vault_meta WHERE key = ?1",
            params![HEADER],
            |r| r.get(0),
        )
        .optional()?;
    let (Some(vk), Some(header)) = (vk, header) else {
        return Ok(None);
    };
    let mut bytes = Zeroizing::new([0_u8; 32]);
    if vk.len() != bytes.len() {
        return Err(Error::InvalidVaultOrCredentials);
    }
    bytes.copy_from_slice(&vk);
    let vk = VaultKey::from_secret(SecretBytes::new(*bytes));
    let header = VaultHeader::from_bytes(&header).map_err(|_| Error::InvalidVaultOrCredentials)?;
    Ok(Some((vk, header)))
}
