//! CMake and Ninja, which only projects need. mywc finds them, and downloads the official
//! versions if the user wants that. PRIVACY.md describes the download; keep it right.

use std::env::consts::EXE_SUFFIX;
use std::ffi::OsString;
use std::fs::{self, File, TryLockError};
use std::io::IsTerminal;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::Duration;

use crate::args::Result;
use crate::{cache, doctor, update, win};

/// The folder with the downloaded tools, in the folder that mywc keeps for this user.
const FOLDER: &str = "tools";

/// A file in the folder of a download. mywc holds a lock on it until the download ends.
const LOCK: &str = "lock";

type Version = [u32; 3];

struct Tool {
    name: &'static str,
    /// The program, without .exe. Also the start of its folder's name.
    command: &'static str,
    /// Another program that has to be next to it.
    partner: Option<&'static str>,
    /// Where the program is in its folder.
    folder: &'static str,
    /// The oldest version that works for `project.rs`.
    minimum: Version,
    /// The version that mywc downloads.
    version: &'static str,
    /// The official zip on github.com, and the page where a person finds it.
    zip: &'static str,
    page: &'static str,
    sha256: &'static str,
    /// The size of the zip in MB.
    size: f32,
    /// The folder in the zip that holds everything, and what mywc takes from it. Nothing
    /// means the whole zip.
    top: &'static str,
    parts: &'static [&'static str],
}

static CMAKE: Tool = Tool {
    name: "CMake",
    command: "cmake",
    partner: Some("ctest"),
    folder: "bin",
    minimum: [3, 25, 0],
    version: "4.5.2",
    zip: "/Kitware/CMake/releases/download/v4.5.2/cmake-4.5.2-windows-x86_64.zip",
    page: "https://github.com/Kitware/CMake/releases/tag/v4.5.2",
    sha256: "146cb18047db605762c0ac1297fc52236d6d03ac0b866a40bbd680534d96d01d",
    size: 54.0,
    top: "cmake-4.5.2-windows-x86_64",
    parts: &["bin/cmake.exe", "bin/ctest.exe", "share", "doc/cmake/LICENSE.rst"],
};

static NINJA: Tool = Tool {
    name: "Ninja",
    command: "ninja",
    partner: None,
    folder: "",
    minimum: [1, 11, 0],
    version: "1.13.2",
    zip: "/ninja-build/ninja/releases/download/v1.13.2/ninja-win.zip",
    page: "https://github.com/ninja-build/ninja/releases/tag/v1.13.2",
    sha256: "07fc8261b42b20e71d1720b39068c2e14ffcee6396b76fb7a795fb460b78dc65",
    size: 0.3,
    top: "",
    parts: &[],
};

/// The programs that build and test projects.
pub struct Tools {
    pub cmake: PathBuf,
    pub ctest: PathBuf,
    pub ninja: PathBuf,
}

/// The first two or three numbers in a text such as "cmake version 3.31.6-msvc1".
fn version_in(text: &str) -> Option<Version> {
    let start = text.find(|c: char| c.is_ascii_digit())?;
    let end = text[start..].find(|c: char| !c.is_ascii_digit() && c != '.');
    let mut numbers = text[start..].get(..end.unwrap_or(text.len() - start))?.split('.');
    let mut next = || numbers.next()?.parse().ok();
    Some([next()?, next()?, next().unwrap_or(0)])
}

impl Tool {
    fn program(&self, folder: &Path) -> PathBuf {
        folder.join(self.folder).join(format!("{}{EXE_SUFFIX}", self.command))
    }

    /// Whether everything that belongs to this program is there.
    fn is_complete(&self, program: &Path) -> bool {
        let partner = self.partner.map(|name| program.with_file_name(name.to_owned() + EXE_SUFFIX));
        program.is_file() && partner.is_none_or(|partner| partner.is_file())
    }

    /// The downloaded versions of this tool.
    fn downloaded(&self, tools: &Path) -> Vec<(Version, PathBuf)> {
        let found = fs::read_dir(tools).into_iter().flatten().flatten().filter_map(|entry| {
            let name = entry.file_name().into_string().ok()?;
            let version = name.strip_prefix(self.command)?.strip_prefix('-')?;
            Some((version_in(version)?, entry.path()))
        });
        found.collect()
    }

    /// The program that mywc uses: a downloaded one, or else a new enough one on PATH.
    fn find(&self) -> Option<PathBuf> {
        let mut own = self.downloaded(&cache::home().ok()?.join(FOLDER));
        own.retain(|(version, folder)| {
            *version >= self.minimum && self.is_complete(&self.program(folder))
        });
        if let Some((_, folder)) = own.into_iter().max() {
            return Some(self.program(&folder));
        }
        let name = format!("{}{EXE_SUFFIX}", self.command);
        doctor::on_path(&name)
            .into_iter()
            // The ones of MSYS2 and Cygwin don't understand Windows' paths.
            .filter(|f| !["msys-2.0.dll", "cygwin1.dll"].iter().any(|dll| f.join(dll).exists()))
            .map(|folder| folder.join(&name))
            .filter(|program| self.is_complete(program))
            .find(|program| version_of(program).is_some_and(|v| v >= self.minimum))
    }

    /// Downloads the tool into `new` and moves it to its place in `tools`.
    fn install(&self, tools: &Path, new: &Path) -> Result<()> {
        let place = tools.join(format!("{}-{}", self.command, self.version));
        if self.is_complete(&self.program(&place)) {
            return Ok(());
        }
        println!("Downloading {} {} from GitHub.", self.name, self.version);
        let what = format!("{} {}", self.name, self.version);
        let zip = new.join(format!("{}.zip", self.command));
        update::fetch(self.zip, &zip, self.sha256, &what, self.page)?;

        // tar.exe is part of Windows and reads zips. It gets no long names of folders, whose
        // letters it may not know.
        let unpacked = new.join(self.command);
        let failed = |e: String| format!("can't unpack {what}, so nothing was changed: {e}");
        fs::create_dir_all(&unpacked).map_err(|e| failed(e.to_string()))?;
        let parts = self.parts.iter().map(|part| format!("{}/{part}", self.top));
        let tar = win::system_program("tar.exe");
        let status = Command::new(&tar)
            .args(["-xf", &format!("../{}.zip", self.command)])
            .args(parts)
            .current_dir(&unpacked)
            .stdin(Stdio::null())
            .status()
            .map_err(|e| failed(format!("{} doesn't start: {e}", tar.display())))?;
        let folder = unpacked.join(self.top);
        if !status.success() || !self.is_complete(&self.program(&folder)) {
            return Err(failed(format!("tar ended with {status}")));
        }
        for name in [Some(self.command), self.partner].into_iter().flatten() {
            let program = self.program(&folder).with_file_name(name.to_owned() + EXE_SUFFIX);
            win::mark_as_download(&program, self.page);
        }
        // What is there now is broken, or it would have been found above.
        let _ = fs::remove_dir_all(&place);
        let mut tries = 0;
        // A virus scanner can hold a new file for a moment.
        while let Err(e) = fs::rename(&folder, &place) {
            tries += 1;
            if tries > 50 {
                return Err(failed(e.to_string()));
            }
            std::thread::sleep(Duration::from_millis(100));
        }
        for (_, old) in self.downloaded(tools).into_iter().filter(|(_, folder)| *folder != place) {
            let _ = fs::remove_dir_all(old);
        }
        Ok(())
    }
}

/// Runs a program only to ask for its version.
fn version_of(program: &Path) -> Option<Version> {
    let output = Command::new(program).arg("--version").stdin(Stdio::null()).output().ok()?;
    output.status.success().then(|| version_in(&String::from_utf8_lossy(&output.stdout)))?
}

/// CMake and Ninja, or the ones that are missing.
fn find() -> std::result::Result<Tools, Vec<&'static Tool>> {
    match (CMAKE.find(), NINJA.find()) {
        (Some(cmake), Some(ninja)) => {
            Ok(Tools { ctest: cmake.with_file_name(format!("ctest{EXE_SUFFIX}")), cmake, ninja })
        }
        (cmake, ninja) => {
            let missing = [(&CMAKE, cmake.is_none()), (&NINJA, ninja.is_none())];
            Err(missing.into_iter().filter(|(_, gone)| *gone).map(|(tool, _)| tool).collect())
        }
    }
}

/// "CMake (3.25 or newer) and Ninja (1.11 or newer)"
fn names(tools: &[&Tool]) -> String {
    let name = |t: &&Tool| format!("{} ({}.{} or newer)", t.name, t.minimum[0], t.minimum[1]);
    tools.iter().map(name).collect::<Vec<_>>().join(" and ")
}

/// CMake and Ninja for a project. If they aren't there, mywc asks whether to download them.
pub fn get() -> Result<Tools> {
    let missing = match find() {
        Ok(tools) => return Ok(tools),
        Err(missing) => missing,
    };
    let problem = format!("projects need {}, and this PC doesn't have that", names(&missing));
    let versions: Vec<_> = missing.iter().map(|t| format!("{} {}", t.name, t.version)).collect();
    let answer = ask(&format!(
        "mywc: {problem}.\nmywc can download the official {} from GitHub now ({} MB).\nIt goes into \
         mywc's own folder, and nothing else on this PC changes. Download it? [Y/n] ",
        versions.join(" and "),
        missing.iter().map(|t| t.size).sum::<f32>()
    ));
    match answer.as_deref().map(str::to_lowercase).as_deref() {
        None => return Err(format!("{problem}. To download it: mywc tools install")),
        Some("" | "y" | "yes") => install(&missing)?,
        Some(_) => {
            return Err("nothing was downloaded. To do it at any time: mywc tools install".into())
        }
    }
    find().map_err(|missing| format!("{} is there now, but it doesn't start", names(&missing)))
}

/// Asks the user something. Nothing if nobody can answer: in a script or a CI run.
pub fn ask(question: &str) -> Option<String> {
    let input = std::io::stdin();
    if !input.is_terminal() || !std::io::stderr().is_terminal() {
        return None;
    }
    eprint!("{question}");
    let mut answer = String::new();
    win::take_ctrl_c_back();
    let read = input.read_line(&mut answer);
    win::leave_ctrl_c_to_program();
    read.is_ok_and(|bytes| bytes > 0).then(|| answer.trim().to_string())
}

fn install(wanted: &[&Tool]) -> Result<()> {
    let tools = cache::home()?.join(FOLDER);
    // What an interrupted download left behind.
    for entry in fs::read_dir(&tools).into_iter().flatten().flatten() {
        let old = entry
            .metadata()
            .and_then(|m| m.modified())
            .is_ok_and(|time| time.elapsed().is_ok_and(|age| age > Duration::from_secs(3600)));
        if old && entry.file_name().to_string_lossy().starts_with("new-") {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
    let new = tools.join(format!("new-{}", std::process::id()));
    let _ = fs::remove_dir_all(&new);
    fs::create_dir_all(&new)
        .map_err(|e| format!("can't create the folder {}: {e}", new.display()))?;
    // Only `is_downloading` needs this, so the download works without it too.
    let lock = File::create(new.join(LOCK));
    let _ = lock.as_ref().map(File::try_lock);
    let result = wanted.iter().try_for_each(|tool| tool.install(&tools, &new));
    drop(lock);
    let _ = fs::remove_dir_all(&new);
    result
}

/// Whether another mywc is downloading CMake or Ninja at this moment. An interrupted download
/// doesn't count: its lock is gone with the program.
fn is_downloading(tools: &Path) -> bool {
    fs::read_dir(tools).into_iter().flatten().flatten().any(|entry| {
        File::open(entry.path().join(LOCK))
            .is_ok_and(|lock| matches!(lock.try_lock(), Err(TryLockError::WouldBlock)))
    })
}

/// `mywc tools`
pub fn command(args: &[OsString]) -> Result<i32> {
    let folder = cache::home()?.join(FOLDER);
    match args.iter().map(|a| a.to_str()).collect::<Vec<_>>()[..] {
        [] => {
            println!("{}", describe());
            Ok(0)
        }
        [Some("install")] => {
            // Both: the user may want these instead of the ones on PATH.
            install(&[&CMAKE, &NINJA])?;
            println!(
                "CMake {} and Ninja {} are ready: {}\nTo delete them: mywc tools remove",
                CMAKE.version,
                NINJA.version,
                folder.display()
            );
            Ok(0)
        }
        [Some("remove")] => {
            if folder.exists() {
                fs::remove_dir_all(&folder)
                    .map_err(|e| format!("can't delete {}: {e}", folder.display()))?;
            }
            println!("mywc has no CMake and no Ninja of its own any more.");
            Ok(0)
        }
        _ => Err("tools takes only \"install\" or \"remove\". Without them, it shows which CMake \
                  and Ninja mywc uses for projects"
            .into()),
    }
}

/// Which CMake and Ninja projects get. Also for `mywc doctor`.
pub fn describe() -> String {
    // The installer can start `mywc doctor` and the download at the same time. This comes before
    // `find`: a download that ends in between is found.
    let downloading = cache::home().is_ok_and(|home| is_downloading(&home.join(FOLDER)));
    match find() {
        Ok(tools) => format!(
            "Projects are built with these:\n       {}\n       {}",
            tools.cmake.display(),
            tools.ninja.display()
        ),
        Err(_) if downloading => {
            "mywc is downloading CMake and Ninja right now, in another window. \
             Only\n     projects need them (mywc new, build, test)."
                .to_string()
        }
        Err(missing) => format!(
            "This PC doesn't have {}. Only\n     projects need that (mywc new, build, test). To \
             download it: mywc tools install",
            names(&missing)
        ),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        assert_eq!(version_in("cmake version 3.31.6-msvc1\n\nCMake suite"), Some([3, 31, 6]));
        assert_eq!(version_in("1.13.2\n"), Some([1, 13, 2]));
        assert_eq!(version_in("1.11"), Some([1, 11, 0]));
        assert_eq!(version_in("1.12.0.git.kitware"), Some([1, 12, 0]));
        for bad in ["", "no numbers", "4", "4.x"] {
            assert_eq!(version_in(bad), None, "{bad}");
        }
        assert!(version_in(CMAKE.version) > Some(CMAKE.minimum));
        assert!(version_in(NINJA.version) > Some(NINJA.minimum));
    }

    #[test]
    fn the_downloads_fit_together() {
        for tool in [&CMAKE, &NINJA] {
            assert!(tool.zip.contains(tool.version) && tool.page.contains(tool.version));
            assert!(tool.top.is_empty() || tool.top.contains(tool.version));
            assert_eq!(tool.sha256.len(), 64);
        }
    }

    #[test]
    fn notices_a_running_download() {
        let tools = std::env::temp_dir().join(format!("mywc-test-loading-{}", std::process::id()));
        assert!(!is_downloading(&tools));
        fs::create_dir_all(tools.join("new-7")).unwrap();
        fs::create_dir_all(tools.join("cmake-4.5.2")).unwrap();
        assert!(!is_downloading(&tools));
        let lock = File::create(tools.join("new-7").join(LOCK)).unwrap();
        assert!(!is_downloading(&tools));
        lock.try_lock().unwrap();
        assert!(is_downloading(&tools));
        // The program has ended, and its folder is still there.
        drop(lock);
        assert!(!is_downloading(&tools));
        fs::remove_dir_all(&tools).unwrap();
    }

    #[test]
    fn finds_what_was_downloaded() {
        let tools = std::env::temp_dir().join(format!("mywc-test-tools-{}", std::process::id()));
        for name in ["cmake-4.5.2", "cmake-3.30.0", "ninja-1.13.2", "new-7", "cmake"] {
            fs::create_dir_all(tools.join(name)).unwrap();
        }
        let mut found = CMAKE.downloaded(&tools);
        found.sort();
        let folders = [([3, 30, 0], "cmake-3.30.0"), ([4, 5, 2], "cmake-4.5.2")];
        assert_eq!(found, folders.map(|(version, name)| (version, tools.join(name))));
        fs::remove_dir_all(&tools).unwrap();
    }
}
