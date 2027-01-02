//! The few Windows functions that the standard library doesn't offer.

use std::ffi::{c_void, OsStr, OsString};
use std::fs::{File, Metadata};
use std::io::{self, Read};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::fs::{MetadataExt, OpenOptionsExt};
use std::os::windows::io::{AsHandle, AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::{Path, PathBuf};
use std::process::{Child, Command};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use crate::start::{add_part, Ended, Output};

/// `ERROR_SYSTEM_INTEGRITY_POLICY_VIOLATION`: Smart App Control refused to start a file.
pub const ERROR_BLOCKED: i32 = 4551;

/// `ERROR_VIRUS_INFECTED` and `ERROR_VIRUS_DELETED`: a virus scanner refused to start a file.
pub const ERRORS_OF_SCANNER: [i32; 2] = [225, 226];

/// `ERROR_SHARING_VIOLATION`: another program uses a file, or the file is a program that runs.
pub const ERROR_IN_USE: i32 = 32;

const SEM_FAILCRITICALERRORS: u32 = 0x0001;
const SEM_NOGPFAULTERRORBOX: u32 = 0x0002;
const HKEY_LOCAL_MACHINE: usize = 0x8000_0002;
const RRF_RT_REG_DWORD: u32 = 0x10;
const CP_UTF8: u32 = 65001;
const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
const FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS: u32 = 0x0040_0000;
const FILE_FLAG_BACKUP_SEMANTICS: u32 = 0x0200_0000; // needed to open a folder
const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000; // the link, not what it leads to
const FSCTL_QUERY_PERSISTENT_VOLUME_STATE: u32 = 0x9_023C;
const FSCTL_SET_REPARSE_POINT: u32 = 0x9_00A4;
const IO_REPARSE_TAG_MOUNT_POINT: u32 = 0xA000_0003;
const DEV_VOLUME: u32 = 0x2000;
const TRUSTED_VOLUME: u32 = 0x4000;
const JOB_EXTENDED_LIMITS: i32 = 9;
const JOB_SILENT_BREAKAWAY_OK: u32 = 0x1000;
const JOB_KILL_ON_CLOSE: u32 = 0x2000;
const CREATE_NO_WINDOW: u32 = 0x0800_0000;
const CREATE_UNICODE_ENVIRONMENT: u32 = 0x0400;
const EXTENDED_STARTUPINFO_PRESENT: u32 = 0x0008_0000;
const STARTF_USESTDHANDLES: u32 = 0x0100;
const HANDLE_FLAG_INHERIT: u32 = 1;
const INFINITE: u32 = u32::MAX;
const FILE_BASIC_INFO: i32 = 0;
const PROC_THREAD_ATTRIBUTE_DESKTOP_APP_POLICY: usize = 0x2_0012;
const PROCESS_CREATION_DESKTOP_APP_BREAKAWAY_DISABLE_PROCESS_TREE: u32 = 2;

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

/// `FILE_FS_PERSISTENT_VOLUME_INFORMATION`
#[repr(C)]
#[derive(Default)]
struct VolumeState {
    flags: u32,
    mask: u32,
    version: u32,
    reserved: u32,
}

/// `STARTUPINFOW`
#[repr(C)]
#[derive(Default)]
struct StartupInfo {
    size: u32,
    texts: [usize; 3],
    window: [u32; 7],
    flags: u32,
    more: [usize; 2],
    /// Input, output, messages.
    streams: [usize; 3],
}

/// `STARTUPINFOEXW`
#[repr(C)]
struct StartupInfoEx {
    basic: StartupInfo,
    attributes: *mut c_void,
}

/// `PROCESS_INFORMATION`
#[repr(C)]
struct ProcessInfo {
    process: *mut c_void,
    thread: *mut c_void,
    ids: [u32; 2],
}

#[link(name = "kernel32")]
extern "system" {
    fn CreateMutexW(attributes: *const c_void, owned: i32, name: *const u16) -> *mut c_void;
    fn CloseHandle(handle: *mut c_void) -> i32;
    fn CreateProcessW(
        program: *const u16,
        command_line: *mut u16,
        process_attributes: *const c_void,
        thread_attributes: *const c_void,
        inherit_handles: i32,
        flags: u32,
        environment: *const c_void,
        folder: *const u16,
        startup: *const StartupInfo,
        process: *mut ProcessInfo,
    ) -> i32;
    fn InitializeProcThreadAttributeList(
        list: *mut c_void,
        count: u32,
        flags: u32,
        size: *mut usize,
    ) -> i32;
    fn UpdateProcThreadAttribute(
        list: *mut c_void,
        flags: u32,
        attribute: usize,
        value: *const c_void,
        size: usize,
        old_value: *mut c_void,
        old_size: *mut usize,
    ) -> i32;
    fn DeleteProcThreadAttributeList(list: *mut c_void);
    fn SetHandleInformation(handle: *mut c_void, mask: u32, flags: u32) -> i32;
    fn WaitForSingleObject(handle: *mut c_void, milliseconds: u32) -> u32;
    fn GetExitCodeProcess(process: *mut c_void, code: *mut u32) -> i32;
    fn GetConsoleProcessList(list: *mut u32, len: u32) -> u32;
    fn DeviceIoControl(
        device: *mut c_void,
        code: u32,
        input: *const c_void,
        input_size: u32,
        output: *mut c_void,
        output_size: u32,
        returned: *mut u32,
        overlapped: *mut c_void,
    ) -> i32;
    fn SetErrorMode(mode: u32) -> u32;
    fn GetFileInformationByHandleEx(
        file: *mut c_void,
        class: i32,
        info: *mut c_void,
        size: u32,
    ) -> i32;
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

/// Ctrl+C ends mywc again, for a question that waits for an answer.
pub fn take_ctrl_c_back() {
    // SAFETY: as above. If the handler isn't there, nothing happens.
    unsafe { SetConsoleCtrlHandler(ignore_ctrl_c, 0) };
}

static CTRL_C: AtomicBool = AtomicBool::new(false);

extern "system" fn note_ctrl_c(event: u32) -> i32 {
    let ours = event <= 1;
    CTRL_C.fetch_or(ours, Ordering::Relaxed);
    i32::from(ours)
}

/// From now on, `ctrl_c_pressed` tells about Ctrl+C. The program that runs gets it too.
pub fn watch_ctrl_c() {
    // SAFETY: the handler is a plain function that lives as long as the process, and it only
    // sets a flag.
    unsafe { SetConsoleCtrlHandler(note_ctrl_c, 1) };
}

pub fn ctrl_c_pressed() -> bool {
    CTRL_C.load(Ordering::Relaxed)
}

/// The console's output code page, or 0 without a console.
pub fn console_code_page() -> u32 {
    // SAFETY: no arguments, no side effects.
    unsafe { GetConsoleOutputCP() }
}

/// Whether nobody else uses this console, so that its window closes together with mywc. A
/// shell that starts mywc is always there too.
pub fn alone_in_console() -> bool {
    let mut list = [0u32; 2];
    // SAFETY: `list` has room for the 2 numbers that the call names.
    unsafe { GetConsoleProcessList(list.as_mut_ptr(), 2) == 1 }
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
pub fn end_with_us(child: &impl AsRawHandle) {
    // The job handle stays open on purpose: Windows closes it when mywc ends, which is what
    // ends the child.
    new_job(child, JOB_KILL_ON_CLOSE | JOB_SILENT_BREAKAWAY_OK);
}

/// Puts `child` into a new job, which ends its programs when its handle is closed.
fn new_job(child: &impl AsRawHandle, flags: u32) -> *mut c_void {
    let limits = JobLimits { flags, ..JobLimits::default() };
    let size = std::mem::size_of::<JobLimits>() as u32;
    // SAFETY: `limits` has the size and layout that this information class needs, and
    // `child` keeps its handle open.
    unsafe {
        let job = CreateJobObjectW(std::ptr::null(), std::ptr::null());
        if !job.is_null() && SetInformationJobObject(job, JOB_EXTENDED_LIMITS, &limits, size) != 0 {
            AssignProcessToJobObject(job, child.as_raw_handle());
        }
        job
    }
}

/// A program and everything that it starts. All of it ends with this value, or with mywc.
pub struct Group(*mut c_void);

impl Group {
    pub fn new(child: &Child) -> Group {
        Group(new_job(child, JOB_KILL_ON_CLOSE))
    }
}

impl Drop for Group {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: the handle is ours and gets closed only here.
            unsafe { CloseHandle(self.0) };
        }
    }
}

/// The installer waits until no mywc is running. It looks for this name (`AppMutex` in
/// packaging/setup/setup.iss).
pub fn tell_installer_that_we_run() {
    let name = wide("My_W_Compilers_Running");
    // SAFETY: the name ends with a zero. The handle stays open on purpose: Windows closes it
    // when mywc ends.
    unsafe { CreateMutexW(std::ptr::null(), 0, name.as_ptr()) };
}

/// A program that is part of Windows.
pub fn system_program(name: &str) -> PathBuf {
    let windows = std::env::var_os("SystemRoot").unwrap_or_else(|| r"C:\Windows".into());
    PathBuf::from(windows).join("System32").join(name)
}

/// Starts a program that goes on without mywc. It gets none of our handles: a script that
/// reads mywc's output would otherwise wait for this program too. If it is a console
/// program, nobody sees its window.
pub fn start_apart(program: &Path, args: &[OsString]) -> io::Result<()> {
    let mut line = OsString::new();
    for part in [program.as_os_str()].into_iter().chain(args.iter().map(OsString::as_os_str)) {
        // No part has quotation marks in it or ends with a backslash.
        line.push("\"");
        line.push(part);
        line.push("\" ");
    }
    let program: Vec<u16> = program.as_os_str().encode_wide().chain([0]).collect();
    let mut line: Vec<u16> = line.encode_wide().chain([0]).collect();
    let size = std::mem::size_of::<StartupInfo>() as u32;
    let startup = StartupInfo { size, ..StartupInfo::default() };
    let mut started =
        ProcessInfo { process: std::ptr::null_mut(), thread: std::ptr::null_mut(), ids: [0; 2] };
    // SAFETY: the texts end with a zero, `line` may be changed, `startup` has the size that it
    // names, and `started` has room for the answer. Both handles are closed exactly once.
    unsafe {
        let ok = CreateProcessW(
            program.as_ptr(),
            line.as_mut_ptr(),
            std::ptr::null(),
            std::ptr::null(),
            0,
            CREATE_NO_WINDOW,
            std::ptr::null(),
            std::ptr::null(),
            &startup,
            &mut started,
        );
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        CloseHandle(started.thread);
        CloseHandle(started.process);
    }
    Ok(())
}

/// The names and values that a command's program gets, as one block. Windows doesn't tell big
/// and small letters in names apart, and wants the names sorted.
fn environment(command: &Command) -> Vec<u16> {
    let mut all: Vec<(OsString, OsString)> = std::env::vars_os().collect();
    for (name, value) in command.get_envs() {
        all.retain(|(other, _)| !other.eq_ignore_ascii_case(name));
        all.extend(value.map(|value| (name.to_owned(), value.to_owned())));
    }
    all.sort_by_key(|(name, _)| name.to_ascii_uppercase());
    let mut block = Vec::new();
    for (name, value) in all {
        block.extend(name.encode_wide().chain([u16::from(b'=')]).chain(value.encode_wide()));
        block.push(0);
    }
    // The end is an empty text. A block without names needs a second zero.
    block.extend([0, 0]);
    block
}

/// The file of a command's program. One without a folder is on the PATH that the command gets, and
/// one without a dot ends with .exe, as the standard library does it too.
fn find_program(command: &Command) -> PathBuf {
    let program = Path::new(command.get_program());
    let path = command.get_envs().find(|(name, _)| name.eq_ignore_ascii_case("PATH"));
    let folders = path.and_then(|(_, value)| value).filter(|_| program.components().count() == 1);
    let file =
        if program.extension().is_some() { program.into() } else { program.with_extension("exe") };
    folders
        .into_iter()
        .flat_map(std::env::split_paths)
        .map(|folder| folder.join(&file))
        .find(|file| file.is_file())
        .unwrap_or_else(|| program.into())
}

/// Runs a tool until it ends. It and everything that it starts is a part of our package, so that
/// it can start gcc. The standard library can't do that yet (rust-lang/rust#114854).
pub fn run_in_package(command: &Command, input: bool, output: Output) -> io::Result<Ended> {
    let nothing = || File::options().read(true).write(true).open("NUL").map(OwnedHandle::from);
    let (mut caught_output, mut caught_messages) = (None, None);
    let catch = |caught: &mut Option<io::PipeReader>| {
        let (read, write) = io::pipe()?;
        *caught = Some(read);
        io::Result::Ok(OwnedHandle::from(write))
    };
    let streams = [
        if input { io::stdin().as_handle().try_clone_to_owned() } else { nothing() }?,
        match output {
            Output::Shown => io::stdout().as_handle().try_clone_to_owned(),
            Output::AsMessages => io::stderr().as_handle().try_clone_to_owned(),
            Output::Hidden => nothing(),
            Output::Caught => catch(&mut caught_output),
        }?,
        match output {
            Output::Caught => catch(&mut caught_messages),
            _ => io::stderr().as_handle().try_clone_to_owned(),
        }?,
    ];

    let mut line = Vec::new();
    for part in [command.get_program()].into_iter().chain(command.get_args()) {
        add_part(&mut line, &part.encode_wide().collect::<Vec<u16>>());
    }
    line.push(0);
    let text = |text: &OsStr| text.encode_wide().chain([0]).collect::<Vec<u16>>();
    let program = text(find_program(command).as_os_str());
    let folder = command.get_current_dir().map(|folder| text(folder.as_os_str()));
    let environment = environment(command);

    let policy = PROCESS_CREATION_DESKTOP_APP_BREAKAWAY_DISABLE_PROCESS_TREE;
    let mut size = 0;
    // SAFETY: without a list, this only says how large a list for one attribute is.
    unsafe { InitializeProcThreadAttributeList(std::ptr::null_mut(), 1, 0, &mut size) };
    let mut list = vec![0usize; size.div_ceil(std::mem::size_of::<usize>())];
    let attributes: *mut c_void = list.as_mut_ptr().cast();
    let mut startup = StartupInfoEx {
        basic: StartupInfo {
            size: std::mem::size_of::<StartupInfoEx>() as u32,
            flags: STARTF_USESTDHANDLES,
            streams: streams.each_ref().map(|stream| stream.as_raw_handle() as usize),
            ..StartupInfo::default()
        },
        attributes,
    };
    let mut started =
        ProcessInfo { process: std::ptr::null_mut(), thread: std::ptr::null_mut(), ids: [0; 2] };
    // SAFETY: `list` has the size that Windows named, and `policy` lives as long as the list. The
    // texts end with a zero, `environment` with two, and `line` may be changed. `startup` has the
    // size that it names, `streams` keeps its handles open, and `started` has room for the answer.
    // The thread's handle is closed once, and the process's handle gets an owner.
    let process = unsafe {
        if InitializeProcThreadAttributeList(attributes, 1, 0, &mut size) == 0 {
            return Err(io::Error::last_os_error());
        }
        let mut ok = UpdateProcThreadAttribute(
            attributes,
            0,
            PROC_THREAD_ATTRIBUTE_DESKTOP_APP_POLICY,
            (&raw const policy).cast(),
            std::mem::size_of_val(&policy),
            std::ptr::null_mut(),
            std::ptr::null_mut(),
        );
        if ok != 0 {
            for stream in &streams {
                // A program without a console has no streams to pass on.
                SetHandleInformation(
                    stream.as_raw_handle(),
                    HANDLE_FLAG_INHERIT,
                    HANDLE_FLAG_INHERIT,
                );
            }
            ok = CreateProcessW(
                program.as_ptr(),
                line.as_mut_ptr(),
                std::ptr::null(),
                std::ptr::null(),
                1,
                CREATE_UNICODE_ENVIRONMENT | EXTENDED_STARTUPINFO_PRESENT,
                environment.as_ptr().cast(),
                folder.as_ref().map_or(std::ptr::null(), |folder| folder.as_ptr()),
                (&raw mut startup).cast(),
                &mut started,
            );
        }
        let error = io::Error::last_os_error();
        DeleteProcThreadAttributeList(attributes);
        if ok == 0 {
            return Err(error);
        }
        CloseHandle(started.thread);
        OwnedHandle::from_raw_handle(started.process)
    };
    end_with_us(&process);
    // Otherwise, reading what the tool writes would never end.
    drop(streams);

    let read = |caught: Option<io::PipeReader>| {
        let mut bytes = Vec::new();
        caught.map_or(Ok(0), |mut pipe| pipe.read_to_end(&mut bytes)).map(|_| bytes)
    };
    // Both at once: a tool waits when nobody reads one of them.
    let (output, messages) = std::thread::scope(|scope| {
        let messages = scope.spawn(|| read(caught_messages));
        (read(caught_output), messages.join().expect("reading doesn't panic"))
    });
    let mut code = 1;
    // SAFETY: `process` keeps the handle open, and `code` has room for the answer.
    let ok = unsafe {
        WaitForSingleObject(process.as_raw_handle(), INFINITE) == 0
            && GetExitCodeProcess(process.as_raw_handle(), &mut code) != 0
    };
    if !ok {
        return Err(io::Error::last_os_error());
    }
    Ok(Ended { code: code as i32, output: output?, messages: messages? })
}

/// Makes a folder that leads to another one. This kind of link, a junction, needs no special
/// rights, and the standard library can't make it yet (rust-lang/rust#121709).
pub fn link_folder(link: &Path, target: &Path) -> io::Result<()> {
    let shown: Vec<u16> = target.as_os_str().encode_wide().collect();
    let real: Vec<u16> = r"\??\".encode_utf16().chain(shown.iter().copied()).collect();
    let size = |letters: usize| u16::try_from(letters * 2).map_err(io::Error::other);
    let (real_size, shown_size) = (size(real.len())?, size(shown.len())?);
    // REPARSE_DATA_BUFFER: the kind, how much follows after the next number, and where the two
    // texts are. Both end with a zero, which their sizes don't count.
    let mut data =
        vec![IO_REPARSE_TAG_MOUNT_POINT as u16, (IO_REPARSE_TAG_MOUNT_POINT >> 16) as u16];
    data.extend([size(4 + real.len() + 1 + shown.len() + 1)?, 0]);
    data.extend([0, real_size, real_size + 2, shown_size]);
    data.extend(real.into_iter().chain([0]).chain(shown).chain([0]));

    std::fs::create_dir(link)?;
    let made = std::fs::OpenOptions::new()
        .write(true)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT)
        .open(link)
        .and_then(|folder| {
            let mut returned = 0;
            // SAFETY: `folder` stays open, and `data` has the size that the call names.
            let ok = unsafe {
                DeviceIoControl(
                    folder.as_raw_handle(),
                    FSCTL_SET_REPARSE_POINT,
                    data.as_ptr().cast(),
                    (data.len() * 2) as u32,
                    std::ptr::null_mut(),
                    0,
                    &mut returned,
                    std::ptr::null_mut(),
                )
            };
            if ok == 0 {
                Err(io::Error::last_os_error())
            } else {
                Ok(())
            }
        });
    if made.is_err() {
        let _ = std::fs::remove_dir(link);
    }
    made
}

/// Marks a file as coming from the internet, as browsers do, so that Windows treats it like
/// every other download.
pub fn mark_as_download(file: &Path, page: &str) {
    let mut mark = file.as_os_str().to_owned();
    mark.push(":Zone.Identifier");
    // Drives without NTFS can't store it.
    let _ = std::fs::write(mark, format!("[ZoneTransfer]\r\nZoneId=3\r\nHostUrl={page}\r\n"));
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

/// A file's metadata and the time of its last change of any kind. Programs that put the usual
/// time back after writing a file, such as `touch -r` or a tool that unpacks files, leave this
/// one alone. 0 if the drive has none.
pub fn last_change(path: &Path) -> io::Result<(Metadata, i64)> {
    // Asks for no right to read, as `std::fs::metadata` does.
    let file =
        File::options().access_mode(0).custom_flags(FILE_FLAG_BACKUP_SEMANTICS).open(path)?;
    // `FILE_BASIC_INFO`: four times and the attributes. The fourth one is the last change.
    let mut info = [0i64; 5];
    let size = std::mem::size_of_val(&info) as u32;
    // SAFETY: `info` has room for `size` bytes, and `file` stays open.
    let ok = unsafe {
        GetFileInformationByHandleEx(
            file.as_raw_handle(),
            FILE_BASIC_INFO,
            info.as_mut_ptr().cast(),
            size,
        )
    };
    Ok((file.metadata()?, if ok != 0 { info[3] } else { 0 }))
}

/// Whether `path` only points to a program. That is how the commands of a package appear
/// on PATH.
pub fn is_alias(path: &Path) -> bool {
    std::fs::symlink_metadata(path)
        .is_ok_and(|m| m.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0)
}

/// Whether a file is only in the cloud, as in OneDrive with "Files On-Demand". Windows fetches it
/// as soon as somebody reads it.
pub fn is_online_only(file: &Path) -> bool {
    std::fs::metadata(file)
        .is_ok_and(|m| m.file_attributes() & FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS != 0)
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum SmartAppControl {
    Off,
    On,
    Evaluation,
    Unknown,
}

/// A number below `HKEY_LOCAL_MACHINE`. Needs no admin rights and changes nothing.
fn registry_number(subkey: &str, value: &str) -> Option<u32> {
    let (subkey, value) = (wide(subkey), wide(value));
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
    (status == 0).then_some(data)
}

pub fn smart_app_control() -> SmartAppControl {
    let policy = r"SYSTEM\CurrentControlSet\Control\CI\Policy";
    match registry_number(policy, "VerifiedAndReputablePolicyState") {
        Some(0) => SmartAppControl::Off,
        Some(1) => SmartAppControl::On,
        Some(2) => SmartAppControl::Evaluation,
        _ => SmartAppControl::Unknown,
    }
}

/// Whether programs that are made for it can use paths with more than 259 characters.
pub fn long_paths_are_on() -> bool {
    let files = r"SYSTEM\CurrentControlSet\Control\FileSystem";
    registry_number(files, "LongPathsEnabled") == Some(1)
}

/// Whether Microsoft Defender checks files as they are written. False if that isn't certain.
pub fn defender_checks_files() -> bool {
    let defender = r"SOFTWARE\Microsoft\Windows Defender";
    let live = r"SOFTWARE\Microsoft\Windows Defender\Real-Time Protection";
    registry_number(defender, "IsServiceRunning") == Some(1)
        && registry_number(defender, "DisableAntiVirus") != Some(1)
        && registry_number(live, "DisableRealtimeMonitoring") != Some(1)
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum DevDrive {
    No,
    Trusted,
    Untrusted,
}

/// Whether a folder is on a Dev Drive. Other drives don't know the question and refuse it.
pub fn dev_drive(folder: &Path) -> DevDrive {
    let handle = std::fs::OpenOptions::new()
        .access_mode(0)
        .custom_flags(FILE_FLAG_BACKUP_SEMANTICS)
        .open(folder);
    let Ok(handle) = handle else { return DevDrive::No };
    let question =
        VolumeState { mask: DEV_VOLUME | TRUSTED_VOLUME, version: 1, ..VolumeState::default() };
    let mut answer = VolumeState::default();
    let size = std::mem::size_of::<VolumeState>() as u32;
    let mut returned = 0;
    // SAFETY: `handle` stays open, and both structures have the size that the call names.
    let ok = unsafe {
        DeviceIoControl(
            handle.as_raw_handle(),
            FSCTL_QUERY_PERSISTENT_VOLUME_STATE,
            (&raw const question).cast(),
            size,
            (&raw mut answer).cast(),
            size,
            &mut returned,
            std::ptr::null_mut(),
        )
    };
    match (ok != 0, answer.flags & DEV_VOLUME != 0, answer.flags & TRUSTED_VOLUME != 0) {
        (true, true, true) => DevDrive::Trusted,
        (true, true, false) => DevDrive::Untrusted,
        _ => DevDrive::No,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_program_is_on_the_path_of_its_command() {
        let folder = std::env::temp_dir().join(format!("mywc-test-find-{}", std::process::id()));
        let tool = folder.join("a b").join("c++filt.exe");
        std::fs::create_dir_all(folder.join("a b")).unwrap();
        let linker = folder.join("ld.bfd.exe");
        std::fs::write(&tool, "").unwrap();
        std::fs::write(&linker, "").unwrap();
        let path = std::env::join_paths([&folder, &folder.join("a b")]).unwrap();
        let found = |name: &str| find_program(Command::new(name).env("Path", &path));
        assert_eq!(found("c++filt"), tool);
        assert_eq!(found("ld.bfd.exe"), linker);
        assert_eq!(found("other"), Path::new("other"));
        assert_eq!(found(r"x\c++filt"), Path::new(r"x\c++filt"));
        assert_eq!(find_program(&Command::new("c++filt")), Path::new("c++filt"));
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn structures_have_the_size_that_windows_expects() {
        assert_eq!(std::mem::size_of::<JobLimits>(), 144);
        assert_eq!(std::mem::size_of::<ProcessMemoryCounters>(), 72);
        assert_eq!(std::mem::size_of::<VolumeState>(), 16);
        assert_eq!(std::mem::size_of::<StartupInfo>(), 104);
        assert_eq!(std::mem::offset_of!(StartupInfo, flags), 60);
        assert_eq!(std::mem::offset_of!(StartupInfo, streams), 80);
        assert_eq!(std::mem::size_of::<StartupInfoEx>(), 112);
        assert_eq!(std::mem::size_of::<ProcessInfo>(), 24);
    }
}
