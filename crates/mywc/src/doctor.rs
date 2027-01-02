//! `mywc doctor`: looks for problems with the setup and explains them. Changes nothing.

use std::path::{Path, PathBuf};
use std::process::Command;

use crate::toolchain::Toolchain;
use crate::update::{REPOSITORY, STORE_PAGE};
use crate::win::{self, DevDrive, SmartAppControl};
use crate::{cache, certificates, editors, place, run, sign, tools, update};

/// The commands that the installer can put on PATH too. It checks the same ones.
const COMMANDS: [&str; 4] = ["gcc", "g++", "gdb", "make"];

/// Prints the results and counts the problems.
struct Report {
    problems: i32,
}

impl Report {
    fn ok(&self, text: &str) {
        println!("[ok] {text}");
    }

    fn note(&self, text: &str) {
        println!("[--] {text}");
    }

    fn problem(&mut self, text: &str) {
        self.problems += 1;
        println!("[!!] {text}");
    }
}

/// Folders on PATH that contain `file`, each folder once.
pub fn on_path(file: &str) -> Vec<PathBuf> {
    path_folders(|folder| folder.join(file).is_file())
}

/// The folders on PATH that have the command mywc.
fn mywc_folders() -> Vec<PathBuf> {
    path_folders(|folder| {
        let mywc = folder.join("mywc.exe");
        mywc.is_file() || win::is_alias(&mywc)
    })
}

/// Whether other programs find a command named mywc.
pub fn on_path_as_command() -> bool {
    !mywc_folders().is_empty()
}

fn path_folders(fits: impl Fn(&Path) -> bool) -> Vec<PathBuf> {
    let mut found: Vec<PathBuf> = Vec::new();
    let path = std::env::var_os("PATH").unwrap_or_default();
    for folder in std::env::split_paths(&path) {
        let known = found.iter().any(|f| same_folder(f, &folder));
        if !known && folder.is_absolute() && fits(&folder) {
            found.push(folder);
        }
    }
    found
}

fn same_folder(a: &Path, b: &Path) -> bool {
    match (std::fs::canonicalize(a), std::fs::canonicalize(b)) {
        (Ok(a), Ok(b)) => a == b,
        _ => a == b,
    }
}

fn list(folders: &[PathBuf]) -> String {
    folders.iter().map(|f| format!("\n       {}", f.display())).collect()
}

pub fn doctor() -> i32 {
    let mut report = Report { problems: 0 };
    println!("mywc {}\n", env!("CARGO_PKG_VERSION"));
    let toolchain = check_toolchain(&mut report);
    check_smart_app_control(&mut report);
    check_signing(&mut report);
    check_path(&mut report, toolchain.as_ref());
    check_variables(&mut report);
    check_console(&report);
    let deep = toolchain.as_ref().and_then(|t| place::deep_install(&t.root));
    for reason in [place::temp_problem(), deep].into_iter().flatten() {
        report.problem(&reason.replace('\n', "\n     "));
    }
    check_drive(&report);
    explain_firewall(&report);
    if let Ok(root) = cache::root() {
        let (programs, bytes) = cache::size(&root);
        report.note(&format!(
            "The cache of \"mywc run\" holds {programs} programs, {:.1} MB: {}\n     \
             Empty it with: mywc cache clean",
            bytes as f64 / f64::from(1 << 20),
            root.display()
        ));
    }
    report.note(&tools::describe());
    match update::looks_by_itself() {
        Some(true) => report.note(
            "Once a day, mywc asks GitHub whether there is a new version. It only tells you.\n     \
             Turn this off with: mywc update off",
        ),
        Some(false) => report.note(
            "mywc doesn't look for new versions by itself. Turn this on with: mywc update on",
        ),
        None => {}
    }
    match report.problems {
        0 => println!("\nNo problems found."),
        1 => println!("\n1 problem found."),
        n => println!("\n{n} problems found."),
    }
    i32::from(report.problems > 0)
}

fn check_toolchain(report: &mut Report) -> Option<Toolchain> {
    let toolchain = match Toolchain::find() {
        Ok(toolchain) => toolchain,
        Err(e) => {
            report.problem(&e);
            return None;
        }
    };
    // Some of the programs would hang now, even with --version. The caller says why.
    if place::endless_temp().is_some() {
        return Some(toolchain);
    }
    let broken = toolchain.broken_programs();
    let from_store = win::package_family().is_some();
    let version = Command::new(toolchain.bin().join("gcc.exe")).arg("-dumpfullversion").output();
    match version {
        _ if !broken.lost.is_empty() => report.problem(&format!(
            "Parts of the toolchain are missing, or a virus scanner stops them:{}\n     \
             Windows Security > Virus & threat protection > Protection history shows whether\n     \
             Microsoft Defender removed them. To get them back, install My_W_Compilers again\n     \
             from {}\n     \
             If they disappear again, please report it:\n     \
             https://github.com/{REPOSITORY}/issues",
            list(&broken.lost),
            if from_store {
                "the Microsoft Store.".to_string()
            } else {
                format!("https://github.com/{REPOSITORY}/releases")
            }
        )),
        _ if !broken.blocked.is_empty() => report.problem(&format!(
            "Windows Smart App Control blocks parts of the toolchain:{}\n     {}",
            list(&broken.blocked),
            if from_store {
                // Microsoft signs the whole package.
                format!(
                    "Files from the Microsoft Store are signed, so this should never happen. Please\n     \
                     report it: https://github.com/{REPOSITORY}/issues"
                )
            } else {
                format!(
                    "The files of the installer and the zip aren't signed, so they work reliably only\n     \
                     where Smart App Control is off. The version in the Microsoft Store is signed:\n     \
                     {STORE_PAGE}"
                )
            }
        )),
        Ok(v) if v.status.success() => report.ok(&format!(
            "GCC {} works: {}",
            String::from_utf8_lossy(&v.stdout).trim(),
            toolchain.root.display()
        )),
        Ok(v) => report.problem(&format!("gcc doesn't work: it ended with {}", v.status)),
        Err(e) => report.problem(&format!("gcc doesn't start: {e}")),
    }
    Some(toolchain)
}

fn check_smart_app_control(report: &mut Report) {
    match win::smart_app_control() {
        SmartAppControl::Off => report.ok("Smart App Control is off."),
        SmartAppControl::On => report.problem(
            "Smart App Control is on. It can block every program you build, because new\n     \
             programs have no trusted signature, and nobody can predict which ones. A blocked\n     \
             program is not a bug in your code. Only you can decide to turn it off (Windows\n     \
             Security > App & browser control); that lowers the protection of the whole PC.",
        ),
        SmartAppControl::Evaluation => report.note(
            "Smart App Control is in evaluation mode: it blocks nothing now, but Windows may\n     \
             turn it on by itself. It can then block programs you build.",
        ),
        SmartAppControl::Unknown => report.note("Smart App Control: this Windows doesn't say."),
    }
}

fn check_signing(report: &mut Report) {
    if let Some(thumbprint) = sign::chosen() {
        match sign::find(&thumbprint) {
            Ok(certificate) => report.ok(&format!(
                "mywc signs what it builds with the certificate of {} (until {}).",
                certificate.owner, certificate.last_day
            )),
            Err(e) => report.problem(&format!("mywc can't sign what it builds: {e}")),
        }
    } else if certificates::list().is_ok_and(|list| !list.is_empty()) {
        report.note(
            "This PC has a certificate for signing programs. mywc can sign what you build with it:\n     \
             mywc sign",
        );
    }
}

fn check_path(report: &mut Report, toolchain: Option<&Toolchain>) {
    let packaged = win::package_family().is_some();
    let own = std::env::current_exe().ok().and_then(|e| e.parent().map(PathBuf::from));
    let mywc = mywc_folders();
    match (&own, mywc.first()) {
        (_, Some(first)) if packaged && win::is_alias(&first.join("mywc.exe")) => {
            report.ok("mywc is on PATH, so it works in every folder.");
        }
        (_, None) if packaged => report.problem(
            "The command mywc is turned off. Turn it on in Windows: Settings > Apps > Advanced\n     \
             app settings > App execution aliases.",
        ),
        (Some(own), Some(first)) if same_folder(own, first) => {
            report.ok("mywc is on PATH, so it works in every folder.");
        }
        (Some(own), Some(first)) => report.problem(&format!(
            "Another mywc comes first on PATH: {}\n     This one is in {}",
            first.display(),
            own.display()
        )),
        (Some(own), None) => {
            // The zip has this script next to the bin folder.
            let script = own.with_file_name("install.ps1");
            let fix = if script.is_file() {
                format!(
                    "To change that,\n     run this command and open a new terminal:\n     \
                     powershell -ExecutionPolicy Bypass -File \"{}\"",
                    script.display()
                )
            } else {
                format!("Add this folder to PATH:\n     {}", own.display())
            };
            report.problem(&format!(
                "mywc isn't on PATH, so you have to type its full path. {fix}"
            ));
        }
        (None, _) => {}
    }
    if let Some(compiler) = editors::compiler() {
        report.note(&format!(
            "Windows lets other programs start only mywc of this version, not gcc or make. In a\n     \
             terminal, type mywc in front of them: mywc make. An editor that asks for a compiler\n     \
             can use this one: {}",
            compiler.display()
        ));
    }
    let foreign = |file: &str| -> Vec<PathBuf> {
        let ours = toolchain.map(Toolchain::bin);
        on_path(file).into_iter().filter(|f| !ours.iter().any(|o| same_folder(o, f))).collect()
    };
    let mut compilers = foreign("gcc.exe");
    for folder in foreign("g++.exe") {
        if !compilers.contains(&folder) {
            compilers.push(folder);
        }
    }
    if !compilers.is_empty() {
        report.note(&format!("Other GCCs are on PATH. mywc never uses them:{}", list(&compilers)));
    }
    let bin = toolchain.map(Toolchain::bin).filter(|bin| is_on_path(bin));
    if let Some(bin) = &bin {
        check_commands(report, bin);
    }
    let runtimes = foreign("libstdc++-6.dll");
    if !runtimes.is_empty() {
        report.note(&format!(
            "Other copies of libstdc++-6.dll are on PATH. Programs built with mywc don't need \
             this\n     DLL. Only with --mywc-dynamic, keep the DLLs that mywc puts next to the \
             program:{}",
            list(&runtimes)
        ));
        let first = on_path("libstdc++-6.dll").into_iter().next();
        if bin.is_some_and(|bin| first.is_some_and(|first| !same_folder(&first, &bin))) {
            report.note(
                "Programs built with plain g++ take the first of these DLLs, which may not fit.\n     \
                 mywcpp has no such problem, and neither has: g++ -static",
            );
        }
    }
}

fn is_on_path(folder: &Path) -> bool {
    !path_folders(|other| same_folder(other, folder)).is_empty()
}

/// The user wants gcc, g++, gdb and make as commands. Windows takes the first ones on PATH, and
/// it searches the PATH of the whole PC before the user's.
fn check_commands(report: &mut Report, bin: &Path) {
    let others: String = COMMANDS
        .iter()
        .filter_map(|command| {
            let first = on_path(&format!("{command}.exe")).into_iter().next()?;
            let ours = same_folder(&first, bin);
            (!ours).then(|| format!("\n       {command}: {}", first.display()))
        })
        .collect();
    if others.is_empty() {
        report.ok("gcc, g++, gdb and make are on PATH too.");
    } else {
        report.problem(&format!(
            "These commands start other programs, whose folders come before ours on PATH:{others}\n     \
             mywc and mywcpp always use their own GCC. Windows searches the PATH of the whole PC\n     \
             before yours. To change it, search for \"environment variables\" in the Start menu."
        ));
    }
}

fn check_variables(report: &mut Report) {
    for name in run::GCC_VARIABLES {
        if let Some(value) = std::env::var_os(name) {
            report.problem(&format!(
                "The variable {name} is set and changes what GCC does, usually left over from \
                 another\n     compiler: {}",
                value.to_string_lossy()
            ));
        }
    }
}

fn check_console(report: &Report) {
    if !matches!(win::console_code_page(), 0 | 65001) {
        report.note(
            "In PowerShell, text that you capture or pipe from a program ($x = ./main) can come \
             out\n     garbled if it isn't plain English. This fixes it for the window:\n     \
             [Console]::OutputEncoding = [Text.Encoding]::UTF8",
        );
    }
}

/// Microsoft Defender reads every new file, and a build writes many of them.
fn check_drive(report: &Report) {
    match win::dev_drive(Path::new(".")) {
        DevDrive::Trusted => {
            report.ok("This folder is on a Dev Drive, where Microsoft Defender slows builds less.");
        }
        DevDrive::Untrusted => report.note(
            "This folder is on a Dev Drive that Windows doesn't trust, so Microsoft Defender\n     \
             checks files there as on every other drive.",
        ),
        DevDrive::No if win::defender_checks_files() => report.note(
            "Microsoft Defender checks every new file. That protects this PC, so leave it on, but\n     \
             it slows builds. For projects on a Dev Drive, it checks in the background. To make\n     \
             one: Settings > System > Storage > Advanced storage settings > Disks & volumes.\n     \
             It takes at least 50 GB and needs admin rights.",
        ),
        DevDrive::No => {}
    }
}

fn explain_firewall(report: &Report) {
    report.note(
        "Windows Firewall asks when a program waits for network connections for the first time,\n     \
         for example a server that you build. Cancel is fine when only this PC connects to it.\n     \
         To change the answer: Windows Security > Firewall & network protection > Allow an app\n     \
         through firewall. mywc never changes the firewall.",
    );
}
