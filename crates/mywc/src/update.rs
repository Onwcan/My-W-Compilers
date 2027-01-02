//! `mywc update`, and the notice that a new version is out. Only this and `mywc tools` use the
//! internet. PRIVACY.md describes what is sent; keep it right.

use std::ffi::OsString;
use std::fmt;
use std::fs;
use std::io::IsTerminal;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, SystemTime};

use crate::args::Result;
use crate::json::Json;
use crate::{cache, sha256, win};

pub const REPOSITORY: &str = "Onwcan/My-W-Compilers";
/// The signed version, for PCs where Smart App Control is on.
pub const STORE_PAGE: &str = "https://apps.microsoft.com/detail/9NZC81PBCH2B";
const DAY: Duration = Duration::from_secs(24 * 3600);

/// Empty. Its time says when mywc asked for the last time.
const ASKED: &str = "update-check";
/// Empty. If it is there, mywc never asks by itself. The installer writes it too.
const OFF: &str = "update-check-off";
/// GitHub's answer, until a command has read it.
const ANSWER: &str = "releases.json";
/// The folder for `mywc update`.
const DOWNLOADS: &str = "update";

/// Only for our tests: the port of a server on this PC that takes the place of GitHub.
const TEST_SERVER: &str = "MYWC_TEST_SERVER";

#[derive(Debug, PartialEq, Eq, PartialOrd, Ord, Clone, Copy)]
struct Version([u32; 3]);

impl Version {
    /// Only full versions: "0.2.0" or "v0.2.0".
    fn parse(text: &str) -> Option<Version> {
        let mut parts = text.strip_prefix('v').unwrap_or(text).split('.');
        let mut next = || {
            let part = parts.next()?;
            part.bytes().all(|b| b.is_ascii_digit()).then(|| part.parse().ok())?
        };
        let version = Version([next()?, next()?, next()?]);
        parts.next().is_none().then_some(version)
    }

    fn own() -> Version {
        Version::parse(env!("CARGO_PKG_VERSION")).unwrap_or(Version([0; 3]))
    }

    fn installer(self) -> String {
        format!("My_W_Compilers-{self}-x64-setup.exe")
    }
}

impl fmt::Display for Version {
    fn fmt(&self, f: &mut fmt::Formatter) -> fmt::Result {
        let Version([major, minor, patch]) = self;
        write!(f, "{major}.{minor}.{patch}")
    }
}

#[derive(Debug, PartialEq, Eq)]
struct Release {
    version: Version,
    /// The SHA-256 of its installer, if it has one.
    sha256: Option<String>,
}

/// The newest version in GitHub's list of releases, if the list is complete. The versions
/// before 1.0 are all previews; from then on, previews don't count.
fn newest(list: &str) -> Option<Option<Release>> {
    let list = Json::parse(list)?;
    let is = |r: &Json, name: &str| r.get(name) == Some(&Json::Truth(true));
    let releases = list.list().iter().filter(|r| !is(r, "draft")).filter_map(|release| {
        let version = Version::parse(release.get("tag_name")?.text()?)?;
        if is(release, "prerelease") && version.0[0] > 0 {
            return None;
        }
        let files = release.get("assets").map(Json::list).unwrap_or_default();
        let name = version.installer();
        let sha256 = files
            .iter()
            .find(|f| f.get("name").and_then(Json::text) == Some(&name))
            .and_then(|f| f.get("digest")?.text()?.strip_prefix("sha256:"))
            .map(str::to_ascii_lowercase);
        Some(Release { version, sha256 })
    });
    Some(releases.max_by_key(|r| r.version))
}

fn test_server() -> Option<u16> {
    std::env::var(TEST_SERVER).ok()?.parse().ok()
}

/// curl.exe is part of Windows. `real` is GitHub's address, for the tests.
fn curl(real: &str, path: &str, file: &Path, more: &[&str]) -> (PathBuf, Vec<OsString>) {
    let (server, protocol) = match test_server() {
        Some(port) => (format!("http://127.0.0.1:{port}"), "=http"),
        None => (real.to_string(), "=https"),
    };
    // -q: the user's own settings for curl could change what it does. -A: curl would send
    // its version, and GitHub wants a name.
    let mut args: Vec<OsString> =
        ["-q", "-f", "-L", "-A", "mywc", "--proto", protocol, "--max-redirs", "5"]
            .iter()
            .chain(more)
            .map(OsString::from)
            .collect();
    args.extend(["--connect-timeout".into(), "10".into(), "-o".into(), file.into()]);
    args.push(format!("{server}{path}").into());
    (win::system_program("curl.exe"), args)
}

/// curl for the list of releases.
fn ask(answer: &Path, more: &[&str]) -> (PathBuf, Vec<OsString>) {
    let more = [&["--max-time", "30", "--max-filesize", "4M"], more].concat();
    let path = format!("/repos/{REPOSITORY}/releases?per_page=20");
    curl("https://api.github.com", &path, answer, &more)
}

/// Notes that mywc asks now. Only then it may ask. The time is set separately, because
/// Windows keeps the old time of an empty file when it is written empty again.
fn note_question(asked: &Path) -> bool {
    fs::File::create(asked).and_then(|file| file.set_modified(SystemTime::now())).is_ok()
}

/// Whether the last question is less than a day old. A time in the future, from a wrong
/// clock, counts as long ago.
fn asked_today(asked: &Path) -> bool {
    let time = fs::metadata(asked).and_then(|m| m.modified());
    time.is_ok_and(|time| time.elapsed().is_ok_and(|age| age < DAY))
}

/// After a command of the user: says that a new version is out, or asks GitHub, at most
/// once a day. Asking happens in the background, so the answer is for a later command.
pub fn notice() {
    // Nobody reads this in a script, an editor or a CI run.
    let watched = std::io::stderr().is_terminal() && std::env::var_os("CI").is_none();
    if (!watched && test_server().is_none()) || win::package_family().is_some() {
        return;
    }
    let Ok(folder) = cache::home() else { return };
    let asked = folder.join(ASKED);
    if folder.join(OFF).exists() {
        return;
    }
    if !asked.exists() {
        // The first question waits for a day, so that there is time to say no.
        let _ = fs::create_dir_all(&folder);
        if note_question(&asked) {
            eprintln!(
                "\nmywc: Once a day, mywc asks GitHub whether there is a new version, and only \
                 tells you.\nIt sends nothing about you or your programs. To turn this off: mywc \
                 update off"
            );
        }
        return;
    }
    let answer = folder.join(ANSWER);
    if let Some(release) = fs::read_to_string(&answer).ok().and_then(|list| newest(&list)) {
        let _ = fs::remove_file(&answer);
        if let Some(version) = release.map(|r| r.version).filter(|v| *v > Version::own()) {
            eprintln!(
                "\nmywc: version {version} is out; this is {}. To install it: mywc update",
                Version::own()
            );
        }
        return;
    }
    if !asked_today(&asked) && note_question(&asked) {
        let _ = fs::remove_dir_all(folder.join(DOWNLOADS));
        let (curl, args) = ask(&answer, &["-s"]);
        let _ = win::start_apart(&curl, &args);
    }
}

/// Whether mywc looks for new versions by itself. Nothing in a package, where the Store
/// does it.
pub fn looks_by_itself() -> Option<bool> {
    let off = cache::home().ok()?.join(OFF);
    win::package_family().is_none().then(|| !off.exists())
}

pub fn update(args: &[OsString]) -> Result<i32> {
    if win::package_family().is_some() {
        println!("This mywc comes from the Microsoft Store, which keeps it up to date.");
        return Ok(0);
    }
    let folder = cache::home()?;
    match args.iter().map(|a| a.to_str()).collect::<Vec<_>>()[..] {
        [] => install(&folder.join(DOWNLOADS)),
        [Some("off")] => {
            let _ = fs::create_dir_all(&folder);
            fs::write(folder.join(OFF), "")
                .map_err(|e| format!("can't write to {}: {e}", folder.display()))?;
            println!("mywc doesn't look for new versions any more. \"mywc update\" still works.");
            Ok(0)
        }
        [Some("on")] => {
            let off = folder.join(OFF);
            if off.exists() {
                fs::remove_file(&off)
                    .map_err(|e| format!("can't delete {}: {e}", off.display()))?;
            }
            println!(
                "Once a day, mywc asks GitHub whether there is a new version. It only tells you, \
                 and\ninstalls nothing by itself."
            );
            Ok(0)
        }
        _ => Err("update takes only \"on\" or \"off\": whether mywc looks for new versions by \
                  itself. Without them, it installs the newest version"
            .into()),
    }
}

/// curl's exit code when it can't write what it downloads.
const CURL_CANT_WRITE: i32 = 23;

/// Runs curl in the terminal. It prints its own errors. `page`: where a browser finds the file.
fn download((program, args): (PathBuf, Vec<OsString>), what: &str, page: &str) -> Result<()> {
    let status = Command::new(&program)
        .args(args)
        .status()
        .map_err(|e| format!("can't start {}: {e}", program.display()))?;
    if status.success() {
        return Ok(());
    }
    if status.code() == Some(CURL_CANT_WRITE) {
        return Err(format!(
            "can't save {what}, so nothing was changed. Is the disk full? mywc keeps downloads in \
             {}",
            cache::home()?.display()
        ));
    }
    Err(format!(
        "can't download {what}, so nothing was changed. Is this PC online? After error 403, \
         GitHub wants a break of up to an hour. You can also use the browser: {page}"
    ))
}

/// Downloads a large file from GitHub and checks that it is the right one.
pub fn fetch(path: &str, file: &Path, sha256: &str, what: &str, page: &str) -> Result<()> {
    let progress = if std::io::stderr().is_terminal() { "--progress-bar" } else { "-sS" };
    let limits = [progress, "--max-filesize", "1G", "--speed-limit", "1000", "--speed-time", "30"];
    download(curl("https://github.com", path, file, &limits), what, page)?;
    let data = fs::read(file).map_err(|e| format!("can't read {}: {e}", file.display()))?;
    if sha256::hex(&data) != sha256 {
        let _ = fs::remove_file(file);
        return Err(format!(
            "what was downloaded isn't {what} (its SHA-256 is different), so mywc deleted it and \
             changed nothing. Try again later"
        ));
    }
    Ok(())
}

fn install(downloads: &Path) -> Result<i32> {
    // What an older update left behind.
    let _ = fs::remove_dir_all(downloads);
    fs::create_dir_all(downloads)
        .map_err(|e| format!("can't create the folder {}: {e}", downloads.display()))?;
    let answer = downloads.join(ANSWER);
    let releases = format!("https://github.com/{REPOSITORY}/releases");
    download(ask(&answer, &["-sS"]), "the list of versions", &releases)?;
    let list = fs::read_to_string(&answer).ok().and_then(|list| newest(&list));
    let release = list.ok_or("GitHub's list of versions isn't readable; try again later")?;

    let own = Version::own();
    let Some(Release { version, sha256 }) = release.filter(|r| r.version > own) else {
        println!("mywc {own} is the newest version.");
        return Ok(0);
    };
    let page = format!("https://github.com/{REPOSITORY}/releases/tag/v{version}");
    let exe = std::env::current_exe().unwrap_or_default();
    let installed = exe.ancestors().nth(2).map(|root| root.join("share/installed-files.txt"));
    if !installed.is_some_and(|list| list.is_file()) {
        println!(
            "Version {version} is out; this is {own}. This copy comes from the zip, and mywc \
             updates only\nwhat its installer has installed. Get the new version here:\n{page}"
        );
        return Ok(0);
    }
    let sha256 = sha256.ok_or_else(|| {
        format!("version {version} is out, but it has no installer that mywc can check: {page}")
    })?;

    println!("Downloading version {version}; this is {own}.");
    let setup = downloads.join(version.installer());
    let path = format!("/{REPOSITORY}/releases/download/v{version}/{}", version.installer());
    fetch(&path, &setup, &sha256, "the installer that GitHub describes", &page)?;
    win::mark_as_download(&setup, &page);

    // /SILENT shows the progress and asks only if there is a problem. The installer must not
    // close programs that are running: it asks the user to do that.
    let options = ["/SILENT", "/NORESTART", "/NOCLOSEAPPLICATIONS"].map(OsString::from);
    let mut log = OsString::from("/LOG=");
    log.push(downloads.join("setup.log"));
    let options = [&options[..], &[log]].concat();
    if let Err(e) = win::start_apart(&setup, &options) {
        let _ = fs::remove_file(&setup);
        if e.raw_os_error() == Some(win::ERROR_BLOCKED) {
            return Err(format!(
                "Smart App Control blocked the installer of version {version}, because it isn't \
                 signed. Nothing was changed, and this version still works. The version in the \
                 Microsoft Store is signed: {STORE_PAGE}"
            ));
        }
        return Err(format!("can't start the installer: {e}"));
    }
    println!(
        "The installer runs in its own window now. When that is gone, mywc is version {version}."
    );
    Ok(0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn versions() {
        let v = |text: &str| Version::parse(text);
        assert_eq!(v("v0.10.2"), Some(Version([0, 10, 2])));
        assert!(v("0.10.0") > v("v0.9.9") && v("1.0.0") > v("0.99.99"));
        for bad in ["", "v", "1.2", "1.2.3.4", "v1.2.3-rc1", "1..2", "+1.2.3", "1.2.99999999999"] {
            assert_eq!(v(bad), None, "{bad}");
        }
        assert_eq!(Version::own().to_string(), env!("CARGO_PKG_VERSION"));
    }

    #[test]
    fn asks_once_a_day() {
        let file = std::env::temp_dir().join(format!("mywc-asked-{}", std::process::id()));
        assert!(!asked_today(&file) && note_question(&file) && asked_today(&file));
        let set = |time| {
            fs::File::options().write(true).open(&file).unwrap().set_modified(time).unwrap();
        };
        for wrong in [SystemTime::now() - 2 * DAY, SystemTime::now() + 2 * DAY] {
            set(wrong);
            assert!(!asked_today(&file));
            assert!(note_question(&file) && asked_today(&file));
        }
        fs::remove_file(&file).unwrap();
    }

    fn release(tag: &str, more: &str) -> String {
        format!("{{\"tag_name\":\"{tag}\",\"draft\":false,\"prerelease\":false{more}}}")
    }

    #[test]
    fn finds_the_newest_release() {
        let version = |list: &[String]| {
            newest(&format!("[{}]", list.join(","))).unwrap().map(|r| r.version.to_string())
        };
        assert_eq!(version(&[]), None);
        let old = release("v0.1.0", "");
        assert_eq!(
            version(&[old.clone(), release("v0.10.0", ""), release("v0.9.0", "")]),
            Some("0.10.0".into())
        );
        assert_eq!(version(&[old.clone(), release("toolchain-7", "")]), Some("0.1.0".into()));
        let draft = release("v2.0.0", "").replace("\"draft\":false", "\"draft\":true");
        assert_eq!(version(&[draft, old.clone()]), Some("0.1.0".into()));
        let preview = |tag| release(tag, "").replace("\"prerelease\":false", "\"prerelease\":true");
        assert_eq!(version(&[preview("v0.2.0"), old.clone()]), Some("0.2.0".into()));
        assert_eq!(version(&[preview("v2.0.0"), old]), Some("0.1.0".into()));
        assert_eq!(newest("[{\"tag_name\":"), None);
    }

    #[test]
    fn finds_the_hash_of_the_installer() {
        let file =
            |name: &str, digest: &str| format!("{{\"name\":\"{name}\",\"digest\":{digest}}}");
        let sha256 = |files: &[String]| {
            let assets = format!(",\"assets\":[{}]", files.join(","));
            newest(&format!("[{}]", release("v0.3.0", &assets))).unwrap().unwrap().sha256
        };
        let zip = file("My_W_Compilers-0.3.0-x64.zip", "\"sha256:11\"");
        let setup = file("My_W_Compilers-0.3.0-x64-setup.exe", "\"sha256:AB\"");
        assert_eq!(sha256(&[zip.clone(), setup]), Some("ab".into()));
        assert_eq!(sha256(std::slice::from_ref(&zip)), None);
        assert_eq!(sha256(&[zip, file("My_W_Compilers-0.3.0-x64-setup.exe", "null")]), None);
        assert_eq!(sha256(&[file("My_W_Compilers-0.3.0-x64-setup.exe", "\"md5:1\"")]), None);
    }
}
