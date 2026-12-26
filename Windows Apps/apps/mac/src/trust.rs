//! Both computers prove who they are, every time. Each has a private key that never leaves it, and knows the other's public one,
//! so there is no shared secret to leak. This PC's key lives in its security chip.
use base64::{engine::general_purpose::STANDARD, Engine};
use windows::{core::{Result, HSTRING, PCWSTR}, Win32::{Foundation::{E_FAIL, NTE_BAD_KEYSET, NTSTATUS}, Security::Cryptography::*}};

pub struct Me { key: NCRYPT_KEY_HANDLE }

pub fn b64(b: &[u8]) -> String { STANDARD.encode(b) }
fn hash(t: &str) -> Result<[u8; 32]> { let mut h = [0; 32]; unsafe { BCryptHash(BCRYPT_SHA256_ALG_HANDLE, None, t.as_bytes(), &mut h).ok()? }; Ok(h) }
/// Used once, so an old answer can't be played back.
pub fn nonce() -> Result<String> { let mut n = [0; 32]; unsafe { BCryptGenRandom(None, &mut n, BCRYPT_USE_SYSTEM_PREFERRED_RNG).ok()? }; Ok(b64(&n)) }
/// What each side signs. It names who is signing and covers everything agreed, so no part can be swapped.
pub fn words(who: &str, pc: &str, mac: &str, side: &str, w: u32, h: u32) -> String { format!("mac-side-screens/2|{who}|{pc}|{mac}|{side}|{w}|{h}") }

impl Me {
    /// With a name, a lasting key in the security chip. Without one, a throwaway for tests.
    pub fn new(name: Option<&str>) -> Result<Self> {
        unsafe {
            let (mut p, mut key) = (NCRYPT_PROV_HANDLE::default(), NCRYPT_KEY_HANDLE::default());
            NCryptOpenStorageProvider(&mut p, if name.is_some() { MS_PLATFORM_KEY_STORAGE_PROVIDER } else { MS_KEY_STORAGE_PROVIDER }, 0)?;
            let n = name.map(HSTRING::from);
            let id = n.as_ref().map_or(PCWSTR::null(), |n| PCWSTR(n.as_ptr()));
            let found = if name.is_some() { NCryptOpenKey(p, &mut key, id, CERT_KEY_SPEC(0), NCRYPT_FLAGS(0)) } else { Err(NTE_BAD_KEYSET.into()) };
            let r = match found {
                Err(e) if e.code() == NTE_BAD_KEYSET => NCryptCreatePersistedKey(p, &mut key, BCRYPT_ECDSA_P256_ALGORITHM, id, CERT_KEY_SPEC(0), NCRYPT_FLAGS(0)).and_then(|_| NCryptFinalizeKey(key, NCRYPT_FLAGS(0))),
                r => r,
            };
            let _ = NCryptFreeObject(NCRYPT_HANDLE(p.0));
            r.map(|_| Self { key })
        }
    }
    /// Safe to share: it can check this PC's signature but not make one.
    pub fn public(&self) -> Result<String> {
        let (mut b, mut n) = ([0u8; 72], 0);
        unsafe { NCryptExportKey(self.key, None, BCRYPT_ECCPUBLIC_BLOB, None, Some(&mut b), &mut n, NCRYPT_FLAGS(0))? };
        if n == 72 { Ok(b64(&b[8..])) } else { Err(E_FAIL.into()) }
    }
    pub fn sign(&self, t: &str) -> Result<String> {
        let (mut s, mut n) = ([0u8; 64], 0);
        unsafe { NCryptSignHash(self.key, None, &hash(t)?, Some(&mut s), &mut n, NCRYPT_FLAGS(0))? };
        if n == 64 { Ok(b64(&s)) } else { Err(E_FAIL.into()) }
    }
}
impl Drop for Me { fn drop(&mut self) { unsafe { let _ = NCryptFreeObject(NCRYPT_HANDLE(self.key.0)); } } }

/// Anything malformed counts as not signed.
pub fn signed(public: &str, t: &str, sig: &str) -> bool {
    let (Ok(p), Ok(s), Ok(h)) = (STANDARD.decode(public.trim()), STANDARD.decode(sig), hash(t)) else { return false };
    if p.len() != 64 || s.len() != 64 { return false }
    let mut b = BCRYPT_ECDSA_PUBLIC_P256_MAGIC.to_le_bytes().to_vec(); b.extend(32u32.to_le_bytes()); b.extend(p);
    unsafe {
        let mut k = BCRYPT_KEY_HANDLE::default();
        if BCryptImportKeyPair(BCRYPT_ECDSA_P256_ALG_HANDLE, None, BCRYPT_ECCPUBLIC_BLOB, &mut k, &b, 0).is_err() { return false }
        let ok = BCryptVerifySignature(k, None, &h, &s, BCRYPT_FLAGS(0)) == NTSTATUS(0);
        let _ = BCryptDestroyKey(k);
        ok
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test] fn only_the_right_key_and_words_pass() {
        let (a, b) = (Me::new(None).unwrap(), Me::new(None).unwrap());
        let (p, t) = (a.public().unwrap(), words("mac", "N1", "N2", "right", 1270, 1360));
        let s = a.sign(&t).unwrap();
        assert!(signed(&p, &t, &s));
        assert!(!signed(&b.public().unwrap(), &t, &s));
        for other in [words("pc", "N1", "N2", "right", 1270, 1360), words("mac", "N3", "N2", "right", 1270, 1360), words("mac", "N1", "N2", "left", 1270, 1360)] { assert!(!signed(&p, &other, &s)) }
        assert!(!signed(&p, &t, "") && !signed("", &t, &s) && !signed("junk", &t, "junk") && !signed(&b64(&[0; 64]), &t, &s));
        assert_ne!(nonce().unwrap(), nonce().unwrap());
    }
}
