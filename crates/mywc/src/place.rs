//! Folders in which a build fails although nothing is wrong with the code: too long, on a
//! network path, in a cloud that can't be reached, or without a folder for temporary files. GCC
//! and CMake only show what follows from that, so mywc names the reason.

use std::collections::VecDeque;
use std::ffi::OsString;
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};

use crate::win;

/// What Windows allows for a file together with its folder, unless long paths are turned on.
const LONGEST: usize = 259;

/// A folder with a longer path has hardly any room for file names.
const LONG_FOLDER: usize = LONGEST - 19;

/// CMake's own files are up to about this much deeper than the project's folder.
const CMAKE_NEEDS: usize = 110;

/// The same for the headers of GCC, below our own folder. gcc names them with a detour:
/// toolchain/bin/../lib/gcc/x86_64-w64-mingw32/16.2.0/../../../../include/...
const HEADERS_NEED: usize = 130;

/// The longest path that Windows itself can handle for the folder for temporary files.
const LONGEST_TEMP: usize = 260;

/// After a failed build, mywc looks at this many files and folders at most.
const MOST_ENTRIES: usize = 5000;

/// It may fetch a file from the cloud then, but only a small one.
const SMALL: u64 = 1 << 20;

/// The length of a path as Windows counts it.
fn length(path: &Path) -> usize {
    path.to_string_lossy().encode_utf16().count()
}

/// Before gcc starts: whether it would hang because of the folder for temporary files.
///
/// With long paths on, Windows' own GetTempPath never returns if TMP is longer than
/// LONGEST_TEMP (seen in Windows 11 builds 26100 and 26300). With long paths off, it takes
/// another folder. GCC calls it, and so does std::env::temp_dir, so this must come first.
pub fn endless_temp() -> Option<String> {
    let value = |name| std::env::var_os(name).filter(|folder| !folder.is_empty());
    let (name, folder) = ["TMP", "TEMP"].into_iter().find_map(|n| Some((n, value(n)?)))?;
    is_endless(name, Path::new(&folder))
}

fn is_endless(name: &str, folder: &Path) -> Option<String> {
    let text = folder.to_string_lossy();
    let length = length(Path::new(text.trim_end_matches(['\\', '/'])));
    (length > LONGEST_TEMP && win::long_paths_are_on()).then(|| {
        format!(
            "the path of the folder for temporary files has {length} characters:\n  {text}\n\
             Windows can't handle more than {LONGEST_TEMP} there, and GCC would wait forever. The \
             variable {name} names this folder. Give {name} a shorter one."
        )
    })
}

/// Why programs can't write temporary files, if they can't. GCC then ends like a program that
/// crashed.
pub fn temp_problem() -> Option<String> {
    if let Some(reason) = endless_temp() {
        return Some(reason);
    }
    let folder = std::env::temp_dir();
    let probe = folder.join(format!("mywc-{}.tmp", std::process::id()));
    let error = match File::create(&probe) {
        Ok(_) => {
            let _ = fs::remove_file(&probe);
            return None;
        }
        Err(e) => e,
    };
    let what = match folder.is_dir() {
        true => format!("can't write to the folder for temporary files: {error}"),
        false => "the folder for temporary files isn't there".into(),
    };
    Some(format!(
        "{what}\n  {}\nThe variable TMP names this folder. Give TMP a folder that you can write to.",
        folder.display()
    ))
}

/// After gcc has failed: says so if a file or folder of its command line, the current folder or
/// the one for temporary files has a path that is too long for it.
pub fn too_long(args: &[OsString]) -> Option<String> {
    if win::long_paths_are_on() {
        return None;
    }
    let mut paths: Vec<PathBuf> = std::env::current_dir().into_iter().collect();
    paths.push(std::env::temp_dir());
    for arg in args {
        let text = arg.to_string_lossy();
        let text = ["-I", "-L", "-B", "-specs="]
            .iter()
            .find_map(|o| text.strip_prefix(o))
            .unwrap_or(&text);
        let Ok(path) = std::path::absolute(text) else { continue };
        // Not every argument is a file: some are values of options.
        let place = path.parent().is_some_and(Path::is_dir) && text.contains(['/', '\\']);
        if !text.starts_with('-') && (place || path.exists()) {
            paths.push(path);
        }
    }
    let path = paths.into_iter().max_by_key(|path| length(path))?;
    let folder = if path.is_dir() { &path } else { path.parent()? };
    if length(&path) <= LONGEST && length(folder) <= LONG_FOLDER {
        return None;
    }
    Some(format!(
        "this path has {} characters:\n  {}\nWindows normally allows {LONGEST} for a file \
         together with its folder. For longer ones, GCC says \"No such file or directory\", \
         although they are there. A shorter folder or name helps.",
        length(&path),
        path.display()
    ))
}

/// Before a build: why Windows can't fetch the first of these files that is only in the cloud, if
/// it can't. GCC says "Invalid argument" then, and CMake takes the file for an empty one. If one
/// file can be fetched, the others can be too.
pub fn not_fetched(files: impl IntoIterator<Item = PathBuf>) -> Option<String> {
    let file = files.into_iter().find(|file| win::is_online_only(file))?;
    let error = File::open(&file).and_then(|mut open| open.read(&mut [0])).err()?;
    Some(format!(
        "{} is only in the cloud, and Windows can't get it now: {error}\nIf it is in OneDrive, check \
         that OneDrive is running and that there is an internet connection. To have all files on \
         this PC, right-click their folder and choose \"Always keep on this device\".",
        file.display()
    ))
}

/// The same for the files that gcc gets by name.
pub fn sources_not_fetched(args: &[OsString]) -> Option<String> {
    not_fetched(named_files(args))
}

/// After gcc has failed: the same for what is next to its files, for example headers.
pub fn headers_not_fetched(args: &[OsString]) -> Option<String> {
    let includes =
        args.iter().filter_map(|arg| arg.to_str()?.strip_prefix("-I").map(PathBuf::from));
    let next_to = named_files(args).into_iter().filter_map(|file| match file.parent()? {
        here if here.as_os_str().is_empty() => Some(PathBuf::from(".")),
        folder => Some(folder.to_path_buf()),
    });
    // What was built before isn't the reason, and its name would only confuse.
    let built = |file: &PathBuf| {
        file.extension().is_some_and(|end| ["exe", "dll", "o", "obj"].iter().any(|b| end == *b))
    };
    not_fetched(small_files(next_to.chain(includes).collect()).into_iter().filter(|f| !built(f)))
}

/// After a project's build has failed: the same for all its files.
pub fn project_not_fetched(folder: &Path) -> Option<String> {
    not_fetched(small_files([folder.to_path_buf()].into()))
}

/// The files of a command line, without the one that gcc writes.
fn named_files(args: &[OsString]) -> Vec<PathBuf> {
    let written = args.iter().position(|arg| arg == "-o").map(|at| at + 1);
    let named = args.iter().enumerate().filter(|(at, _)| Some(*at) != written);
    named.map(|(_, arg)| PathBuf::from(arg)).filter(|file| file.is_file()).collect()
}

/// The small files in these folders and below, the nearest ones first.
fn small_files(mut folders: VecDeque<PathBuf>) -> Vec<PathBuf> {
    let (mut files, mut seen) = (Vec::new(), 0);
    while let Some(folder) = folders.pop_front() {
        for entry in fs::read_dir(folder).into_iter().flatten().flatten() {
            seen += 1;
            if seen > MOST_ENTRIES {
                return files;
            }
            let Ok(about) = entry.metadata() else { continue };
            if about.is_file() && about.len() <= SMALL {
                files.push(entry.path());
            } else if about.is_dir() && !entry.file_name().to_string_lossy().starts_with('.') {
                folders.push_back(entry.path());
            }
        }
    }
    files
}

/// Says so if our own folder is so deep that gcc can't open its own headers.
pub fn deep_install(toolchain: &Path) -> Option<String> {
    let install = toolchain.parent()?;
    (length(install) > LONGEST - HEADERS_NEED && !win::long_paths_are_on()).then(|| {
        format!(
            "the path of the My_W_Compilers folder has {} characters:\n  {}\nIts own files need \
             up to {HEADERS_NEED} more, and Windows normally allows {LONGEST} in all, so GCC \
             can't find some of its headers. Move it to a shorter folder, for example \
             C:\\My_W_Compilers.",
            length(install),
            install.display()
        )
    })
}

/// After CMake has failed: says so if the project's folder has a long path.
pub fn deep_project(folder: &Path) -> Option<String> {
    (length(folder) > LONGEST - CMAKE_NEEDS).then(|| {
        format!(
            "the path of this project has {} characters. CMake and Ninja need up to \
             {CMAKE_NEEDS} more, and Windows normally allows {LONGEST} in all. If that is the \
             reason, move the project to a shorter folder.",
            length(folder)
        )
    })
}

/// Why CMake and Ninja can't build in a folder, if its path already tells.
pub fn cant_build_in(folder: &Path) -> Option<String> {
    let text = folder.to_string_lossy();
    if let Some((share, rest)) = split_share(&text) {
        let quote = if share.contains(' ') { "\"" } else { "" };
        return Some(format!(
            "this project is in a network folder. CMake and Ninja can't build there, because \
             Windows' command prompt only works in folders with a drive letter. This gives it \
             one:\n  net use Z: {quote}{share}{quote}\nThen build in Z:\\{rest}"
        ));
    }
    text.contains(';').then(|| {
        format!(
            "CMake can't build in a folder with a ; in its path, because a ; separates the \
             entries of its lists. Give the folder another name:\n  {text}"
        )
    })
}

/// For the version from the Microsoft Store: Windows hides what it makes directly in the two
/// folders for data of programs, but not what it makes in folders below them.
pub fn note_hidden(made: &Path) {
    if win::package_family().is_none() {
        return;
    }
    let folders =
        ["LOCALAPPDATA", "APPDATA"].map(|name| std::env::var_os(name).unwrap_or_default());
    if let Some(folder) = hidden_in(made, &folders.map(PathBuf::from)) {
        eprintln!(
            "mywc: other programs can't see {}. Windows hides what the version of mywc from the \
             Microsoft Store makes directly in this folder:\n  {}\nA folder below it works, and \
             so does every other place.",
            made.display(),
            folder.display()
        );
    }
}

/// The one of these folders that `made` is directly in.
fn hidden_in<'a>(made: &Path, folders: &'a [PathBuf]) -> Option<&'a PathBuf> {
    let normal = |path: &Path| {
        let text = path.to_string_lossy().replace('/', "\\").to_lowercase();
        text.trim_end_matches('\\').to_string()
    };
    let made = std::path::absolute(made).ok()?;
    let parent = normal(made.parent()?);
    folders.iter().find(|folder| !parent.is_empty() && normal(folder) == parent)
}

/// `\\server\share\a\b` -> `\\server\share` and `a\b`. Nothing for a path with a drive letter.
fn split_share(path: &str) -> Option<(String, String)> {
    let path = path.replace('/', "\\");
    let names = match path.strip_prefix(r"\\?\") {
        Some(rest) => rest.strip_prefix(r"UNC\")?,
        None => path.strip_prefix(r"\\")?,
    };
    let mut names = names.splitn(3, '\\');
    let (server, share) = (names.next()?, names.next()?);
    Some((format!(r"\\{server}\{share}"), names.next().unwrap_or("").into()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn network_folders() {
        let split = |path| split_share(path).map(|(share, rest)| format!("{share} {rest}"));
        assert_eq!(split(r"\\pc\my files\a b\c").unwrap(), r"\\pc\my files a b\c");
        assert_eq!(split(r"\\?\UNC\pc\files\a").unwrap(), r"\\pc\files a");
        assert_eq!(split("//pc/files").unwrap(), r"\\pc\files ");
        for local in [r"C:\a", r"\\?\C:\a", "/home/a"] {
            assert_eq!(split(local), None);
        }
        let text = cant_build_in(Path::new(r"\\pc\my files\app")).unwrap();
        assert!(text.contains("net use Z: \"\\\\pc\\my files\"\n") && text.ends_with(r"Z:\app"));
        assert!(cant_build_in(Path::new(r"C:\a;b\app")).unwrap().contains(r"C:\a;b\app"));
        assert_eq!(cant_build_in(Path::new(r"C:\C# $1 (2) & 50%\app")), None);
    }

    #[cfg(windows)]
    #[test]
    fn only_directly_in_the_folders_for_data() {
        let folders = [PathBuf::from(r"C:\Users\a b\AppData\Local"), PathBuf::new()];
        let hidden = |path: &str| hidden_in(Path::new(path), &folders).is_some();
        assert!(hidden(r"c:\users\A B\appdata\local\x.exe"));
        assert!(hidden("C:/Users/a b/AppData/Local/new"));
        assert!(!hidden(r"C:\Users\a b\AppData\Local\Temp\x.exe"));
        assert!(!hidden(r"C:\Users\a b\AppData\x.exe") && !hidden("x.exe") && !hidden(r"C:\"));
    }

    #[test]
    fn long_paths() {
        assert_eq!(length(Path::new("a\u{11f}\u{1f600}")), 4);
        let folder = |n: usize| PathBuf::from("a".repeat(n));
        assert!(deep_project(&folder(149)).is_none() && deep_project(&folder(150)).is_some());
        let install = |n: usize| deep_install(&folder(n).join("toolchain"));
        assert!(install(129).is_none() && install(130).is_some() != win::long_paths_are_on());
        let endless = |n: usize| is_endless("TMP", &folder(n).join(""));
        assert!(endless(260).is_none() && endless(261).is_some() == win::long_paths_are_on());
    }

    #[test]
    fn files_that_may_be_in_the_cloud() {
        let base = std::env::temp_dir().join(format!("mywc-cloud-{}", std::process::id()));
        for folder in ["near/deep", ".git"] {
            fs::create_dir_all(base.join(folder)).unwrap();
        }
        for file in ["near/deep/b.h", "near/a.h", "main.c", ".git/config"] {
            fs::write(base.join(file), "x").unwrap();
        }
        File::create(base.join("film")).and_then(|film| film.set_len(SMALL + 1)).unwrap();
        let found = small_files([base.clone()].into());
        let wanted = ["main.c", "near/a.h", "near/deep/b.h"].map(|file| base.join(file));
        assert_eq!(found, wanted);
        let arg = |file: &str| base.join(file).into_os_string();
        let args = ["-O2".into(), arg("main.c"), "-o".into(), arg("film"), arg("missing.c")];
        assert_eq!(named_files(&args), [base.join("main.c")]);
        assert_eq!(headers_not_fetched(&args).or(project_not_fetched(&base)), None);
        fs::remove_dir_all(&base).unwrap();
    }

    #[test]
    fn the_folder_of_the_tests_is_fine() {
        assert_eq!(temp_problem(), None);
        assert_eq!(too_long(&["-O2".into(), "main.c".into(), "x".repeat(300).into()]), None);
    }
}
