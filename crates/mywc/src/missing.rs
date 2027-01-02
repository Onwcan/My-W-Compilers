//! Files that weren't there during a build, but that would change it. The compiler takes the
//! first header that fits, so a new one in an earlier folder wins over the one that was used.
//! GCC's own list of files names only those that it has read.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::ffi::OsString;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::time::SystemTime;
use std::{fs, io};

/// For each folder, the names that matter. In small letters, because Windows takes `A.h` and
/// `a.h` for the same file.
pub type Names = BTreeMap<PathBuf, BTreeSet<String>>;

/// The names in a folder, in small letters. Nothing if there is no such folder.
fn list(folder: &Path) -> io::Result<Option<HashSet<String>>> {
    match fs::read_dir(or_here(folder)) {
        Ok(entries) => {
            let name = |entry: fs::DirEntry| entry.file_name().to_string_lossy().to_lowercase();
            entries.map(|entry| entry.map(name)).collect::<io::Result<_>>().map(Some)
        }
        Err(e) if matches!(e.kind(), ErrorKind::NotFound | ErrorKind::NotADirectory) => Ok(None),
        Err(e) => Err(e),
    }
}

fn or_here(folder: &Path) -> &Path {
    if folder.as_os_str().is_empty() {
        Path::new(".")
    } else {
        folder
    }
}

/// What is there by now. A folder that can't be read counts too: nobody knows what is in it.
pub fn appeared(names: &Names) -> Vec<PathBuf> {
    let mut found = Vec::new();
    for (folder, wanted) in names {
        match list(folder) {
            Ok(there) => {
                let there = there.unwrap_or_default();
                found.extend(wanted.iter().filter(|n| there.contains(*n)).map(|n| folder.join(n)));
            }
            Err(_) => found.push(folder.clone()),
        }
    }
    found
}

/// Collects the names after a build that began at `started`.
pub struct Search {
    started: SystemTime,
    names: Names,
    lists: HashMap<PathBuf, HashSet<String>>,
    certain: bool,
}

impl Search {
    pub fn new(started: SystemTime) -> Search {
        Search { started, names: Names::new(), lists: HashMap::new(), certain: true }
    }

    /// Looks for a file that the build would have taken from this folder, and notes what is
    /// missing. Returns the file if it is there.
    pub fn look(&mut self, folder: &Path, name: &str) -> Option<PathBuf> {
        let mut place = or_here(folder).to_path_buf();
        // A folder that isn't there counts as a missing name in the one above it.
        while !self.is_folder(&place) {
            let Some(missing) = place.file_name().map(|n| n.to_string_lossy().into_owned()) else {
                self.certain = false; // such as "gone/.."
                return None;
            };
            place = or_here(place.parent().unwrap_or(Path::new(""))).to_path_buf();
            if self.is_folder(&place) {
                self.note(place, &missing);
                return None;
            }
        }
        for part in name.split(['/', '\\']) {
            if !["", ".", ".."].contains(&part) && !self.has(&place, part) {
                self.note(place, part);
                return None;
            }
            place.push(part);
        }
        // Nobody knows whether the build has seen a file that came while it ran.
        let meta = fs::metadata(&place).ok()?;
        if [meta.created(), meta.modified()].iter().flatten().any(|time| *time >= self.started) {
            self.certain = false;
        }
        meta.is_file().then_some(place)
    }

    /// Nothing if it isn't certain that these are all.
    pub fn names(self) -> Option<Names> {
        self.certain.then_some(self.names)
    }

    fn note(&mut self, folder: PathBuf, name: &str) {
        self.names.entry(folder).or_default().insert(name.to_lowercase());
    }

    fn is_folder(&mut self, folder: &Path) -> bool {
        if self.lists.contains_key(folder) {
            return true;
        }
        match list(folder) {
            Ok(Some(names)) => {
                self.lists.insert(folder.into(), names);
                true
            }
            Ok(None) => false,
            Err(_) => {
                self.certain = false;
                false
            }
        }
    }

    fn has(&mut self, folder: &Path, name: &str) -> bool {
        self.is_folder(folder) && self.lists[folder].contains(&name.to_lowercase())
    }
}

/// The files that a finished build has read, as gcc names them.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Used {
    /// The files of the command line, apart from libraries and the like.
    pub sources: Vec<String>,
    /// The user's headers.
    pub headers: Vec<String>,
    /// The toolchain's headers.
    pub ours: Vec<String>,
}

/// Notes the headers that could take the place of those that the build has used. Returns the
/// files that it has only asked about, with `__has_include`. Nothing if the source files don't
/// tell everything that the build has read. `args` have their @files expanded.
pub fn headers(search: &mut Search, args: &[OsString], used: &Used) -> Option<Vec<PathBuf>> {
    let (folders, forced) = search_path(args)?;
    let mut asked = Vec::new();
    let mut found = |search: &mut Search, here: &Path, question: &Question| {
        // Nothing comes before the folder of the file that asks.
        let next = question.quoted.then(|| search.look(here, &question.name)).flatten();
        let others = if next.is_none() { &folders[..] } else { &[] };
        let other: Vec<_> = others.iter().filter_map(|f| search.look(f, &question.name)).collect();
        if question.only_asks {
            asked.extend(next.into_iter().chain(other));
        }
    };
    for name in forced {
        found(search, Path::new(""), &Question { name, quoted: true, only_asks: false });
    }
    let mut places = folders.clone();
    let mut names = BTreeSet::new();
    for file in used.sources.iter().chain(&used.headers).map(Path::new) {
        let here = file.parent().unwrap_or(Path::new(""));
        let (questions, computed) = questions(&fs::read(file).ok()?)?;
        questions.iter().for_each(|question| found(search, here, question));
        if computed {
            // The name came from a macro, but the header is one of those that were used.
            places.push(here.into());
            names.extend(used.headers.iter().flat_map(|header| endings(header)));
        }
    }
    // The toolchain's headers look for each other in the user's folders first.
    for header in &used.ours {
        names.extend(endings(header.rsplit_once("/include/").map_or(&**header, |(_, name)| name)));
    }
    places.sort();
    places.dedup();
    for place in &places {
        for name in &names {
            search.look(place, name);
        }
    }
    Some(asked)
}

/// The user's folders with headers, as far as the command line names them.
pub fn folders(args: &[OsString]) -> Vec<PathBuf> {
    search_path(args).map(|(folders, _)| folders).unwrap_or_default()
}

/// "a/b/c.h" can be meant by "c.h", "b/c.h" and "a/b/c.h".
fn endings(path: &str) -> impl Iterator<Item = &str> {
    let starts = path.match_indices(['/', '\\']).map(|(at, _)| at + 1);
    let all = std::iter::once(0).chain(starts).map(|at| &path[at..]);
    all.filter(|name| !name.is_empty() && !name.contains(':') && !name.starts_with(['/', '\\']))
}

/// The user's folders in which the compiler looks for headers, and the headers that the command
/// line itself includes. Nothing if an option moves the search to places that mywc doesn't know.
fn search_path(args: &[OsString]) -> Option<(Vec<PathBuf>, Vec<String>)> {
    const FOLDERS: &[&str] = &[
        "--include-directory-after",
        "--include-directory",
        "--embed-dir",
        "-idirafter",
        "-isystem",
        "-iquote",
        "-I",
        "-B",
    ];
    const HEADERS: &[&str] = &["--include", "--imacros", "-include", "-imacros"];
    const ELSEWHERE: &[&str] = &[
        "--include-with-prefix",
        "--include-prefix",
        "--sysroot",
        "-isysroot",
        "-iwithprefix",
        "-iprefix",
    ];
    let split = |arg: &OsString| -> Vec<String> {
        let text = arg.to_string_lossy();
        match text.strip_prefix("-Wp,") {
            Some(options) => options.split(',').map(String::from).collect(),
            None => vec![text.into_owned()],
        }
    };
    let mut words = args.iter().flat_map(split).filter(|word| word != "-Xpreprocessor");
    let (mut folders, mut headers) = (Vec::new(), Vec::new());
    while let Some(word) = words.next() {
        let starts = |options: &[&'static str]| {
            options.iter().copied().find(|option| word.starts_with(option))
        };
        if starts(ELSEWHERE).is_some() {
            return None;
        }
        let folder = starts(FOLDERS);
        let Some(option) = folder.or_else(|| starts(HEADERS)) else { continue };
        let mut value = word[option.len()..].to_string();
        if let Some(rest) = value.strip_prefix('=').filter(|_| option.starts_with("--")) {
            value = rest.to_string();
        } else if value.is_empty() {
            value = words.next()?;
        }
        if folder.is_none() {
            headers.push(value);
        } else if value.starts_with('=') || value.starts_with("$SYSROOT") {
            return None;
        } else {
            // GCC takes "include" below the folder of -B.
            folders.push(Path::new(&value).join(if option == "-B" { "include" } else { "" }));
        }
    }
    for name in ["CPATH", "C_INCLUDE_PATH", "CPLUS_INCLUDE_PATH"] {
        let variable = std::env::var_os(name).filter(|value| !value.is_empty());
        folders.extend(variable.iter().flat_map(std::env::split_paths));
    }
    Some((folders, headers))
}

/// A header that a source file wants, or asks about.
#[derive(Debug, PartialEq, Eq)]
struct Question {
    name: String,
    /// `"x.h"` and not `<x.h>`: the compiler looks next to the file first.
    quoted: bool,
    /// Whether the file is there can change the result, although nobody reads it.
    only_asks: bool,
}

/// The headers that a source file names, and whether it has one whose name a macro makes. This
/// also finds those in comments and in parts that aren't compiled, which does no harm. Nothing if
/// the file can read others in a way that GCC doesn't list: with the assembler's own commands.
fn questions(text: &[u8]) -> Option<(Vec<Question>, bool)> {
    let after = |word: &'static [u8]| {
        text.windows(word.len())
            .enumerate()
            .filter(move |(_, part)| part[0] == word[0] && *part == word)
            .map(move |(at, _)| (&text[..at], &text[at + word.len()..]))
    };
    let includes = |rest: &[u8]| {
        let rest = rest.trim_ascii_start();
        rest.starts_with(b"\"") || rest.starts_with(b"\\\"")
    };
    if after(b".incbin").next().is_some() || after(b".include").any(|(_, rest)| includes(rest)) {
        return None;
    }

    let mut questions = Vec::new();
    let mut computed = false;
    for line in text.split(|&c| c == b'\n') {
        let Some(line) = line.trim_ascii_start().strip_prefix(b"#") else { continue };
        let line = line.trim_ascii_start();
        let end = line.iter().position(|c| !c.is_ascii_alphabetic() && *c != b'_');
        let (word, rest) = line.split_at(end.unwrap_or(line.len()));
        if [&b"include"[..], b"include_next", b"import", b"embed"].contains(&word) {
            match name_in(rest, false) {
                Some(question) => questions.push(question),
                None => computed = true,
            }
        }
    }
    for word in [&b"__has_include"[..], b"__has_embed"] {
        for (before, rest) in after(word) {
            let rest = rest.strip_prefix(b"_next").unwrap_or(rest).trim_ascii_start();
            // Not in "#ifdef __has_include" and "#define __has_include(x) 0".
            let Some(rest) = rest.strip_prefix(b"(") else { continue };
            if !before.trim_ascii_end().ends_with(b"define") {
                questions.push(name_in(rest, true)?);
            }
        }
    }
    Some((questions, computed))
}

fn name_in(text: &[u8], only_asks: bool) -> Option<Question> {
    let text = text.trim_ascii_start();
    let quoted = text.first()? == &b'"';
    if !quoted && text[0] != b'<' {
        return None;
    }
    let end = text[1..].iter().position(|&c| c == if quoted { b'"' } else { b'>' })?;
    let name = String::from_utf8_lossy(&text[1..=end]).into_owned();
    (!name.contains('\n')).then_some(Question { name, quoted, only_asks })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn os(args: &[&str]) -> Vec<OsString> {
        args.iter().map(OsString::from).collect()
    }

    #[test]
    fn finds_what_a_source_file_asks_for() {
        let text = b"#include \"a.h\"\n  #  include <b/c.h> // x\r\n#include_next <d.h>\n\
            #if defined(__has_include) && __has_include ( \"e.h\" )\n#embed \"f.bin\" limit(3)\n\
            #ifndef __has_include\n#  define __has_include(x) 0\n#endif\nint include = 1;";
        let (found, computed) = questions(text).unwrap();
        let found: Vec<_> = found.iter().map(|q| (&*q.name, q.quoted, q.only_asks)).collect();
        assert_eq!(
            found,
            [
                ("a.h", true, false),
                ("b/c.h", false, false),
                ("d.h", false, false),
                ("f.bin", true, false),
                ("e.h", true, true)
            ]
        );
        assert!(!computed);
        assert!(questions(b"#include NAME\n").unwrap().1);
        assert!(questions(b"x.include(1); y.include (\"z\");").is_some());
        // The compiler doesn't say which files these read.
        for unknown in [
            &b"__asm__(\".incbin \\\"data.bin\\\"\");"[..],
            b" .include \"more.s\"\n",
            b"__asm__(\".include \\\"more.s\\\"\");",
            b"#define HAS(x) __has_include(x)\n",
        ] {
            assert_eq!(questions(unknown), None);
        }
    }

    #[test]
    fn finds_the_folders_with_headers() {
        let (folders, headers) = search_path(&os(&[
            "main.c",
            "-Ia",
            "-I",
            "b",
            "-iquote",
            "c",
            "-isystemd",
            "-Wp,-Ie,-DX",
            "-Bf",
            "--include-directory=g",
            "--embed-dir=h",
            "-Xpreprocessor",
            "-Ii",
            "-include",
            "x.h",
            "-O2",
        ]))
        .unwrap();
        let expected = ["a", "b", "c", "d", "e", "f/include", "g", "h", "i"].map(PathBuf::from);
        assert_eq!(folders[..9], expected);
        assert_eq!(headers, ["x.h"]);
        for unknown in ["--sysroot=x", "-isysroot", "-iwithprefixbefore", "-I=x", "-I"] {
            assert_eq!(search_path(&os(&[unknown])), None, "{unknown}");
        }
        assert_eq!(endings("C:/a/b.h").collect::<Vec<_>>(), ["a/b.h", "b.h"]);
    }

    #[test]
    fn notices_new_headers() {
        let temp =
            std::env::temp_dir().join(format!("mywc-test-new-headers-{}", std::process::id()));
        let _ = fs::remove_dir_all(&temp);
        let [src, early, late] = ["src", "early", "late"].map(|name| temp.join(name));
        for folder in [&src, &early, &late.join("sub")] {
            fs::create_dir_all(folder).unwrap();
        }
        let main = src.join("main.c");
        let text = "#include \"a.h\"\n#include <sub/b.h>\n#if __has_include(\"c.h\")\n#endif";
        fs::write(&main, text).unwrap();
        for name in ["a.h", "sub/b.h", "c.h"] {
            fs::write(late.join(name), "").unwrap();
        }
        let started = SystemTime::now() + std::time::Duration::from_secs(5);
        let args: Vec<OsString> = [&early, &temp.join("no/such"), &late]
            .iter()
            .flat_map(|folder| [OsString::from("-I"), folder.as_os_str().to_owned()])
            .collect();
        let text = |path: PathBuf| path.to_str().unwrap().replace('\\', "/");
        let used = Used {
            sources: vec![text(main)],
            headers: vec![text(late.join("a.h")), text(late.join("sub/b.h"))],
            ours: vec!["C:/tc/include/sys/Types.h".into()],
        };
        let mut search = Search::new(started);
        let asked = headers(&mut search, &args, &used).unwrap();
        assert_eq!(asked, [late.join("c.h")]);
        let names = search.names().unwrap();
        assert_eq!(appeared(&names), Vec::<PathBuf>::new());

        // Each of these would change the program, in the order of the folders.
        for (file, name) in [
            (early.join("A.h"), early.join("a.h")),
            (early.join("sub"), early.join("sub")),
            (early.join("types.h"), early.join("types.h")),
            (late.join("sys"), late.join("sys")),
            (src.join("c.h"), src.join("c.h")),
            (temp.join("no"), temp.join("no")),
        ] {
            fs::write(&file, "").unwrap();
            assert_eq!(appeared(&names), [name]);
            fs::remove_file(&file).unwrap();
        }
        // These wouldn't: nobody asks for the first two there, and <> doesn't look next to the file.
        for file in [early.join("main.c"), early.join("b.c"), src.join("sub")] {
            fs::write(&file, "").unwrap();
            assert_eq!(appeared(&names), Vec::<PathBuf>::new(), "{}", file.display());
        }
        // It came while the build ran.
        let mut search = Search::new(SystemTime::UNIX_EPOCH);
        assert!(search.look(&late, "a.h").is_some() && search.names().is_none());
        fs::remove_dir_all(&temp).unwrap();
    }
}
