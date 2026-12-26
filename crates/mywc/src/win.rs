//! The few Windows functions that the standard library doesn't offer.

use std::ffi::{c_void, OsStr};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::MetadataExt;
use std::os::windows::io::AsRawHandle;
use std::path::Path;
use std::process::Child;
use std::time::Duration;

/// `ERROR_SYSTEM_INTEGRITY_POLICY_VIOLATION`: Smart App Control refused to start a file.
pub const ERROR_BLOCKED: i32 = 4551;

const SEM_FAILCRITICALERRORS: u32 = 0x0001;
const SEM_NOGPFAULTERRORBOX: u32 = 0x0002;
const HKEY_LOCAL_MACHINE: usize = 0x8000_0002;
const RRF_RT_REG_DWORD: u32 = 0x10;
const CP_UTF8: u32 = 65001;
const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
const JOB_EXTENDED_LIMITS: i32 = 9;
const JOB_SILENT_BREAKAWAY_OK: u32 = 0x1000;
const JOB_KILL_ON_CLOSE: u32 = 0x2000;

#[repr(C)]
#[derive(Default)]
struct ProcessMemoryCounters {
    size: u32,
    page_faults: u32,
    peak_working_set: usize,
    rest: [usize; 7],
}

/// `JOBOBJECT_EXTENDED_LIMIT_INFORMATION`; only the flags are used.
#[repr(C)]
#[derive(Default)]
struct JobLimits {
    times: [i64; 2],
    flags: u32,
    working_set: [usize; 2],
    active_processes: u32,
    affinity: usize,
    priority: [u32; 2],
    io: [u64; 6],
    memory: [usize; 4],
}

#[link(name = "kernel32")]
extern "system" {
    fn SetErrorMode(mode: u32) -> u32;
    fn GetErrorMode() -> u32;
    fn SetConsoleCtrlHandler(handler: extern "system" fn(u32) -> i32, add: i32) -> i32;
    fn GetConsoleOutputCP() -> u32;
    fn SetConsoleOutputCP(code_page: u32) -> i32;
    fn GetCurrentPackageFamilyName(len: *mut u32, name: *mut u16) -> i32;
    fn CreateJobObjectW(attributes: *const c_void, name: *const u16) -> *mut c_void;
    fn SetInformationJobObject(
        job: *mut c_void,
        class: i32,
        info: *const JobLimits,
        size: u32,
    ) -> i32;
    fn AssignProcessToJobObject(job: *mut c_void, process: *mut c_void) -> i32;
    fn K32GetProcessMemoryInfo(
        process: *mut c_void,
        counters: *mut ProcessMemoryCounters,
        size: u32,
    ) -> i32;
    fn GetProcessTimes(
        process: *mut c_void,
        creation: *mut u64,
        exit: *mut u64,
        kernel: *mut u64,
        user: *mut u64,
    ) -> i32;
}

#[link(name = "advapi32")]
extern "system" {
    fn RegGetValueW(
        key: usize,
        subkey: *const u16,
        value: *const u16,
        flags: u32,
        kind: *mut u32,
        data: *mut c_void,
        len: *mut u32,
    ) -> i32;
}

fn wide(s: &str) -> Vec<u16> {
    OsStr::new(s).encode_wide().chain([0]).collect()
}

/// Programs started from now on crash without a Windows dialog; `mywc run` explains the
/// crash itself.
pub fn no_error_dialogs() {
    // SAFETY: both functions only read and write this process's error mode.
    unsafe { SetErrorMode(GetErrorMode() | SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX) };
}

extern "system" fn ignore_ctrl_c(event: u32) -> i32 {
    i32::from(event <= 1) // CTRL_C_EVENT, CTRL_BREAK_EVENT
}

/// Leaves Ctrl+C to the program that is running, so mywc can still report how it ended.
/// Unlike "ignore Ctrl+C", a handler isn't passed on to the program.
pub fn leave_ctrl_c_to_program() {
    // SAFETY: the handler is a plain function that lives as long as the process.
    unsafe { SetConsoleCtrlHandler(ignore_ctrl_c, 1) };
}

/// The console's output code page, or 0 without a console.
pub fn console_code_page() -> u32 {
    // SAFETY: no arguments, no side effects.
    unsafe { GetConsoleOutputCP() }
}

/// The console shows UTF-8 text as long as this value lives. GCC prints UTF-8 (file names
/// and lines of source code), but a console starts with the old code page of its language.
pub struct Utf8Console {
    old: u32,
}

impl Utf8Console {
    pub fn new() -> Self {
        let old = match console_code_page() {
            CP_UTF8 => 0,
            other => other,
        };
        if old != 0 {
            // SAFETY: takes a number and only changes this console.
            unsafe { SetConsoleOutputCP(CP_UTF8) };
        }
        Utf8Console { old }
    }
}

impl Drop for Utf8Console {
    fn drop(&mut self) {
        if self.old != 0 {
            // SAFETY: as above.
            unsafe { SetConsoleOutputCP(self.old) };
        }
    }
}

/// Makes Windows end `child` when mywc itself is killed (an editor's Stop button, for
/// example), so that no program is left running unseen. Programs that `child` starts
/// itself are not affected.
pub fn end_with_us(child: &Child) {
    let limits =
        JobLimits { flags: JOB_KILL_ON_CLOSE | JOB_SILENT_BREAKAWAY_OK, ..JobLimits::default() };
    let size = std::mem::size_of::<JobLimits>() as u32;
    // SAFETY: `limits` has the size and layout that this information class needs, and
    // `child` keeps its handle open. The job handle stays open on purpose: Windows
    // closes it when mywc ends, which is what ends the child.
    unsafe {
        let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if !job.is_null() && SetInformationJobObject(job, JOB_EXTENDED_LIMITS, &limits, size) != 0 {
            AssignProcessToJobObject(job, child.as_raw_handle());
        }
    }
}

/// CPU time and peak memory (bytes) of a finished program.
pub fn usage(child: &Child) -> Option<(Duration, usize)> {
    let handle = child.as_raw_handle();
    let mut memory = ProcessMemoryCounters::default();
    let size = std::mem::size_of::<ProcessMemoryCounters>() as u32;
    memory.size = size;
    let (mut creation, mut exit, mut kernel, mut user) = (0, 0, 0, 0);
    // SAFETY: `child` keeps the process handle open, and every pointer is to a local
    // variable of the type that the function writes (FILETIME is 8 bytes).
    let ok = unsafe {
        K32GetProcessMemoryInfo(handle, &mut memory, size) != 0
            && GetProcessTimes(handle, &mut creation, &mut exit, &mut kernel, &mut user) != 0
    };
    ok.then(|| (Duration::from_nanos((kernel + user) * 100), memory.peak_working_set))
}

/// The name that Windows gives our package, if mywc was installed as one (Microsoft Store).
pub fn package_family() -> Option<String> {
    let mut name = [0u16; 65]; // the longest name has 64 letters
    let mut len = name.len() as u32;
    // SAFETY: `name` has room for `len` letters.
    let status = unsafe { GetCurrentPackageFamilyName(&mut len, name.as_mut_ptr()) };
    let letters = name.get(..(len as usize).checked_sub(1)?)?;
    (status == 0).then(|| String::from_utf16_lossy(letters))
}

/// Whether `path` only points to a program. That is how the commands of a package appear
/// on PATH.
pub fn is_alias(path: &Path) -> bool {
    std::fs::symlink_metadata(path)
        .is_ok_and(|m| m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0)
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum SmartAppControl {
    Off,
    On,
    Evaluation,
    Unknown,
}

/// Reads whether Smart App Control is on. Needs no admin rights and changes nothing.
pub fn smart_app_control() -> SmartAppControl {
    let subkey = wide(r"SYSTEM\CurrentControlSet\Control\CI\Policy");
    let value = wide("VerifiedAndReputablePolicyState");
    let mut data = 0u32;
    let mut len = 4u32;
    // SAFETY: the strings end with a zero, and `data` has the 4 bytes that `len` says.
    let status = unsafe {
        RegGetValueW(
            HKEY_LOCAL_MACHINE,
            subkey.as_ptr(),
            value.as_ptr(),
            RRF_RT_REG_DWORD,
            std::ptr::null_mut(),
            (&raw mut data).cast(),
            &mut len,
        )
    };
    match (status, data) {
        (0, 0) => SmartAppControl::Off,
        (0, 1) => SmartAppControl::On,
        (0, 2) => SmartAppControl::Evaluation,
        _ => SmartAppControl::Unknown,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn structures_have_the_size_that_windows_expects() {
        assert_eq!(std::mem::size_of::<JobLimits>(), 144);
        assert_eq!(std::mem::size_of::<ProcessMemoryCounters>(), 72);
    }
}
