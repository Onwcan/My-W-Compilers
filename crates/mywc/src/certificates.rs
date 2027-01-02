//! Finds the user's code-signing certificates and signs programs with them, with Windows'
//! own functions. It reads the certificate store and never changes it.
//!
//! The DLLs are loaded only when they are needed, so that other commands start as fast as
//! without this.

use std::ffi::{c_char, c_void, CStr, OsStr};
use std::fs::File;
use std::io;
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::OpenOptionsExt;
use std::os::windows::io::AsRawHandle;
use std::path::Path;
use std::ptr::{null, null_mut};
use std::time::Duration;

use crate::args::Result;
use crate::{pe, win};

const LOAD_LIBRARY_SEARCH_SYSTEM32: u32 = 0x800;

const CERT_STORE_PROV_SYSTEM_W: usize = 10;
const CERT_STORE_OPEN_EXISTING_FLAG: u32 = 0x4000;
const CERT_STORE_READONLY_FLAG: u32 = 0x8000;
const CERT_SYSTEM_STORE_CURRENT_USER: u32 = 0x1_0000;
const CERT_KEY_PROV_INFO_PROP_ID: u32 = 2;
const CERT_SHA1_HASH_PROP_ID: u32 = 3;
const CERT_NAME_SIMPLE_DISPLAY_TYPE: u32 = 4;
const CERT_NAME_ISSUER_FLAG: u32 = 1;
/// The purpose "code signing" in a certificate.
const CODE_SIGNING: &CStr = c"1.3.6.1.5.5.7.3.3";

const SIGNER_SUBJECT_FILE: u32 = 1;
const SIGNER_CERT_STORE: u32 = 2;
/// The issuers' certificates go into the signature too, apart from the root.
const SIGNER_CERT_POLICY_CHAIN_NO_ROOT: u32 = 8;
const SIGNER_TIMESTAMP_RFC3161: u32 = 2;
const CALG_SHA_256: u32 = 0x800C;
const SHA_256: &CStr = c"2.16.840.1.101.3.4.2.1";
/// `HRESULT` of `ERROR_SHARING_VIOLATION`
const FILE_IN_USE: i32 = 0x8007_0020_u32 as i32;

type Handle = *mut c_void;

#[repr(C)]
struct Blob {
    size: u32,
    data: *const u8,
}

impl Blob {
    /// SAFETY: the certificate that this belongs to must still be there.
    unsafe fn bytes(&self) -> &[u8] {
        match self.size {
            0 => &[],
            size => std::slice::from_raw_parts(self.data, size as usize),
        }
    }
}

/// The first part of `CERT_INFO`.
#[repr(C)]
struct CertInfo {
    version: u32,
    serial_number: Blob,
    algorithm: *const c_char,
    parameters: Blob,
    issuer: Blob,
    not_before: [u32; 2],
    not_after: [u32; 2],
    subject: Blob,
}

/// `CERT_CONTEXT`
#[repr(C)]
struct CertContext {
    encoding: u32,
    encoded: *const u8,
    encoded_size: u32,
    info: *const CertInfo,
    store: Handle,
}

/// `CTL_USAGE`
#[repr(C)]
struct Usage {
    count: u32,
    names: *const *const c_char,
}

/// `SIGNER_FILE_INFO`
#[repr(C)]
struct FileInfo {
    size: u32,
    path: *const u16,
    file: Handle,
}

/// `SIGNER_SUBJECT_INFO`
#[repr(C)]
struct SubjectInfo {
    size: u32,
    index: *const u32,
    choice: u32,
    file: *const FileInfo,
}

/// `SIGNER_CERT_STORE_INFO`
#[repr(C)]
struct CertStoreInfo {
    size: u32,
    cert: *const CertContext,
    policy: u32,
    store: Handle,
}

/// `SIGNER_CERT`
#[repr(C)]
struct SignerCert {
    size: u32,
    choice: u32,
    store: *const CertStoreInfo,
    window: Handle,
}

/// `SIGNER_SIGNATURE_INFO`
#[repr(C)]
struct SignatureInfo {
    size: u32,
    hash: u32,
    attribute_choice: u32,
    attributes: *const c_void,
    authenticated: *const c_void,
    unauthenticated: *const c_void,
}

type CertOpenStore = unsafe extern "system" fn(usize, u32, usize, u32, *const u16) -> Handle;
type CertCloseStore = unsafe extern "system" fn(Handle, u32) -> i32;
type CertEnumCertificatesInStore =
    unsafe extern "system" fn(Handle, *const CertContext) -> *const CertContext;
type CertDuplicateCertificateContext =
    unsafe extern "system" fn(*const CertContext) -> *const CertContext;
type CertFreeCertificateContext = unsafe extern "system" fn(*const CertContext) -> i32;
type CertGetCertificateContextProperty =
    unsafe extern "system" fn(*const CertContext, u32, *mut c_void, *mut u32) -> i32;
type CertGetEnhancedKeyUsage =
    unsafe extern "system" fn(*const CertContext, u32, *mut c_void, *mut u32) -> i32;
type CertGetNameStringW =
    unsafe extern "system" fn(*const CertContext, u32, u32, *const c_void, *mut u16, u32) -> u32;
type CertVerifyTimeValidity = unsafe extern "system" fn(*const u32, *const CertInfo) -> i32;

type ImageRemoveCertificate = unsafe extern "system" fn(Handle, u32) -> i32;
type SignerSignEx2 = unsafe extern "system" fn(
    u32,
    *const SubjectInfo,
    *const SignerCert,
    *const SignatureInfo,
    *const c_void,
    u32,
    *const c_char,
    *const u16,
    *const c_void,
    *const c_void,
    *mut Handle,
    *const c_void,
    *const c_void,
) -> i32;
type SignerFreeSignerContext = unsafe extern "system" fn(Handle) -> i32;

#[link(name = "kernel32")]
extern "system" {
    fn LoadLibraryExW(name: *const u16, file: Handle, flags: u32) -> Handle;
    fn GetProcAddress(library: Handle, name: *const c_char) -> *const c_void;
    fn FileTimeToSystemTime(time: *const [u32; 2], parts: *mut [u16; 8]) -> i32;
}

fn wide(text: impl AsRef<OsStr>) -> Vec<u16> {
    text.as_ref().encode_wide().chain([0]).collect()
}

fn size<T>() -> u32 {
    std::mem::size_of::<T>() as u32
}

/// A DLL of Windows, never one from another folder. It stays loaded until mywc ends.
struct Library(Handle);

impl Library {
    fn load(name: &str) -> Result<Library> {
        // SAFETY: the name ends with a zero.
        let library = unsafe {
            LoadLibraryExW(wide(name).as_ptr(), null_mut(), LOAD_LIBRARY_SEARCH_SYSTEM32)
        };
        if library.is_null() {
            return Err(format!("can't load {name}: {}", io::Error::last_os_error()));
        }
        Ok(Library(library))
    }

    /// SAFETY: `F` must be the type of the function with this name.
    unsafe fn function<F: Copy>(&self, name: &CStr) -> Result<F> {
        const { assert!(std::mem::size_of::<F>() == std::mem::size_of::<*const c_void>()) };
        let address = GetProcAddress(self.0, name.as_ptr());
        if address.is_null() {
            return Err(format!("this Windows has no function {}", name.to_string_lossy()));
        }
        Ok(std::mem::transmute_copy(&address))
    }
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Validity {
    Valid,
    Expired,
    NotYet,
}

/// A certificate with a private key that may sign programs.
pub struct Certificate {
    /// 40 capital hexadecimal digits, as Windows shows them.
    pub thumbprint: String,
    pub owner: String,
    pub issuer: String,
    pub validity: Validity,
    pub last_day: String,
    /// Made by its owner. No other PC trusts it.
    pub self_signed: bool,
    context: *const CertContext,
    free: CertFreeCertificateContext,
}

impl Drop for Certificate {
    fn drop(&mut self) {
        // SAFETY: `context` is our own copy, and this is the only place that frees it.
        unsafe { (self.free)(self.context) };
    }
}

/// The user's certificates for signing programs, also those that aren't valid now. Windows
/// shows certificates on USB tokens here while the token is plugged in.
pub fn list() -> Result<Vec<Certificate>> {
    let crypt32 = Library::load("crypt32.dll")?;
    // SAFETY: the types are those that Microsoft documents for these functions.
    let (open, close, next) = unsafe {
        (
            crypt32.function::<CertOpenStore>(c"CertOpenStore")?,
            crypt32.function::<CertCloseStore>(c"CertCloseStore")?,
            crypt32.function::<CertEnumCertificatesInStore>(c"CertEnumCertificatesInStore")?,
        )
    };
    let reader = Reader::new(&crypt32)?;
    let flags =
        CERT_SYSTEM_STORE_CURRENT_USER | CERT_STORE_READONLY_FLAG | CERT_STORE_OPEN_EXISTING_FLAG;
    let mut found = Vec::new();
    // SAFETY: the name ends with a zero. Each certificate is used before the next call, which
    // frees it; `read` makes a copy of those that stay.
    unsafe {
        let store = open(CERT_STORE_PROV_SYSTEM_W, 0, 0, flags, wide("My").as_ptr());
        if store.is_null() {
            return Ok(found); // this user never had a certificate
        }
        let mut certificate = next(store, null());
        while !certificate.is_null() {
            found.extend(reader.read(certificate));
            certificate = next(store, certificate);
        }
        close(store, 0);
    }
    Ok(found)
}

/// The functions that read one certificate.
struct Reader {
    copy: CertDuplicateCertificateContext,
    free: CertFreeCertificateContext,
    property: CertGetCertificateContextProperty,
    usage: CertGetEnhancedKeyUsage,
    name: CertGetNameStringW,
    validity: CertVerifyTimeValidity,
}

impl Reader {
    fn new(crypt32: &Library) -> Result<Reader> {
        // SAFETY: the types are those that Microsoft documents for these functions.
        unsafe {
            Ok(Reader {
                copy: crypt32.function(c"CertDuplicateCertificateContext")?,
                free: crypt32.function(c"CertFreeCertificateContext")?,
                property: crypt32.function(c"CertGetCertificateContextProperty")?,
                usage: crypt32.function(c"CertGetEnhancedKeyUsage")?,
                name: crypt32.function(c"CertGetNameStringW")?,
                validity: crypt32.function(c"CertVerifyTimeValidity")?,
            })
        }
    }

    /// Nothing if it can't sign programs.
    ///
    /// SAFETY: `certificate` must be valid during the call.
    unsafe fn read(&self, certificate: *const CertContext) -> Option<Certificate> {
        let mut length = 0;
        let has_key =
            (self.property)(certificate, CERT_KEY_PROV_INFO_PROP_ID, null_mut(), &mut length) != 0;
        if !has_key || !self.may_sign_programs(certificate) {
            return None;
        }
        let mut hash = [0u8; 20];
        length = 20;
        let data = hash.as_mut_ptr().cast();
        if (self.property)(certificate, CERT_SHA1_HASH_PROP_ID, data, &mut length) == 0 {
            return None;
        }
        let info = &*(*certificate).info;
        let mut time = [0u16; 8];
        FileTimeToSystemTime(&info.not_after, &mut time);
        Some(Certificate {
            thumbprint: hash.iter().map(|byte| format!("{byte:02X}")).collect(),
            owner: self.name(certificate, 0),
            issuer: self.name(certificate, CERT_NAME_ISSUER_FLAG),
            validity: match (self.validity)(null(), info) {
                0 => Validity::Valid,
                1.. => Validity::Expired,
                _ => Validity::NotYet,
            },
            last_day: format!("{}-{:02}-{:02}", time[0], time[1], time[3]),
            self_signed: info.issuer.bytes() == info.subject.bytes(),
            context: (self.copy)(certificate),
            free: self.free,
        })
    }

    /// SAFETY: as for `read`.
    unsafe fn may_sign_programs(&self, certificate: *const CertContext) -> bool {
        let mut length = 0;
        if (self.usage)(certificate, 0, null_mut(), &mut length) == 0 || length < size::<Usage>() {
            return false;
        }
        // Numbers of 8 bytes, because the answer starts with a structure.
        let mut answer = vec![0u64; (length as usize).div_ceil(8)];
        if (self.usage)(certificate, 0, answer.as_mut_ptr().cast(), &mut length) == 0 {
            return false;
        }
        let usage = &*answer.as_ptr().cast::<Usage>();
        (0..usage.count as usize).any(|i| CStr::from_ptr(*usage.names.add(i)) == CODE_SIGNING)
    }

    /// SAFETY: as for `read`.
    unsafe fn name(&self, certificate: *const CertContext, flags: u32) -> String {
        let mut text = [0u16; 256];
        let kind = CERT_NAME_SIMPLE_DISPLAY_TYPE;
        let length = (self.name)(certificate, kind, flags, null(), text.as_mut_ptr(), 256);
        String::from_utf16_lossy(&text[..(length as usize).saturating_sub(1)])
    }
}

/// Whether Windows can sign this file: only programs and DLLs.
pub fn can_sign(file: &Path) -> bool {
    pe::is_program(file)
}

/// Signs a program or DLL in place; an older signature is replaced. A certificate on a USB
/// token may ask for its PIN. `timestamp`: the address of a server for time stamps.
pub fn sign(certificate: &Certificate, file: &Path, timestamp: Option<&str>) -> Result<()> {
    let mssign32 = Library::load("mssign32.dll")?;
    // SAFETY: the types are those that Microsoft documents for these functions.
    let (sign, free) = unsafe {
        (
            mssign32.function::<SignerSignEx2>(c"SignerSignEx2")?,
            mssign32.function::<SignerFreeSignerContext>(c"SignerFreeSignerContext")?,
        )
    };
    let path = wide(file);
    let server = timestamp.map(wide);
    let index = 0;
    let file = FileInfo { size: size::<FileInfo>(), path: path.as_ptr(), file: null_mut() };
    let subject = SubjectInfo {
        size: size::<SubjectInfo>(),
        index: &index,
        choice: SIGNER_SUBJECT_FILE,
        file: &file,
    };
    let store = CertStoreInfo {
        size: size::<CertStoreInfo>(),
        cert: certificate.context,
        policy: SIGNER_CERT_POLICY_CHAIN_NO_ROOT,
        store: null_mut(),
    };
    let signer = SignerCert {
        size: size::<SignerCert>(),
        choice: SIGNER_CERT_STORE,
        store: &store,
        window: null_mut(),
    };
    let signature = SignatureInfo {
        size: size::<SignatureInfo>(),
        hash: CALG_SHA_256,
        attribute_choice: 0,
        attributes: null(),
        authenticated: null(),
        unauthenticated: null(),
    };
    let mut tries = 0;
    loop {
        let mut context = null_mut();
        // SAFETY: every structure has the size that it names and lives until the call ends,
        // and so do the texts, which end with a zero.
        let result = unsafe {
            let result = sign(
                0,
                &subject,
                &signer,
                &signature,
                null(),
                if server.is_some() { SIGNER_TIMESTAMP_RFC3161 } else { 0 },
                if server.is_some() { SHA_256.as_ptr() } else { null() },
                server.as_ref().map_or(null(), |s| s.as_ptr()),
                null(),
                null(),
                &mut context,
                null(),
                null(),
            );
            if !context.is_null() {
                free(context);
            }
            result
        };
        // An antivirus scan can hold a new file for a moment.
        if result == FILE_IN_USE && tries < 40 {
            tries += 1;
            std::thread::sleep(Duration::from_millis(50));
            continue;
        }
        if result >= 0 {
            return Ok(());
        }
        return Err(explain(result));
    }
}

/// Takes the signature out of a program or DLL. The rest of the file stays the same.
pub fn remove_signature(file: &Path) -> Result<()> {
    let imagehlp = Library::load("imagehlp.dll")?;
    // SAFETY: the type is the one that Microsoft documents for this function.
    let remove: ImageRemoveCertificate = unsafe { imagehlp.function(c"ImageRemoveCertificate")? };
    let mut tries = 0;
    loop {
        // Nobody else may have the file open meanwhile.
        let open = File::options().read(true).write(true).share_mode(0).open(file);
        let error = match open {
            // SAFETY: `open` is a file that stays open until the call ends.
            Ok(open) if unsafe { remove(open.as_raw_handle(), 0) } != 0 => return Ok(()),
            Ok(_) => io::Error::last_os_error(),
            Err(e) => e,
        };
        // An antivirus scan can hold a new file for a moment.
        if error.raw_os_error() != Some(win::ERROR_IN_USE) || tries == 40 {
            return Err(format!("can't remove the signature of {}: {error}", file.display()));
        }
        tries += 1;
        std::thread::sleep(Duration::from_millis(50));
    }
}

fn explain(result: i32) -> String {
    let code = result as u32;
    // Errors of Windows' network functions, which have no text here.
    if (0x8007_2EE0..0x8007_3000).contains(&code) {
        return format!(
            "the server for time stamps can't be reached, or didn't answer (0x{code:08X})"
        );
    }
    let text = io::Error::from_raw_os_error(result).to_string();
    let text = text.split(" (os error").next().unwrap_or_default();
    format!("Windows says: {text} (0x{code:08X})")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn structures_have_the_size_that_windows_expects() {
        assert_eq!(size::<CertContext>(), 40);
        assert_eq!(std::mem::offset_of!(CertInfo, issuer), 48);
        assert_eq!(std::mem::offset_of!(CertInfo, not_after), 72);
        assert_eq!(std::mem::offset_of!(CertInfo, subject), 80);
        assert_eq!(size::<SubjectInfo>(), 32);
        assert_eq!(size::<CertStoreInfo>(), 32);
        assert_eq!(size::<SignerCert>(), 24);
        assert_eq!(size::<SignatureInfo>(), 40);
    }

    #[test]
    fn explains_errors() {
        let text = |code: u32| explain(code as i32);
        assert!(text(0x8007_2EFD).starts_with("the server for time stamps"));
        let denied = text(0x8007_0005);
        assert!(
            denied.starts_with("Windows says: ") && denied.ends_with(" (0x80070005)"),
            "{denied}"
        );
    }

    #[test]
    fn reads_the_certificates_of_this_user() {
        for certificate in list().unwrap() {
            assert_eq!(certificate.thumbprint.len(), 40);
        }
    }
}
