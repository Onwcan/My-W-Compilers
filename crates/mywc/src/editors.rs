//! A way to the compiler for editors, if mywc comes from the Microsoft Store.
//!
//! An editor asks the compiler for its headers, and VS Code first looks for it as a file. The
//! commands of a package don't look like files to it. The package itself is in a folder with the
//! version in its name, and of its programs, Windows lets others start only mywc.exe. So mywc
//! keeps a link to the package in its own folder, and editors start mywc.exe through it.

use std::io;
use std::path::{Path, PathBuf};

use crate::toolchain::plain;
use crate::{cache, win};

const LINK: &str = "app";

/// The path of mywc.exe below the link.
const MYWC: &str = r"bin\mywc.exe";

/// At every start, because an update brings a new folder. Only editors need the link, so mywc
/// goes on if this fails.
pub fn refresh() {
    if win::package_family().is_none() {
        return;
    }
    let exe = std::env::current_exe().and_then(std::fs::canonicalize).map(plain);
    if let (Ok(exe), Ok(home)) = (exe, cache::home()) {
        if let Some(app) = exe.parent().and_then(Path::parent) {
            let _ = lead(&home.join(LINK), app);
        }
    }
}

/// Makes `link` lead to the folder `target`.
fn lead(link: &Path, target: &Path) -> io::Result<()> {
    if std::fs::read_link(link).is_ok_and(|old| plain(old) == target) {
        return Ok(());
    }
    if let Some(folder) = link.parent() {
        std::fs::create_dir_all(folder)?;
    }
    // This deletes the old link and nothing behind it, and no folder that has files in it.
    let _ = std::fs::remove_dir(link);
    win::link_folder(link, target)
}

/// The compiler that editors can start, or nothing if they can start gcc itself.
pub fn compiler() -> Option<PathBuf> {
    win::package_family()?;
    Some(cache::home().ok()?.join(LINK).join(MYWC))
}

/// VS Code's settings with a compiler that it can start. They must fit every PC, so they name no
/// user.
pub fn in_settings(text: &str) -> String {
    settings_for(win::package_family(), text)
}

fn settings_for(package: Option<String>, text: &str) -> String {
    if package.is_none() {
        return text.into();
    }
    let folder = cache::home_in("${env:LOCALAPPDATA}".into(), package);
    let path = folder.join(LINK).join(MYWC).to_string_lossy().replace('/', r"\");
    let note = "// For mywc from the Microsoft Store. For the others: \"mywc.exe\"";
    let setting = format!("{note}\n      \"compilerPath\": \"{}\"", path.replace('\\', r"\\"));
    text.replace(r#""compilerPath": "mywc.exe""#, &setting)
}

/// Puts the compiler that editors can start into CMake's list of commands.
pub fn name_compiler(commands: &str, bin: &Path, compiler: &Path) -> String {
    let json = |path: &Path| path.to_string_lossy().replace('\\', r"\\");
    ["gcc.exe", "g++.exe"].iter().fold(commands.into(), |text: String, name| {
        text.replace(&json(&bin.join(name)), &json(compiler))
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn settings_name_no_user() {
        let text = include_str!("vscode/c_cpp_properties.json");
        assert_eq!(settings_for(None, text), text);
        let store = settings_for(Some("A.B_c".into()), text);
        let path =
            r"${env:LOCALAPPDATA}\\Packages\\A.B_c\\LocalCache\\My_W_Compilers\\app\\bin\\mywc.exe";
        assert!(store.contains(&format!("\n      \"compilerPath\": \"{path}\",\n")), "{store}");
    }

    #[test]
    fn commands_get_another_compiler() {
        let bin = Path::new("bin");
        let old = |name| bin.join(name).to_string_lossy().replace('\\', r"\\");
        let (c, cpp, rc) = (old("gcc.exe"), old("g++.exe"), old("windres.exe"));
        let text = format!(r#"[{{"command": "\"{c}\" -c a.c"}}, {{"command": "{cpp} {rc}"}}]"#);
        let new = name_compiler(&text, bin, Path::new(r"D:\a b\mywc.exe"));
        let mywc = r"D:\\a b\\mywc.exe";
        let right =
            format!(r#"[{{"command": "\"{mywc}\" -c a.c"}}, {{"command": "{mywc} {rc}"}}]"#);
        assert_eq!(new, right);
    }

    #[cfg(windows)]
    #[test]
    fn the_link_follows_the_package() {
        let folder = std::env::temp_dir().join(format!("mywc-test-link-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        let link = folder.join("home").join("app");
        for version in ["1 x", "2 x"] {
            let app = folder.join(version);
            std::fs::create_dir_all(&app).unwrap();
            std::fs::write(app.join("version"), version).unwrap();
            lead(&link, &app).unwrap();
            lead(&link, &app).unwrap(); // nothing to do
            assert_eq!(std::fs::read_to_string(link.join("version")).unwrap(), version);
        }
        assert!(folder.join("1 x").join("version").is_file());
        // After an update, the old package is gone.
        std::fs::remove_dir_all(folder.join("2 x")).unwrap();
        assert!(!link.join("version").exists());
        lead(&link, &folder.join("1 x")).unwrap();
        assert!(link.join("version").is_file());
        // A folder with files in it isn't ours.
        let other = folder.join("other");
        std::fs::create_dir_all(other.join("file")).unwrap();
        assert!(lead(&other, &folder.join("1 x")).is_err() && other.join("file").is_dir());
        std::fs::remove_dir(&link).unwrap();
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
