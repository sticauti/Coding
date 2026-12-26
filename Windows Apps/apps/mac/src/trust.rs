//! Both computers prove who they are, every time. Each has a private key that never leaves it, and knows the other's public one,
//! so there is no shared secret to leak. This PC's key lives in its security chip.
use base64::{engine::general_purpose::STANDARD, Engine};
use windows::{core::{Result, HSTRING, PCWSTR}, Win32::{Foundation::{E_FAIL, NTE_BAD_KEYSET, NTE_DEVICE_NOT_READY, NTE_NOT_SUPPORTED, NTSTATUS}, Security::Cryptography::*}};

pub struct Me { key: NCRYPT_KEY_HANDLE }
unsafe impl Send for Me {}

pub fn b64(b: &[u8]) -> String { STANDARD.encode(b) }
pub fn hash(t: &[u8]) -> Result<[u8; 32]> { let mut h = [0; 32]; unsafe { BCryptHash(BCRYPT_SHA256_ALG_HANDLE, None, t, &mut h).ok()? }; Ok(h) }
impl Me {
    /// A throwaway, for tests.
    #[cfg(any(test, feature = "pretend"))]
    pub fn new() -> Result<Self> { Self::make(MS_KEY_STORAGE_PROVIDER, PCWSTR::null(), false, true) }
    /// This PC's lasting key: in the security chip, or kept by Windows where there is no usable chip. Neither can be copied out.
    /// Only pairing may make one, so a chip that is slow to wake is never mistaken for a new PC.
    pub fn kept(name: &str, chip: bool, make: bool) -> Result<Self> { Self::make(if chip { MS_PLATFORM_KEY_STORAGE_PROVIDER } else { MS_KEY_STORAGE_PROVIDER }, PCWSTR(HSTRING::from(name).as_ptr()), true, make) }
    fn make(store: PCWSTR, name: PCWSTR, find: bool, make: bool) -> Result<Self> {
        unsafe {
            let (mut p, mut me) = (NCRYPT_PROV_HANDLE::default(), Self { key: NCRYPT_KEY_HANDLE::default() });
            NCryptOpenStorageProvider(&mut p, store, 0)?;
            let found = if find { NCryptOpenKey(p, &mut me.key, name, CERT_KEY_SPEC(0), NCRYPT_FLAGS(0)) } else { Err(NTE_BAD_KEYSET.into()) };
            let r = match found {
                Err(e) if e.code() == NTE_BAD_KEYSET && make => NCryptCreatePersistedKey(p, &mut me.key, BCRYPT_ECDSA_P256_ALGORITHM, name, CERT_KEY_SPEC(0), NCRYPT_FLAGS(0)).and_then(|_| NCryptFinalizeKey(me.key, NCRYPT_FLAGS(0))),
                r => r,
            };
            let _ = NCryptFreeObject(NCRYPT_HANDLE(p.0));
            r.map(|_| me)
        }
    }
    /// Removes the key for good, for "Forget this Mac" and uninstalling. True when it is gone, or was never there.
    pub fn remove(name: &str, chip: bool) -> bool {
        match Self::kept(name, chip, false) {
            Ok(mut m) => unsafe { let ok = NCryptDeleteKey(m.key, 0).is_ok(); if ok { m.key = NCRYPT_KEY_HANDLE::default() } ok }, // deleting also lets go of it
            Err(e) => [NTE_BAD_KEYSET, NTE_DEVICE_NOT_READY, NTE_NOT_SUPPORTED].contains(&e.code()), // no such key, or no chip to hold one
        }
    }
    /// Safe to share: it can check this PC's signature but not make one.
    pub fn public_bytes(&self) -> Result<[u8; 64]> {
        let (mut b, mut n) = ([0u8; 72], 0);
        unsafe { NCryptExportKey(self.key, None, BCRYPT_ECCPUBLIC_BLOB, None, Some(&mut b), &mut n, NCRYPT_FLAGS(0))? };
        if n == 72 { Ok(b[8..].try_into().unwrap()) } else { Err(E_FAIL.into()) }
    }
    pub fn sign_bytes(&self, t: &[u8]) -> Result<[u8; 64]> {
        let (mut s, mut n) = ([0u8; 64], 0);
        unsafe { NCryptSignHash(self.key, None, &hash(t)?, Some(&mut s), &mut n, NCRYPT_FLAGS(0))? };
        if n == 64 { Ok(s) } else { Err(E_FAIL.into()) }
    }
}
impl Drop for Me { fn drop(&mut self) { if self.key.0 != 0 { unsafe { let _ = NCryptFreeObject(NCRYPT_HANDLE(self.key.0)); } } } }

/// Also refuses a public key that isn't on the curve, as Windows checks that when it takes one in.
pub fn signed_bytes(p: &[u8], t: &[u8], s: &[u8]) -> bool {
    let Ok(h) = hash(t) else { return false };
    if p.len() != 64 || s.len() != 64 { return false }
    let mut b = BCRYPT_ECDSA_PUBLIC_P256_MAGIC.to_le_bytes().to_vec(); b.extend(32u32.to_le_bytes()); b.extend_from_slice(p);
    unsafe {
        let mut k = BCRYPT_KEY_HANDLE::default();
        if BCryptImportKeyPair(BCRYPT_ECDSA_P256_ALG_HANDLE, None, BCRYPT_ECCPUBLIC_BLOB, &mut k, &b, 0).is_err() { return false }
        let ok = BCryptVerifySignature(k, None, &h, s, BCRYPT_FLAGS(0)) == NTSTATUS(0);
        let _ = BCryptDestroyKey(k);
        ok
    }
}

