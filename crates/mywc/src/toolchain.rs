//! The GCC toolchain that belongs to this mywc.

use std::collections::BTreeSet;
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

use crate::args::{Language, LinkFiles, Result};
use crate::{args, explain, pe, place, start, win};

const TARGET: &str = "x86_64-w64-mingw32";

/// Gives a program that VS Code debugs a full console.
const GDB_CONSOLE: &str = include_str!("vscode/gdb_console.py");
/// Says how to build a program that gdb knows nothing about.
const GDB_HINT: &str = include_str!("gdb_hint.py");

/// Exit code of a program that Smart App Control stopped because of one of its DLLs.
const DLL_BLOCKED: i32 = 0xC0E9_0002_u32 as i32;

/// Programs of the toolchain that don't start.
#[derive(Default)]
pub struct Broken {
    /// Smart App Control blocks them.
    pub blocked: Vec<PathBuf>,
    /// They are gone, or a virus scanner stops them.
    pub lost: Vec<PathBuf>,
}

pub struct Toolchain {
    /// `<install folder>\toolchain`
    pub root: PathBuf,
    pub link: LinkFiles,
}

/// `\\?\C:\x` -> `C:\x`. GCC doesn't understand the long form.
pub fn plain(path: PathBuf) -> PathBuf {
    match path.to_str().and_then(|p| p.strip_prefix(r"\\?\")) {
        Some(p) if !p.starts_with("UNC\\") => p.into(),
        _ => path,
    }
}

/// Whether a program didn't start because it is gone, or because a virus scanner stopped it.
fn is_lost(error: &std::io::Error) -> bool {
    let scanner = error.raw_os_error().is_some_and(|code| win::ERRORS_OF_SCANNER.contains(&code));
    scanner || error.kind() == std::io::ErrorKind::NotFound
}

fn cant_start(tool: &Path, error: &std::io::Error) -> String {
    match error.raw_os_error() {
        Some(win::ERROR_BLOCKED) => explain::TOOL_BLOCKED.into(),
        _ if is_lost(error) => {
            format!("can't start {}: {error}\n{}", tool.display(), explain::TOOL_LOST)
        }
        _ => format!("can't start {}: {error}", tool.display()),
    }
}

impl Toolchain {
    /// Finds the toolchain next to mywc's own folder. GCCs on PATH are never used.
    pub fn find() -> Result<Toolchain> {
        let exe = std::env::current_exe().map_err(|e| format!("can't find my own folder: {e}"))?;
        // The second try is for links: winget puts one on PATH instead of the real file.
        let real = std::fs::canonicalize(&exe).map(plain).unwrap_or_else(|_| exe.clone());
        for exe in [&exe, &real] {
            let Some(install) = exe.parent().and_then(Path::parent) else { continue };
            let root = install.join("toolchain");
            if root.join(r"bin\gcc.exe").is_file() {
                return Ok(Toolchain {
                    root,
                    link: LinkFiles { dir: install.join("share").join("link") },
                });
            }
        }
        Err(format!(
            "the GCC toolchain is missing: there is no ..\\toolchain\\bin\\gcc.exe next to the \
             folder of {}. mywc works only inside its complete folder; unpack the zip again.",
            real.display()
        ))
    }

    pub fn bin(&self) -> PathBuf {
        self.root.join("bin")
    }

    pub fn compiler(&self, language: Language) -> PathBuf {
        self.bin().join(match language {
            Language::C => "gcc.exe",
            Language::Cpp => "g++.exe",
        })
    }

    /// PATH for programs that look for our tools by their names, ours first.
    fn path(&self) -> OsString {
        let old = std::env::var_os("PATH").unwrap_or_default();
        let folders = std::iter::once(self.bin()).chain(std::env::split_paths(&old));
        std::env::join_paths(folders).unwrap_or(old)
    }

    /// Whether the toolchain has a program of this name, such as "make" or "ld.bfd". A name with a
    /// slash is always a file of the user.
    pub fn has_tool(&self, name: &str) -> bool {
        let plain = |c: char| c.is_ascii_lowercase() || c.is_ascii_digit() || "+-_.".contains(c);
        !name.starts_with('-')
            && name.chars().all(plain)
            && self.bin().join(format!("{name}.exe")).is_file()
    }

    /// Runs a program of the toolchain with the user's own command line and returns its exit
    /// code. It starts by its name alone, as in a terminal: make passes its own path on to
    /// makefiles, and many of them can't handle a space in it.
    pub fn run_tool(&self, name: &str, args: &[OsString]) -> Result<i32> {
        if let Some(reason) = place::endless_temp() {
            return Err(reason);
        }
        // Windows takes what follows a dot for the ending.
        let ending = if name.contains('.') { ".exe" } else { "" };
        let mut command = Command::new(format!("{name}{ending}"));
        command.args(args).env("PATH", self.path());
        // It starts the user's program, as gdb does.
        let start = if name == "gdbserver" { start::run_outside } else { start::run };
        let console = win::Utf8Console::new();
        let ended = start(&mut command, true, start::Output::Shown);
        drop(console);
        let tool = self.bin().join(format!("{name}.exe"));
        Ok(ended.map_err(|e| cant_start(&tool, &e))?.code)
    }

    /// Runs the compiler on the user's console and returns its exit code.
    pub fn compile(&self, language: Language, args: &[OsString]) -> Result<i32> {
        if let Some(reason) = place::endless_temp().or_else(|| place::sources_not_fetched(args)) {
            return Err(reason);
        }
        let compiler = self.compiler(language);
        let mut command = Command::new(&compiler);
        command.args(args);
        // gcc gives these files to windres, which looks for a gcc on PATH to read them.
        if args::has_resources(args) {
            command.env("PATH", self.path());
        }
        let console = win::Utf8Console::new();
        let ended = start::run(&mut command, true, start::Output::Shown);
        drop(console);
        let code = ended.map_err(|e| cant_start(&compiler, &e))?.code;
        if code != 0 {
            self.explain_failure();
            if let Some(reason) = place::too_long(args).or_else(|| place::headers_not_fetched(args))
            {
                eprintln!("mywc: {reason}");
            }
        }
        // A negative number would mean that the user's program crashed, but this was gcc.
        Ok(if code < 0 { 1 } else { code })
    }

    /// After a failed build: says so if a part of the toolchain is missing, if nobody can write
    /// temporary files, if the toolchain is in a very deep folder, or if Smart App Control blocks
    /// a part. GCC itself reports only what follows from that.
    pub fn explain_failure(&self) {
        if self.programs().iter().any(|program| !program.is_file()) {
            eprintln!("mywc: {}", explain::TOOL_LOST);
        } else if let Some(reason) =
            place::temp_problem().or_else(|| place::deep_install(&self.root))
        {
            eprintln!("mywc: {reason}");
        } else if win::smart_app_control() == win::SmartAppControl::On
            && !self.broken_programs().blocked.is_empty()
        {
            eprintln!("mywc: {}", explain::TOOL_BLOCKED);
        }
    }

    /// Where the linker finds the toolchain's own libraries.
    pub fn library_folders(&self) -> Vec<PathBuf> {
        let lib = self.root.join("lib");
        let mut folders = vec![self.root.join(TARGET).join("lib"), lib.clone()];
        let versions = std::fs::read_dir(lib.join("gcc").join(TARGET));
        folders.extend(versions.into_iter().flatten().flatten().map(|version| version.path()));
        folders
    }

    /// Runs gdb and returns its exit code. `editor`: VS Code starts it, not a person.
    pub fn debug(&self, args: &[OsString], editor: bool) -> Result<i32> {
        let gdb = self.bin().join("gdb.exe");
        let script = if editor { GDB_CONSOLE } else { GDB_HINT };
        let mut command = Command::new(&gdb);
        command.arg("-iex").arg(format!("python exec(r'''{script}''')"));
        let mut child = command.args(args).spawn().map_err(|e| cant_start(&gdb, &e))?;
        win::end_with_us(&child);
        let status = child.wait().map_err(|e| format!("lost the running gdb: {e}"))?;
        Ok(status.code().unwrap_or(1))
    }

    /// The programs that take part in a build.
    fn programs(&self) -> Vec<PathBuf> {
        let bin = ["gcc.exe", "g++.exe", "ar.exe", "ranlib.exe", "windres.exe"];
        let mut found: Vec<PathBuf> = bin.iter().map(|name| self.bin().join(name)).collect();
        let tools = self.root.join(TARGET).join("bin");
        found.extend(["as.exe", "ld.exe"].map(|name| tools.join(name)));
        let versions = self.root.join("libexec").join("gcc").join(TARGET);
        for version in std::fs::read_dir(versions).into_iter().flatten().flatten() {
            let folder = version.path();
            found.extend(["cc1.exe", "cc1plus.exe", "collect2.exe"].map(|name| folder.join(name)));
        }
        found
    }

    /// Starts every program that takes part in a build, and returns those that don't start
    /// right now.
    pub fn broken_programs(&self) -> Broken {
        let mut broken = Broken::default();
        for program in self.programs() {
            let status = Command::new(&program)
                .arg("--version")
                .stdin(Stdio::null())
                .stdout(Stdio::null())
                .stderr(Stdio::null())
                .status();
            match status {
                Ok(status) if status.code() == Some(DLL_BLOCKED) => broken.blocked.push(program),
                Err(e) if e.raw_os_error() == Some(win::ERROR_BLOCKED) => {
                    broken.blocked.push(program)
                }
                Err(e) if is_lost(&e) => broken.lost.push(program),
                _ => {}
            }
        }
        broken
    }

    /// Copies GCC's runtime DLLs that `program` needs next to it, so that it also runs
    /// outside this toolchain. Returns the names of the DLLs that were new or different.
    pub fn copy_runtime(&self, program: &Path) -> Result<Vec<String>> {
        let folder = program.parent().unwrap_or(Path::new(""));
        let mut copied = Vec::new();
        let mut seen = BTreeSet::new();
        let mut waiting = pe::imports(&std::fs::read(program).unwrap_or_default());
        while let Some(name) = waiting.pop() {
            // Windows' own DLLs aren't in our folder, so they are skipped here.
            if !seen.insert(name.to_ascii_lowercase()) {
                continue;
            }
            let Ok(ours) = std::fs::read(self.bin().join(&name)) else { continue };
            waiting.extend(pe::imports(&ours));
            let target = folder.join(&name);
            if std::fs::read(&target).is_ok_and(|there| there == ours) {
                continue;
            }
            std::fs::write(&target, &ours)
                .map_err(|e| format!("can't copy {name} to {}: {e}", target.display()))?;
            copied.push(name);
        }
        copied.sort();
        Ok(copied)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn plain_paths() {
        assert_eq!(plain(r"\\?\C:\a b\c".into()), PathBuf::from(r"C:\a b\c"));
        for same in [r"C:\a", r"\\?\UNC\server\share", r"\\server\share"] {
            assert_eq!(plain(same.into()), PathBuf::from(same));
        }
    }

    #[test]
    fn words_that_are_tools() {
        let install = std::env::temp_dir().join(format!("mywc-test-words-{}", std::process::id()));
        let root = install.join("toolchain");
        std::fs::create_dir_all(root.join("bin")).unwrap();
        for name in ["make.exe", "c++.exe", "ld.bfd.exe", "x86_64-gcc-16.2.0.exe", "-c.exe"] {
            std::fs::write(root.join("bin").join(name), "").unwrap();
        }
        let toolchain = Toolchain { root, link: LinkFiles { dir: install.clone() } };
        for tool in ["make", "c++", "ld.bfd", "x86_64-gcc-16.2.0"] {
            assert!(toolchain.has_tool(tool), "{tool}");
        }
        for file in ["make.exe", "main.c", "ld", "-c", "./make", "../bin/make", "", "."] {
            assert!(!toolchain.has_tool(file), "{file}");
        }
        // A tool starts by its name, also with a dot in it. Here, each one is this test program.
        #[cfg(windows)]
        for tool in ["make", "ld.bfd"] {
            let file = toolchain.bin().join(format!("{tool}.exe"));
            std::fs::copy(std::env::current_exe().unwrap(), file).unwrap();
            let nothing = ["--list".into(), "no test has this name".into()];
            assert_eq!(toolchain.run_tool(tool, &nothing), Ok(0), "{tool}");
        }
        let _ = std::fs::remove_dir_all(&install); // a virus scanner may still read the programs
    }
}
