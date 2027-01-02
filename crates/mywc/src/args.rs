//! Reads gcc-style command lines and adds the My_W_Compilers defaults.

use std::borrow::Cow;
use std::ffi::{OsStr, OsString};
use std::path::{Path, PathBuf};

pub type Result<T> = std::result::Result<T, String>;

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Language {
    C,
    Cpp,
}

/// gcc options whose value is the next argument. Such a value is not an input file.
const TAKES_VALUE: &[&str] = &[
    "-o",
    "-x",
    "-I",
    "-L",
    "-D",
    "-U",
    "-A",
    "-B",
    "-T",
    "-u",
    "-e",
    "-z",
    "-l",
    "-include",
    "-imacros",
    "-isystem",
    "-iquote",
    "-idirafter",
    "-iprefix",
    "-iwithprefix",
    "-iwithprefixbefore",
    "-isysroot",
    "-imultilib",
    "-MF",
    "-MT",
    "-MQ",
    "-Xlinker",
    "-Xassembler",
    "-Xpreprocessor",
    "-aux-info",
    "-dumpbase",
    "-dumpbase-ext",
    "-dumpdir",
    "-wrapper",
    "--param",
    "--output",
    "--include",
    "--sysroot",
    "--entry",
    "-Tdata",
    "-Ttext",
    "-Tbss",
];

/// Options of our own; they start with --mywc- so that they never clash with gcc's.
#[derive(Debug, PartialEq, Eq, Clone)]
pub struct Own {
    pub utf8: bool,
    pub dynamic: bool,
    pub pipe: bool,
    pub stack: Option<u64>,
    pub sign: bool,
    /// The address of a server for time stamps.
    pub timestamp: Option<String>,
}

impl Default for Own {
    fn default() -> Self {
        Own { utf8: true, dynamic: false, pipe: true, stack: None, sign: true, timestamp: None }
    }
}

impl Own {
    /// Takes our own options out of a command line.
    pub fn take(args: Vec<OsString>) -> Result<(Own, Vec<OsString>)> {
        let mut own = Own::default();
        let mut rest = Vec::with_capacity(args.len());
        for arg in args {
            let Some(name) = arg.to_str().and_then(|a| a.strip_prefix("--mywc-")) else {
                rest.push(arg);
                continue;
            };
            match name {
                "no-utf8" => own.utf8 = false,
                "dynamic" => own.dynamic = true,
                "no-pipe" => own.pipe = false,
                "no-sign" => own.sign = false,
                _ => match name.split_once('=') {
                    Some(("stack", size)) => own.stack = Some(parse_size(size)?),
                    Some(("timestamp", url)) => own.timestamp = Some(parse_address(url)?),
                    _ => return Err(format!("unknown option --mywc-{name}")),
                },
            }
        }
        if own.timestamp.is_some() && !own.sign {
            return Err("--mywc-timestamp and --mywc-no-sign don't fit together".into());
        }
        Ok((own, rest))
    }
}

fn parse_address(url: &str) -> Result<String> {
    let host = url.strip_prefix("http://").or(url.strip_prefix("https://"));
    host.filter(|h| !h.is_empty() && !h.starts_with('/')).map(|_| url.to_string()).ok_or_else(
        || format!("--mywc-timestamp={url}: use the address of a server, such as http://..."),
    )
}

/// "8M" -> 8388608. Windows rounds the stack up to 64 KB.
fn parse_size(text: &str) -> Result<u64> {
    let (digits, unit) = match text.trim_end_matches(['b', 'B']) {
        t if t.ends_with(['k', 'K']) => (&t[..t.len() - 1], 1 << 10),
        t if t.ends_with(['m', 'M']) => (&t[..t.len() - 1], 1 << 20),
        t if t.ends_with(['g', 'G']) => (&t[..t.len() - 1], 1 << 30),
        t => (t, 1),
    };
    digits
        .parse::<u64>()
        .ok()
        .and_then(|n| n.checked_mul(unit))
        .filter(|n| (1 << 16..=1 << 36).contains(n))
        .ok_or_else(|| format!("--mywc-stack={text}: use a size from 64K to 64G, such as 8M"))
}

/// The arguments with every @file replaced by its contents, as gcc reads them. Only used
/// to look at the command line; gcc gets the original.
pub fn expand_files(args: &[OsString]) -> Vec<OsString> {
    fn expand(args: Vec<OsString>, depth: u32, out: &mut Vec<OsString>) {
        for arg in args {
            let file = arg.to_str().and_then(|a| a.strip_prefix('@'));
            match file.filter(|_| depth < 16).and_then(|f| std::fs::read_to_string(f).ok()) {
                Some(text) => expand(split_words(&text), depth + 1, out),
                None => out.push(arg),
            }
        }
    }
    let mut out = Vec::new();
    expand(args.to_vec(), 0, &mut out);
    out
}

/// Splits the contents of an @file: quotes group, a backslash escapes one character.
fn split_words(text: &str) -> Vec<OsString> {
    let mut words = Vec::new();
    let mut word: Option<String> = None;
    let mut quote = None;
    let mut chars = text.chars();
    while let Some(c) = chars.next() {
        match (c, quote) {
            ('\\', _) => word.get_or_insert_with(String::new).extend(chars.next()),
            (c, Some(q)) if c == q => quote = None,
            ('"' | '\'', None) => {
                quote = Some(c);
                word.get_or_insert_with(String::new);
            }
            (c, None) if c.is_whitespace() => words.extend(word.take().map(OsString::from)),
            (c, _) => word.get_or_insert_with(String::new).push(c),
        }
    }
    words.extend(word.map(OsString::from));
    words
}

/// Positions of the input files (sources, objects, libraries) in a gcc command line.
pub fn input_positions(args: &[OsString]) -> Vec<usize> {
    let mut found = Vec::new();
    let mut skip = false;
    for (i, arg) in args.iter().enumerate() {
        let text = arg.to_string_lossy();
        if std::mem::take(&mut skip) {
            continue;
        }
        if TAKES_VALUE.contains(&&*text) {
            skip = true;
        } else if !text.starts_with('-') && !text.starts_with('@') {
            found.push(i);
        }
    }
    found
}

fn extension(path: &OsStr) -> &str {
    Path::new(path).extension().and_then(OsStr::to_str).unwrap_or("")
}

fn is_cpp_source(path: &OsStr) -> bool {
    // gcc's list. ".C" with a capital letter is C++ for gcc, on Windows too.
    matches!(
        extension(path),
        "cpp" | "cc" | "cxx" | "c++" | "cp" | "CPP" | "C" | "ii" | "ixx" | "cppm"
    )
}

/// Files that gcc compiles, unlike objects and libraries.
pub fn is_source(path: &OsStr) -> bool {
    is_cpp_source(path) || matches!(extension(path), "c" | "i" | "s" | "S" | "sx")
}

/// Whether an input file describes resources, such as the program's icon.
pub fn has_resources(args: &[OsString]) -> bool {
    let args = expand_files(args);
    input_positions(&args).iter().any(|&i| extension(&args[i]).eq_ignore_ascii_case("rc"))
}

/// `mywc` also builds C++: it needs g++ then, so that the C++ library gets linked.
/// `args` have their @files expanded.
pub fn language(command: Language, args: &[OsString]) -> Language {
    let cpp = input_positions(args).iter().any(|&i| is_cpp_source(&args[i]))
        || args.iter().any(|a| a == "-xc++")
        || args.windows(2).any(|w| w[0] == "-x" && w[1] == "c++");
    if cpp {
        Language::Cpp
    } else {
        command
    }
}

/// g++ takes C files for C++, but `mywc main.cpp util.c` means one file of each, as it does for gcc.
/// So this names the language of the C files. Nothing if there is nothing to name: the files are
/// all of one kind, the user names a language, or the command is mywcpp, which works like g++.
pub fn name_c_files(command: Language, args: &[OsString]) -> Option<Vec<OsString>> {
    let language_of = |path: &OsStr| match extension(path) {
        "c" => Some("c"),
        "i" => Some("cpp-output"), // C that is preprocessed already
        _ => None,
    };
    let has_c =
        |args: &[OsString]| input_positions(args).iter().any(|&i| language_of(&args[i]).is_some());
    let seen = expand_files(args);
    let names_language = |a: &OsString| {
        let text = a.to_string_lossy();
        text.starts_with("-x") || text.starts_with("--language")
    };
    let mixed = has_c(&seen) && language(command, &seen) != command;
    if !mixed || seen.iter().any(names_language) {
        return None;
    }
    // An @file stays as it is, unless it has such a file in it.
    let mut open: Vec<OsString> = Vec::new();
    for arg in args {
        let inside = expand_files(std::slice::from_ref(arg));
        open.extend(if has_c(&inside) { inside } else { vec![arg.clone()] });
    }
    let inputs = input_positions(&open);
    let mut out = Vec::with_capacity(open.len());
    for (i, arg) in open.into_iter().enumerate() {
        let name = language_of(&arg).filter(|_| inputs.binary_search(&i).is_ok());
        out.extend(name.iter().flat_map(|name| ["-x", name]).map(OsString::from));
        out.push(arg);
        out.extend(name.iter().flat_map(|_| ["-x", "none"]).map(OsString::from));
    }
    Some(out)
}

/// Where the files are that get linked into users' programs (`share\link`).
pub struct LinkFiles {
    pub dir: PathBuf,
}

/// The options that every build gets, before the user's own. Anything that matters only
/// for linking an exe is in the specs files, where gcc itself knows what it is doing.
/// `args` have their @files expanded.
pub fn defaults(own: &Own, args: &[OsString], files: &LinkFiles) -> Vec<OsString> {
    let has = |names: &[&str]| args.iter().any(|a| names.iter().any(|n| a == n));
    let mut out: Vec<OsString> = Vec::new();
    // A DLL shares its runtime with the program that loads it: with one runtime each,
    // exceptions and memory can't cross between them.
    if !own.dynamic && !has(&["-shared", "--shared", "-mdll", "-r", "-static", "--static"]) {
        out.push("-static".into());
    }
    // printf with long double and %zu as in the C standard.
    if !args.iter().any(|a| a.to_string_lossy().contains("__USE_MINGW_ANSI_STDIO")) {
        out.push("-D__USE_MINGW_ANSI_STDIO=1".into());
    }
    let option = |name: &str, path: PathBuf| {
        let mut o = OsString::from(name);
        o.push(path);
        o
    };
    if own.utf8 {
        out.push(option("-specs=", files.dir.join("mywc.specs")));
        // The final backslash makes gcc treat it as a folder.
        out.push(option("-B", files.dir.join("utf8").join("")));
    } else {
        out.push(option("-specs=", files.dir.join("mywc-no-utf8.specs")));
    }
    if let Some(size) = own.stack {
        out.push(format!("-Wl,--stack,{size}").into());
    }
    out
}

/// The libraries that every program gets after the user's own files, because GCC doesn't link them
/// by itself on Windows: `std::println`, stack traces and `import std` need the first one, and
/// atomic variables of 16 bytes the second one. A program that uses nothing of them stays the
/// same, byte for byte. `args` have their @files expanded.
pub fn libraries(language: Language, args: &[OsString]) -> Vec<&'static str> {
    const CPP: &str = "-lstdc++exp";
    const ATOMIC: &str = "-latomic";
    let texts: Vec<_> = args.iter().map(|a| a.to_string_lossy()).collect();
    let has = |options: &[&str]| texts.iter().any(|a| options.contains(&&**a));
    // After an option without its value, gcc would take a library for that value.
    let unfinished = texts.last().is_some_and(|a| TAKES_VALUE.contains(&&**a));
    // "-" is source code from the input.
    let has_input = !input_positions(args).is_empty() || has(&["-"]);
    if !links(&texts) || !has_input || unfinished || has(&["-nostdlib", "-nodefaultlibs"]) {
        return Vec::new();
    }
    let mut found = Vec::new();
    if language == Language::Cpp && !has(&[CPP, "-nostdlib++"]) {
        found.push(CPP);
    }
    // GCC has its own option against this library, for the systems where it links it.
    if !has(&[ATOMIC, "-fno-link-libatomic"]) {
        found.push(ATOMIC);
    }
    found
}

/// A DLL comes with an import library, such as libparts.dll.a, or has none at all. gcc finds both
/// by `-lparts`, but with `-static`, which we add, the linker looks only for libparts.a. So this
/// names the right file, unless there is a static library of that name, in the user's folders or
/// in `ours`. `gcc` is the finished command line, `args` the user's own with its @files expanded.
pub fn name_import_libraries(gcc: &mut [OsString], args: &[OsString], ours: &[PathBuf]) {
    if !gcc.iter().any(|a| a == "-static") || args.iter().any(|a| a == "-static") {
        return;
    }
    let mut folders = Vec::new();
    for (i, arg) in args.iter().enumerate() {
        let text = arg.to_string_lossy();
        match text.strip_prefix("-L") {
            Some("") => folders.extend(args.get(i + 1).map(PathBuf::from)),
            Some(folder) => folders.push(folder.into()),
            None => {}
        }
    }
    if let Some(more) = std::env::var_os("LIBRARY_PATH") {
        folders.extend(std::env::split_paths(&more));
    }
    let mut follows = false; // the name of a library, after "-l" alone
    for arg in gcc {
        let text = arg.to_string_lossy();
        let start = if follows { "" } else { "-l" };
        let name = text.strip_prefix(start).filter(|name| !name.is_empty() && !name.contains(':'));
        let file = name.and_then(|name| import_library(name, &folders, ours));
        follows = !follows && text == "-l";
        if let Some(file) = file {
            *arg = format!("{start}:{file}").into();
        }
    }
}

/// What the linker takes for `-lNAME` if there is no static library, in its own order.
fn import_library(name: &str, folders: &[PathBuf], ours: &[PathBuf]) -> Option<String> {
    let library = format!("lib{name}.a");
    if folders.iter().chain(ours).any(|folder| folder.join(&library).is_file()) {
        return None;
    }
    let files = [
        format!("lib{name}.dll.a"),
        format!("{name}.dll.a"),
        format!("{name}.lib"),
        format!("lib{name}.lib"),
        format!("lib{name}.dll"),
        format!("{name}.dll"),
    ];
    let found = |folder: &PathBuf| files.iter().find(|file| folder.join(file).is_file());
    folders.iter().find_map(found).cloned()
}

/// Whether `run` adds -pipe: not if the user says no, wants the temporary files, or has
/// already written it.
pub fn add_pipe(own: &Own, args: &[OsString]) -> bool {
    own.pipe
        && !args.iter().any(|a| {
            let a = a.to_string_lossy();
            a == "-pipe" || a == "--pipe" || a.starts_with("-save-temps") || a == "--save-temps"
        })
}

/// Whether the result uses GCC's runtime DLLs: those get copied next to it. `args` have
/// their @files expanded.
pub fn shared_runtime(own: &Own, args: &[OsString]) -> bool {
    own.dynamic || args.iter().any(|a| a == "-shared" || a == "--shared" || a == "-mdll")
}

/// Whether gcc makes an exe or a DLL of its input files, and doesn't only compile them or
/// print something.
fn links(args: &[Cow<str>]) -> bool {
    !args.iter().any(|a| {
        let other = [
            "-c",
            "-S",
            "-E",
            "-M",
            "-MM",
            "-r",
            "-fsyntax-only",
            "-dumpversion",
            "-dumpfullversion",
            "-dumpmachine",
            "-dumpspecs",
            "--version",
            "--target-help",
        ];
        let prints = ["--help", "-print-", "--print-"];
        other.contains(&&**a) || prints.iter().any(|start| a.starts_with(start))
    })
}

/// The exe or DLL that a finished command line has produced. Nothing if it only compiled
/// or printed something. `args` have their @files expanded.
pub fn output(args: &[OsString]) -> Option<PathBuf> {
    let texts: Vec<_> = args.iter().map(|a| a.to_string_lossy()).collect();
    let has_input = !input_positions(args).is_empty() || texts.iter().any(|a| a.starts_with("-l"));
    // -### shows the commands and runs none of them.
    if !links(&texts) || !has_input || texts.iter().any(|a| a == "-###") {
        return None;
    }
    let mut output = PathBuf::from("a.exe");
    for (i, text) in texts.iter().enumerate() {
        if text == "-o" || text == "--output" {
            output = args.get(i + 1)?.into();
        } else if let Some(name) = text.strip_prefix("--output=").or(text.strip_prefix("-o")) {
            output = name.into();
        }
    }
    // gcc adds .exe to a name without a dot, for DLLs too.
    if output.extension().is_none() {
        output.set_extension("exe");
    }
    output.is_file().then_some(output)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn os(args: &[&str]) -> Vec<OsString> {
        args.iter().map(OsString::from).collect()
    }

    fn added(args: &[&str]) -> Vec<String> {
        let (own, rest) = Own::take(os(args)).unwrap();
        let files = LinkFiles { dir: r"C:\My Tools\share\link".into() };
        defaults(&own, &rest, &files).iter().map(|a| a.to_string_lossy().into_owned()).collect()
    }

    #[test]
    fn default_options() {
        assert_eq!(
            added(&["main.c", "-o", "main"]),
            [
                "-static",
                "-D__USE_MINGW_ANSI_STDIO=1",
                r"-specs=C:\My Tools\share\link\mywc.specs",
                r"-BC:\My Tools\share\link\utf8\",
            ]
        );
    }

    #[test]
    fn dlls_and_dynamic_programs_share_the_runtime() {
        for args in [&["-shared", "a.c"][..], &["--mywc-dynamic", "a.c"], &["-r", "a.o"]] {
            assert!(!added(args).contains(&"-static".to_string()), "{args:?}");
        }
        assert_eq!(added(&["-static", "a.c"]).iter().filter(|a| *a == "-static").count(), 0);
    }

    #[test]
    fn plain_compiles_never_get_pipe() {
        for args in [&["main.c", "-o", "main"][..], &["-c", "main.c"], &["a.c", "b.c"]] {
            assert!(!added(args).iter().any(|a| a.contains("pipe")), "{args:?}");
        }
    }

    #[test]
    fn pipe_in_run() {
        let pipe = |args: &[&str]| {
            let (own, rest) = Own::take(os(args)).unwrap();
            add_pipe(&own, &rest)
        };
        assert!(pipe(&["main.c"]));
        assert!(!pipe(&["main.c", "--mywc-no-pipe"]));
        assert!(!pipe(&["main.c", "-pipe"]));
        for save in ["-save-temps", "-save-temps=cwd", "-save-temps=obj", "--save-temps"] {
            assert!(!pipe(&["main.c", save]), "{save}");
        }
    }

    #[test]
    fn own_options() {
        assert!(!added(&["--mywc-no-utf8", "a.c"]).iter().any(|a| a.starts_with("-B")));
        assert!(added(&["--mywc-stack=8M", "a.c"]).contains(&"-Wl,--stack,8388608".into()));
        assert!(added(&["-D__USE_MINGW_ANSI_STDIO=0", "a.c"]).iter().all(|a| !a.starts_with("-D")));
        assert!(Own::take(os(&["--mywc-typo"])).is_err());
        for bad in ["", "x", "8X", "1", "-1", "99999999G"] {
            assert!(Own::take(os(&[&format!("--mywc-stack={bad}")])).is_err(), "{bad}");
        }
    }

    #[test]
    fn finds_inputs_and_language() {
        let args = os(&["-I", "dir.cpp", "-o", "out.cpp", "main.c", "-lm", "lib.a", "-Wall"]);
        assert_eq!(input_positions(&args), [4, 6]);
        assert_eq!(language(Language::C, &args), Language::C);
        for cpp in [&["a.c", "b.cpp"][..], &["b.cc"], &["-x", "c++", "b.txt"], &["-xc++", "b"]] {
            assert_eq!(language(Language::C, &os(cpp)), Language::Cpp, "{cpp:?}");
        }
        assert_eq!(language(Language::Cpp, &os(&["a.c"])), Language::Cpp);
    }

    #[test]
    fn c_files_stay_c_next_to_cpp_files() {
        let named = |command, args: &[&str]| {
            let named = name_c_files(command, &os(args))?;
            Some(named.iter().map(|a| a.to_str().unwrap()).collect::<Vec<_>>().join(" "))
        };
        assert_eq!(
            named(Language::C, &["util.c", "-o", "x.c", "main.cpp", "b.i", "lib.a"]).unwrap(),
            "-x c util.c -x none -o x.c main.cpp -x cpp-output b.i -x none lib.a"
        );
        for other in [
            &["a.c", "b.c"][..],
            &["a.cpp", "b.cc", "c.o"],
            &["-xc++", "a.c", "b.cpp"],
            &["-x", "c", "a.c", "-x", "none", "b.cpp"],
        ] {
            assert_eq!(named(Language::C, other), None, "{other:?}");
        }
        // mywcpp works like g++.
        assert_eq!(named(Language::Cpp, &["util.c", "main.cpp"]), None);

        let file = std::env::temp_dir().join(format!("mywc-test-c-files-{}", std::process::id()));
        std::fs::write(&file, "util.c -DX").unwrap();
        let inside = format!("@{}", file.display());
        assert_eq!(
            named(Language::C, &["main.cpp", &inside]).unwrap(),
            "main.cpp -x c util.c -x none -DX"
        );
        std::fs::write(&file, "-DX").unwrap();
        let same = format!("main.cpp {inside} -x c a.c -x none");
        assert_eq!(named(Language::C, &["main.cpp", &inside, "a.c"]).unwrap(), same);
        std::fs::remove_file(&file).unwrap();
    }

    #[test]
    fn programs_get_libraries_that_gcc_leaves_out() {
        let libraries =
            |args: &[&str]| libraries(language(Language::C, &os(args)), &os(args)).join(" ");
        for args in [
            &["a.cpp"][..],
            &["-shared", "a.cpp", "-o", "a.dll"],
            &["-###", "-xc++", "a.txt"],
            &["-xc++", "-"],
        ] {
            assert_eq!(libraries(args), "-lstdc++exp -latomic", "{args:?}");
        }
        for args in [
            &["a.c"][..],
            &["a.o", "-o", "a"],
            &["a.cpp", "-lstdc++exp"],
            &["a.cpp", "-nostdlib++"],
        ] {
            assert_eq!(libraries(args), "-latomic", "{args:?}");
        }
        for args in [&["a.cpp", "-latomic"][..], &["a.cpp", "-fno-link-libatomic"]] {
            assert_eq!(libraries(args), "-lstdc++exp", "{args:?}");
        }
        for args in [
            &["-c", "a.cpp"][..],
            &["-E", "a.c"],
            &["-r", "a.o"],
            &["-xc++", "-v"],
            &["a.cpp", "-nostdlib"],
            &["a.c", "-nodefaultlibs"],
            &["a.cpp", "-o"],
        ] {
            assert_eq!(libraries(args), "", "{args:?}");
        }
        // Object files don't show their language, but the command does.
        assert_eq!(super::libraries(Language::Cpp, &os(&["a.o"])), ["-lstdc++exp", "-latomic"]);
    }

    #[test]
    fn finds_import_libraries_of_dlls() {
        let top = std::env::temp_dir().join(format!("mywc-test-import-{}", std::process::id()));
        for file in [
            "one/libparts.dll.a",
            "one/both.lib",
            "one/libboth.dll.a",
            "two/libboth.a",
            "two/old.dll",
            "one/user32.lib",
            "toolchain/libuser32.a",
        ] {
            let file = top.join(file);
            std::fs::create_dir_all(file.parent().unwrap()).unwrap();
            std::fs::write(file, "").unwrap();
        }
        let (one, two, toolchain) = (top.join("one"), top.join("two"), [top.join("toolchain")]);
        let named = |before: &[&str], args: &[&str]| {
            let mut user = vec![OsString::from("-L"), one.clone().into()];
            user.push(format!("-L{}", two.display()).into());
            user.extend(os(args));
            let mut gcc = os(before);
            gcc.extend(user.iter().cloned());
            name_import_libraries(&mut gcc, &user, &toolchain);
            gcc.split_off(before.len() + 3)
        };
        let ours = ["-static"];
        assert_eq!(named(&ours, &["a.c", "-lparts"]), os(&["a.c", "-l:libparts.dll.a"]));
        assert_eq!(
            named(&ours, &["-l", "parts", "-lold"]),
            os(&["-l", ":libparts.dll.a", "-l:old.dll"])
        );
        // A static library comes first, as with -static alone. Others are up to the linker.
        for same in [
            &["-lboth", "-luser32"][..],
            &["-lm", "-l:libparts.dll.a", "-l", "user32", "parts"],
            &["-l"],
        ] {
            assert_eq!(named(&ours, same), os(same));
        }
        // Without -static, gcc finds them itself. With a -static of the user, it must not.
        assert_eq!(named(&[], &["-lparts"]), os(&["-lparts"]));
        assert_eq!(named(&ours, &["-static", "-lparts"]), os(&["-static", "-lparts"]));
        std::fs::remove_dir_all(&top).unwrap();
    }

    #[test]
    fn finds_the_output() {
        let this = std::env::current_exe().unwrap().into_os_string().into_string().unwrap();
        let found = |args: &[&str]| output(&os(args)).is_some_and(|o| o == Path::new(&this));
        assert!(found(&["a.c", "-o", &this]) && found(&["-shared", "a.o", &format!("-o{this}")]));
        assert!(found(&["--output", &this, "a.c"]) && found(&["a.c", &format!("--output={this}")]));
        assert!(found(&["a.c", "-dumpdir", "x/", "-v", "-o", &this]));
        assert!(found(&["-shared", "-Wl,--whole-archive", "-lparts", "-o", &this]));
        assert!(!found(&["a.c", "-o", "no-such-file.exe"]) && !found(&["-v", "-o", &this]));
        for other in ["-c", "-E", "--version", "--help=common", "-print-search-dirs", "-###"] {
            assert!(!found(&["a.c", "-o", &this, other]), "{other}");
        }
    }

    #[test]
    fn shared_runtimes() {
        let shared = |args: &[&str]| {
            let (own, rest) = Own::take(os(args)).unwrap();
            shared_runtime(&own, &rest)
        };
        assert!(shared(&["-shared", "a.c"]) && shared(&["--mywc-dynamic", "a.c"]));
        assert!(!shared(&["a.c"]));
    }

    #[test]
    fn signing_options() {
        let own = |args: &[&str]| Own::take(os(args)).map(|(own, _)| own);
        assert!(own(&["a.c"]).unwrap().sign && !own(&["--mywc-no-sign"]).unwrap().sign);
        let url = "http://127.0.0.1:80/a?b=c";
        let stamped = own(&[&format!("--mywc-timestamp={url}")]).unwrap();
        assert_eq!(stamped.timestamp.as_deref(), Some(url));
        for bad in ["", "x", "ftp://a", "http://", "http:///x"] {
            assert!(own(&[&format!("--mywc-timestamp={bad}")]).is_err(), "{bad}");
        }
        assert!(own(&["--mywc-no-sign", "--mywc-timestamp=http://a"]).is_err());
    }

    #[test]
    fn reads_argument_files() {
        assert_eq!(
            split_words("-shared 'a b.c'\r\n\"c \\\" d\" e\\\\f \"\""),
            os(&["-shared", "a b.c", "c \" d", "e\\f", ""])
        );
        let file = std::env::temp_dir().join(format!("mywc-test-{}.rsp", std::process::id()));
        std::fs::write(&file, "-shared").unwrap();
        let arg = OsString::from(format!("@{}", file.display()));
        assert_eq!(expand_files(&[arg]), os(&["-shared"]));
        std::fs::remove_file(&file).unwrap();
        assert_eq!(expand_files(&os(&["@no-such-file"])), os(&["@no-such-file"]));
    }
}
