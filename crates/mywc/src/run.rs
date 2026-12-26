//! `mywc run`: builds a program into the cache if needed, and runs it.

use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Instant, SystemTime};

use crate::args::{self, Language, Own, Result};
use crate::cache::{self, Hash, Program};
use crate::toolchain::Toolchain;
use crate::{explain, pe, sign, win};

/// Exit code when Windows refuses to start the program; shells use it the same way.
const CANT_START: i32 = 126;

/// Files that remember which explanations were shown already.
const SAC_EXPLAINED: &str = "smart-app-control-explained";
const FIREWALL_EXPLAINED: &str = "firewall-explained";

/// Variables that change what GCC does.
pub const GCC_VARIABLES: &[&str] = &[
    "GCC_EXEC_PREFIX",
    "COMPILER_PATH",
    "LIBRARY_PATH",
    "CPATH",
    "C_INCLUDE_PATH",
    "CPLUS_INCLUDE_PATH",
];

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
enum Profile {
    Default,
    Debug,
    Fast,
}

impl Profile {
    fn options(self) -> &'static [&'static str] {
        match self {
            Profile::Default => &["-Wall", "-Wextra", "-g", "-O2"],
            Profile::Debug => &["-Wall", "-Wextra", "-g", "-O0", "-D_GLIBCXX_ASSERTIONS"],
            Profile::Fast => &["-Wall", "-Wextra", "-O3"],
        }
    }
}

/// A command line of `run`, taken apart.
#[derive(Debug)]
struct Request {
    profile: Profile,
    time: bool,
    own: Own,
    /// What goes to gcc: source files, libraries and gcc options.
    build: Vec<OsString>,
    /// What goes to the program: everything after `--`.
    program: Vec<OsString>,
}

impl Request {
    fn parse(mut args: Vec<OsString>) -> Result<Request> {
        let program = match args.iter().position(|a| a == "--") {
            Some(at) => {
                let program = args.split_off(at + 1);
                args.pop();
                program
            }
            None => Vec::new(),
        };
        let (own, args) = Own::take(args)?;
        if own.timestamp.is_some() {
            return Err(
                "--mywc-timestamp is for programs that you share, so run doesn't take it. \
                        Build without run: mywc main.c -o main"
                    .into(),
            );
        }
        let mut request =
            Request { profile: Profile::Default, time: false, own, build: Vec::new(), program };
        for arg in args {
            match arg.to_str() {
                Some("--debug") => request.profile = Profile::Debug,
                Some("--fast") => request.profile = Profile::Fast,
                Some("--time") => request.time = true,
                _ => request.build.push(arg),
            }
        }
        Ok(request)
    }
}

/// Options that make no sense for a program that is built into the cache and started.
fn refuse(args: &[OsString]) -> Result<()> {
    for arg in args {
        let arg = arg.to_string_lossy();
        if arg.starts_with("-o") || arg.starts_with("--output") {
            return Err("run keeps the program in its own cache, so it takes no -o. To get an \
                        exe of your own, build without run: mywc main.c -o main"
                .into());
        }
        let other = matches!(
            &*arg,
            "-c" | "-S" | "-E" | "-r" | "-shared" | "--shared" | "-mdll" | "-fsyntax-only"
        );
        if other || arg.starts_with("-M") || arg.starts_with("-dump") {
            return Err(format!("{arg} doesn't build a program, so run can't use it"));
        }
    }
    Ok(())
}

/// cmd and PowerShell leave `*.c` to the program, unlike the shells on Linux.
fn expand_wildcards(args: Vec<OsString>) -> Result<Vec<OsString>> {
    let inputs = args::input_positions(&args);
    let mut out = Vec::with_capacity(args.len());
    for (i, arg) in args.into_iter().enumerate() {
        let text = arg.to_string_lossy().into_owned();
        if !inputs.contains(&i) || !text.contains(['*', '?']) {
            out.push(arg);
            continue;
        }
        let split = text.rfind(['/', '\\']).map_or(0, |at| at + 1);
        let (folder, pattern) = text.split_at(split);
        let pattern: Vec<char> = pattern.to_lowercase().chars().collect();
        let mut names: Vec<String> =
            std::fs::read_dir(if folder.is_empty() { "." } else { folder })
                .into_iter()
                .flatten()
                .flatten()
                .filter_map(|e| e.file_name().into_string().ok())
                .filter(|n| matches(&pattern, &n.to_lowercase().chars().collect::<Vec<_>>()))
                .collect();
        if names.is_empty() {
            return Err(format!("no file matches {text}"));
        }
        names.sort();
        // Without a folder, a name that starts with "-" would look like an option.
        let folder = if folder.is_empty() { "./" } else { folder };
        out.extend(names.into_iter().map(|name| format!("{folder}{name}").into()));
    }
    Ok(out)
}

/// Whether `name` fits a pattern with `*` and `?`.
fn matches(pattern: &[char], name: &[char]) -> bool {
    match (pattern.first(), name.first()) {
        (None, None) => true,
        (Some('*'), _) => {
            matches(&pattern[1..], name) || (!name.is_empty() && matches(pattern, &name[1..]))
        }
        (Some('?'), Some(_)) => matches(&pattern[1..], &name[1..]),
        (Some(p), Some(n)) if p == n => matches(&pattern[1..], &name[1..]),
        _ => false,
    }
}

/// The files that the first rule of a gcc dependency file (`-MD`) names, the source file
/// first.
fn dependencies(text: &str) -> Vec<String> {
    let mut files = Vec::new();
    let mut word = String::new();
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '\\' => {
                let mut count = 1;
                while chars.next_if_eq(&'\\').is_some() {
                    count += 1;
                }
                match chars.peek() {
                    // The end of a line in the middle of the rule.
                    Some('\n' | '\r') if count == 1 => {
                        chars.next_if_eq(&'\r');
                        chars.next();
                        files.extend((!word.is_empty()).then(|| std::mem::take(&mut word)));
                    }
                    // Backslashes before a space are doubled, and one more escapes it.
                    Some(' ' | '#') => {
                        word.extend(std::iter::repeat_n('\\', count / 2));
                        if count % 2 == 1 {
                            word.extend(chars.next());
                        }
                    }
                    _ => word.extend(std::iter::repeat_n('\\', count)),
                }
            }
            '$' => {
                chars.next_if_eq(&'$');
                word.push('$');
            }
            '\n' => break,
            c if c.is_whitespace() => {
                files.extend((!word.is_empty()).then(|| std::mem::take(&mut word)));
            }
            c => word.push(c),
        }
    }
    files.extend((!word.is_empty()).then_some(word));
    // Everything up to the word with the colon is the name of the object file.
    match files.iter().position(|f| f.ends_with(':')) {
        Some(at) => files.split_off(at + 1),
        None => Vec::new(),
    }
}

/// For comparing paths as text.
fn normal(path: &str) -> String {
    path.replace('\\', "/").to_lowercase()
}

/// Inputs that go straight to the linker or assembler, without included files.
fn has_no_includes(input: &OsStr) -> bool {
    let extension = Path::new(input).extension().and_then(OsStr::to_str).unwrap_or("");
    ["o", "obj", "a", "lib", "dll", "def", "res", "s", "ld", "x"].contains(&extension)
}

/// Every file that the finished build read, apart from the toolchain's own. Nothing if
/// that isn't certain for one of the source files.
fn files_read(folder: &Path, inputs: &[OsString], toolchain: &Path) -> Option<Vec<PathBuf>> {
    let real = std::fs::canonicalize(toolchain).map(crate::toolchain::plain).ok()?;
    let own = [toolchain, &real].map(|p| normal(&p.to_string_lossy()) + "/");
    let mut sources = Vec::new();
    let mut files = Vec::new();
    for entry in std::fs::read_dir(folder).ok()?.flatten() {
        if entry.path().extension() != Some(OsStr::new("d")) {
            continue;
        }
        let found = dependencies(&std::fs::read_to_string(entry.path()).ok()?);
        sources.push(normal(found.first()?));
        files.extend(found.into_iter().filter(|f| !own.iter().any(|o| normal(f).starts_with(o))));
    }
    // Two sources with the same name (a/util.c, b/util.c) share one dependency file.
    let complete = inputs
        .iter()
        .filter(|i| !has_no_includes(i))
        .all(|i| sources.contains(&normal(&i.to_string_lossy())));
    files.sort();
    files.dedup();
    complete.then(|| files.into_iter().map(PathBuf::from).collect())
}

/// Files that the command line itself names: inputs, @files, linker scripts and so on,
/// also inside options such as `-Wl,--version-script=x`. And the libraries that `-l` can
/// find in the user's own folders: the ones that are there, and the ones that aren't,
/// because a new one would change the result.
fn files_named(args: &[OsString]) -> (Vec<PathBuf>, Vec<PathBuf>) {
    let mut there = Vec::new();
    let mut absent = Vec::new();
    let mut folders = Vec::new();
    let mut libraries = Vec::new();
    let mut previous = "";
    let texts: Vec<_> = args.iter().map(|a| a.to_string_lossy()).collect();
    for text in &texts {
        let parts = text.split([',', '=']).chain([&**text, text.trim_start_matches('@')]);
        there.extend(parts.map(PathBuf::from).filter(|p| p.is_file()));
        for (option, list) in [("-L", &mut folders), ("-l", &mut libraries)] {
            if previous == option {
                list.push(text.to_string());
            } else if let Some(value) = text.strip_prefix(option).filter(|v| !v.is_empty()) {
                list.push(value.to_string());
            }
        }
        previous = text;
    }
    if let Ok(more) = std::env::var("LIBRARY_PATH") {
        folders.extend(more.split(';').filter(|f| !f.is_empty()).map(String::from));
    }
    for folder in folders {
        for library in &libraries {
            let names = match library.strip_prefix(':') {
                Some(exact) => vec![exact.to_string()],
                None => {
                    ["lib%.dll.a", "%.dll.a", "lib%.a", "%.lib", "lib%.lib", "lib%.dll", "%.dll"]
                        .map(|n| n.replace('%', library))
                        .into()
                }
            };
            for path in names.iter().map(|n| Path::new(&folder).join(n)) {
                if path.is_file() {
                    there.push(path)
                } else {
                    absent.push(path)
                }
            }
        }
    }
    there.sort();
    there.dedup();
    (there, absent)
}

/// Stands for everything that decides the result, apart from the contents of the files:
/// this mywc, the toolchain, the folder, the variables and the command line.
fn build_key(
    toolchain: &Toolchain,
    compiler: &Path,
    args: &[OsString],
    seen: &[OsString],
    certificate: &str,
) -> String {
    let mut key = Hash::new();
    key.add(env!("CARGO_PKG_VERSION").as_bytes());
    let mut parts = vec![compiler.to_path_buf()];
    for folder in [toolchain.link.dir.clone(), toolchain.link.dir.join("utf8")] {
        parts.extend(std::fs::read_dir(folder).into_iter().flatten().flatten().map(|e| e.path()));
    }
    parts.sort();
    for part in parts {
        key.add(part.as_os_str().as_encoded_bytes());
        if let Ok(meta) = std::fs::metadata(&part) {
            key.add(format!("{} {:?}", meta.len(), meta.modified().ok()).as_bytes());
        }
    }
    if let Ok(folder) = std::env::current_dir() {
        key.add(folder.as_os_str().as_encoded_bytes());
    }
    for name in GCC_VARIABLES {
        key.add(std::env::var_os(name).unwrap_or_default().as_encoded_bytes());
    }
    for arg in args.iter().chain([&"--".into()]).chain(seen) {
        key.add(arg.as_encoded_bytes());
    }
    key.add(certificate.as_bytes());
    key.hex()
}

pub fn run(command: Language, args: Vec<OsString>) -> Result<i32> {
    let mut request = Request::parse(args)?;
    request.build = expand_wildcards(request.build)?;
    let seen = args::expand_files(&request.build);
    refuse(&seen)?;
    let inputs: Vec<OsString> =
        args::input_positions(&seen).into_iter().map(|i| seen[i].clone()).collect();
    if inputs.is_empty() {
        return Err("run needs a source file, for example: mywc run main.c".into());
    }
    if let Some(missing) = inputs.iter().find(|i| !Path::new(i).is_file()) {
        return Err(format!(
            "there is no file {}. Arguments for the program go after --, for example: \
             mywc run main.c -- one two",
            missing.to_string_lossy()
        ));
    }

    let toolchain = Toolchain::find()?;
    let root = cache::root()?;
    if win::smart_app_control() == win::SmartAppControl::On
        && cache::first_time(root.parent().unwrap_or(&root), SAC_EXPLAINED)
    {
        eprintln!("mywc: {}\n", explain::SMART_APP_CONTROL_IS_ON);
    }
    let program = program_for(&root, &inputs)?;
    let built = build(&toolchain, &program, command, &request, &seen, &inputs)?;
    if let Build::Failed(code) = built {
        return Ok(code);
    }
    let code = start(&program.exe, &request)?;
    if built == Build::New
        && code != CANT_START
        && receives_connections(&program.exe)
        && cache::first_time(&program.dir, FIREWALL_EXPLAINED)
    {
        eprintln!("mywc: {}", explain::FIREWALL);
    }
    Ok(code)
}

/// Whether Windows Firewall may ask about a program. It asks once for each path, and a
/// program keeps its path in the cache.
fn receives_connections(exe: &Path) -> bool {
    let file = std::fs::read(exe).unwrap_or_default();
    pe::imports_function(&file, &["ws2_32.dll", "wsock32.dll"], "bind")
}

/// The program's place in the cache, which depends only on its source files.
fn program_for(root: &Path, inputs: &[OsString]) -> Result<Program> {
    let mut id = Hash::new();
    for input in inputs {
        let path = std::path::absolute(input)
            .map_err(|e| format!("can't use {}: {e}", input.to_string_lossy()))?;
        id.add(normal(&path.to_string_lossy()).as_bytes());
    }
    let first = inputs.iter().find(|i| args::is_source(i)).unwrap_or(&inputs[0]);
    let name = Path::new(first).file_stem().unwrap_or(OsStr::new("main"));
    Ok(Program::new(root, &id.hex(), &name.to_string_lossy()))
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
enum Build {
    Cached,
    New,
    /// With gcc's exit code.
    Failed(i32),
}

/// Builds the program unless the one in the cache is still right.
fn build(
    toolchain: &Toolchain,
    program: &Program,
    command: Language,
    request: &Request,
    seen: &[OsString],
    inputs: &[OsString],
) -> Result<Build> {
    let language = args::language(command, seen);
    let mut gcc: Vec<OsString> = request.profile.options().iter().map(OsString::from).collect();
    gcc.extend(args::defaults(&request.own, seen, &toolchain.link));
    if args::add_pipe(&request.own, seen) {
        gcc.push("-pipe".into());
    }
    gcc.extend(request.build.iter().cloned());

    let certificate = sign::chosen_for_run(request.own.sign);
    let used = certificate.as_deref().unwrap_or("");
    let key = build_key(toolchain, &toolchain.compiler(language), &gcc, seen, used);
    if program.is_fresh(&key) {
        program.touch();
        return Ok(Build::Cached);
    }

    let started = SystemTime::now();
    program.forget();
    let folder = program.build_folder()?;
    let new = folder.join(program.exe.file_name().unwrap_or(OsStr::new("main.exe")));
    // Every source gets its own dependency file in `folder`. With -o they would all write
    // to the same one, so the exe's name goes to the linker instead.
    gcc.push("-MD".into());
    gcc.push("-dumpdir".into());
    gcc.push(folder.join("").into());
    for part in [OsStr::new("-o"), new.as_os_str()] {
        gcc.push("-Xlinker".into());
        gcc.push(part.into());
    }
    let result = toolchain.compile(language, &gcc).and_then(|code| {
        if code != 0 {
            return Ok(Build::Failed(code));
        }
        let (mut files, absent) = files_named(seen);
        let mut read = files_read(&folder, inputs, &toolchain.root);
        if let Some(Err(e)) = certificate.map(|c| sign::sign(&new, &c, None)) {
            eprintln!("mywc: this program isn't signed, so Smart App Control may block it: {e}");
            read = None; // so that the next run tries again
        }
        program.replace_exe(&new)?;
        toolchain.copy_runtime(&program.exe)?;
        if let Some(read) = read {
            files.extend(read);
            files.sort();
            files.dedup();
            program.record(&key, &files, &absent, started);
        }
        Ok(Build::New)
    });
    let _ = std::fs::remove_dir_all(&folder);
    if let Some(root) = program.dir.parent() {
        cache::trim(root, &program.dir);
    }
    result
}

/// Runs the finished program and returns its exit code.
fn start(exe: &Path, request: &Request) -> Result<i32> {
    win::no_error_dialogs();
    let clock = Instant::now();
    let mut child = match Command::new(exe).args(&request.program).spawn() {
        Ok(child) => child,
        Err(e) if e.raw_os_error() == Some(win::ERROR_BLOCKED) => {
            let signed = pe::is_signed(exe);
            eprintln!(
                "mywc: {}",
                if signed { explain::SIGNED_PROGRAM_BLOCKED } else { explain::PROGRAM_BLOCKED }
            );
            return Ok(CANT_START);
        }
        Err(e) => return Err(format!("can't start {}: {e}", exe.display())),
    };
    win::end_with_us(&child);
    let status = child.wait().map_err(|e| format!("lost the running program: {e}"))?;
    let elapsed = clock.elapsed();
    let code = status.code().unwrap_or(1);
    if let Some(reason) = explain::exit_code(code) {
        eprintln!("mywc: the program ended with 0x{:08X}: {reason}", code as u32);
    }
    if request.time {
        let (cpu, memory) = win::usage(&child).unwrap_or_default();
        eprintln!(
            "mywc: {:.3} s, CPU time {:.3} s, peak memory {:.1} MB",
            elapsed.as_secs_f64(),
            cpu.as_secs_f64(),
            memory as f64 / f64::from(1 << 20)
        );
    }
    Ok(code)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn os(args: &[&str]) -> Vec<OsString> {
        args.iter().map(OsString::from).collect()
    }

    #[test]
    fn splits_the_command_line() {
        let r = Request::parse(os(&["--fast", "a.c", "--time", "-lm", "--", "--debug", "--", "x"]));
        let r = r.unwrap();
        assert_eq!((r.profile, r.time), (Profile::Fast, true));
        assert_eq!(r.build, os(&["a.c", "-lm"]));
        assert_eq!(r.program, os(&["--debug", "--", "x"]));
        let r = Request::parse(os(&["a.c", "--mywc-no-pipe"])).unwrap();
        assert!(!r.own.pipe && r.program.is_empty() && r.profile == Profile::Default);
    }

    #[test]
    fn refuses_options_that_build_no_program() {
        for bad in ["-o", "-omain", "-c", "-E", "-shared", "-MMD", "-MF"] {
            assert!(refuse(&os(&["a.c", bad])).is_err(), "{bad}");
        }
        assert!(refuse(&os(&["a.c", "-O2", "-lm", "-std=c23", "-mwindows"])).is_ok());
    }

    #[test]
    fn wildcards() {
        let fits = |p: &str, n: &str| {
            matches(&p.chars().collect::<Vec<_>>(), &n.chars().collect::<Vec<_>>())
        };
        assert!(fits("*.c", "main.c") && fits("m?in.*", "main.cpp") && fits("*", ""));
        assert!(!fits("*.c", "main.cpp") && !fits("?", "") && !fits("a*b", "ac"));
        assert!(expand_wildcards(os(&["no-such-*.c"])).is_err());
        let args = os(&["-DX=*", "a.c", "-I", "in*"]);
        assert_eq!(expand_wildcards(args.clone()).unwrap(), args);
    }

    #[test]
    fn reads_dependency_files() {
        let text = "main.o: src1/main.c \\\n C:/tc/include/stdio.h \\\r\n src1/h\\ h.h a$$b.h \
                    c\\#.h dir\\x.h dir\\\\\\ y.h\nsecond: rule.h\n";
        assert_eq!(
            dependencies(text),
            [
                "src1/main.c",
                "C:/tc/include/stdio.h",
                "src1/h h.h",
                "a$b.h",
                "c#.h",
                r"dir\x.h",
                r"dir\ y.h"
            ]
        );
        assert_eq!(dependencies("my\\ main.o: my\\ main.c"), ["my main.c"]);
        assert!(dependencies("").is_empty());
    }

    #[test]
    fn a_program_keeps_its_place_in_the_cache() {
        let place = |inputs: &[&str]| program_for(Path::new(r"C:\cache"), &os(inputs)).unwrap();
        assert_eq!(place(&["main.c"]).dir, place(&["./MAIN.c"]).dir);
        assert_ne!(place(&["main.c"]).dir, place(&["main.c", "util.c"]).dir);
        assert_eq!(place(&["lib.a", "my main.c"]).exe.file_name().unwrap(), "my main.exe");
    }
}
