//! `mywc new`: makes a project from a template. The templates are inside mywc (from the
//! folder `templates`), so this works offline.

use std::ffi::OsString;
use std::fs::{self, File};
use std::io::{self, ErrorKind, Write as _};
use std::path::{Path, PathBuf};

use crate::args::{Language, Result};
use crate::{init, place, project};

/// Names of files below the project's folder, with their texts.
type Files = &'static [(&'static str, &'static str)];

struct Template {
    name: &'static str,
    about: &'static str,
    /// What comes after the target's name in the program that `mywc run` starts.
    program: &'static str,
    files: Files,
}

macro_rules! files {
    ($folder:literal: $($name:literal),+) => {
        &[$(($name, include_str!(concat!("../../../templates/", $folder, "/", $name)))),+]
    };
}

const COMMON: Files = &[
    (".gitignore", include_str!("../../../templates/common/gitignore")),
    ("CMakePresets.json", include_str!("../../../templates/common/CMakePresets.json")),
];

const TEMPLATES: [Template; 4] = [
    Template {
        name: "c-console",
        about: "a C program for the terminal",
        program: "",
        files: files!("c-console": "CMakeLists.txt", "README.md", "src/main.c", "src/greeting.c",
            "src/greeting.h", "tests/greeting_test.c"),
    },
    Template {
        name: "cpp-console",
        about: "a C++ program for the terminal",
        program: "",
        files: files!("cpp-console": "CMakeLists.txt", "README.md", "src/main.cpp",
            "src/greeting.cpp", "src/greeting.hpp", "tests/greeting_test.cpp"),
    },
    Template {
        name: "c-static-lib",
        about: "a C library, with an example",
        program: "_example",
        files: files!("c-static-lib": "CMakeLists.txt", "README.md", "include/greeting.h",
            "src/greeting.c", "example/main.c", "tests/greeting_test.c"),
    },
    Template {
        name: "cpp-static-lib",
        about: "a C++ library, with an example",
        program: "_example",
        files: files!("cpp-static-lib": "CMakeLists.txt", "README.md", "include/greeting.hpp",
            "src/greeting.cpp", "example/main.cpp", "tests/greeting_test.cpp"),
    },
];

/// Names that Windows keeps for devices, with any extension.
const DEVICES: [&str; 6] = ["CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"];

/// Why this can't be the name of a new folder.
pub fn problem_with_name(name: &str) -> Option<&'static str> {
    let device = name.split('.').next().unwrap_or("").trim_end().to_uppercase();
    let numbered = ["COM", "LPT"].iter().any(|start| {
        let number = device.strip_prefix(start).unwrap_or("");
        number.chars().count() == 1
            && number.contains(|c| "123456789\u{b9}\u{b2}\u{b3}".contains(c))
    });
    if name.is_empty() {
        Some("the name is empty")
    } else if name.contains(|c: char| c.is_control() || "<>:\"/\\|?*".contains(c)) {
        Some("a name can't have any of these: < > : \" / \\ | ? *")
    } else if name.starts_with([' ', '-']) || name.ends_with([' ', '.']) {
        Some("a name can't start with a space or \"-\", or end with a space or a dot")
    } else if DEVICES.contains(&device.as_str()) || numbered {
        Some("Windows keeps this name for itself")
    } else if name.encode_utf16().count() > 100 {
        Some("the name is too long")
    } else {
        None
    }
}

/// The name for CMake, which takes only some of the letters that a folder can have.
fn target_name(name: &str) -> String {
    let letter = |c: char| if c.is_ascii_alphanumeric() || c == '-' { c } else { '_' };
    let target: String = name.chars().map(letter).collect();
    let target = target.trim_matches(['_', '-']);
    // CMake has targets of its own.
    let taken = [
        "all",
        "clean",
        "edit_cache",
        "experimental",
        "continuous",
        "help",
        "install",
        "nightly",
        "package",
        "package_source",
        "rebuild_cache",
        "test",
    ];
    if target.is_empty() {
        "app".into()
    } else if taken.contains(&target.to_ascii_lowercase().as_str()) {
        format!("{target}_app")
    } else {
        target.into()
    }
}

fn list() -> String {
    TEMPLATES.iter().map(|t| format!("\n  {:<15} {}", t.name, t.about)).collect()
}

/// `mywc new NAME [--template NAME] [--vscode]`
pub fn new(command: Language, args: &[OsString]) -> Result<i32> {
    let mut name = None;
    let mut wanted = match command {
        Language::C => "c-console".to_string(),
        Language::Cpp => "cpp-console".to_string(),
    };
    let mut vscode = false;
    let mut args = args.iter();
    while let Some(arg) = args.next() {
        let text = arg.to_str().ok_or("this name has letters that aren't valid")?;
        match text.strip_prefix("--template") {
            Some("") => {
                let value = args.next().and_then(|a| a.to_str());
                wanted = value.ok_or_else(|| format!("--template needs a name:{}", list()))?.into();
            }
            Some(value) if value.starts_with('=') => wanted = value[1..].into(),
            _ if text == "--vscode" => vscode = true,
            _ if text.starts_with('-') => {
                return Err(format!("new doesn't know {text}; it takes --template and --vscode"))
            }
            _ if name.is_some() => {
                return Err(format!(
                    "new makes one project, so {text} is too much. A name with spaces needs \
                     quotation marks"
                ))
            }
            _ => name = Some(text),
        }
    }
    let name = name.ok_or_else(|| {
        format!("new needs a name, for example: mywc new hello\nTemplates (--template):{}", list())
    })?;
    let template = TEMPLATES
        .iter()
        .find(|t| t.name == wanted)
        .ok_or_else(|| format!("there is no template {wanted}. Templates:{}", list()))?;
    if let Some(problem) = problem_with_name(name) {
        return Err(format!("can't make the project {name}: {problem}"));
    }

    let target = target_name(name);
    let mut files: Vec<(String, String)> = COMMON
        .iter()
        .chain(template.files)
        .map(|(file, text)| {
            (file.to_string(), text.replace("@NAME@", name).replace("@TARGET@", &target))
        })
        .collect();
    if vscode {
        let programs = [template.program, "_test"].map(|end| format!("{target}{end}"));
        let programs = programs.map(|p| (project::program_place(&p), p)).map(|(at, p)| (p, at));
        let settings = init::for_project(&programs);
        files.extend(settings.into_iter().map(|(n, t)| (format!("{}/{n}", init::FOLDER), t)));
    }
    let folder = Path::new(name);
    let mut made = Vec::new();
    if let Err(e) = write(folder, &files, &mut made) {
        let there = made.is_empty() && e.kind() == ErrorKind::AlreadyExists;
        remove(&made);
        return Err(match there {
            true => format!("there is a {name} in this folder already, so mywc changed nothing"),
            false => format!("can't make the project {name}, so mywc removed it again: {e}"),
        });
    }

    let shown = if name.contains(|c: char| !c.is_alphanumeric()) {
        format!("\"{name}\"")
    } else {
        name.into()
    };
    println!(
        "Made the project {name}: {}. Its README.md says more.\n\n  \
         cd {shown}\n  mywc run      build it and start it\n  mywc test     build it and test it",
        template.about
    );
    place::note_hidden(folder);
    if vscode {
        println!("\nFor VS Code, open the folder {name}. F5 builds and debugs the program.");
        init::explain_path();
    }
    Ok(0)
}

/// Writes a new folder. `made` gets everything that is there because of this.
fn write(folder: &Path, files: &[(String, String)], made: &mut Vec<PathBuf>) -> io::Result<()> {
    fs::create_dir(folder)?;
    made.push(folder.into());
    for (name, text) in files {
        let file = folder.join(name);
        let parent = file.parent().unwrap_or(folder);
        if !parent.exists() {
            fs::create_dir(parent)?;
            made.push(parent.into());
        }
        let mut open = File::create_new(&file)?;
        made.push(file);
        open.write_all(text.as_bytes())?;
    }
    Ok(())
}

/// Takes back what `write` made. A folder with other files in it stays.
fn remove(made: &[PathBuf]) {
    for path in made.iter().rev() {
        let _ = if path.is_dir() { fs::remove_dir(path) } else { fs::remove_file(path) };
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        for good in [
            "hello",
            "my game",
            "a.b",
            "\u{11f}\u{131}\u{15f} \u{6d4b}",
            "COM",
            "com10",
            "console",
            "nul2",
        ] {
            assert_eq!(problem_with_name(good), None, "{good}");
        }
        let long = "a".repeat(101);
        for bad in [
            "",
            ".",
            "..",
            "a/b",
            r"a\b",
            r"..\x",
            "C:",
            "a\nb",
            "a?",
            "a.",
            "a ",
            " a",
            "-a",
            "nul",
            "Con.txt",
            "COM1",
            "lpt9.x",
            "com\u{b9}",
            "aux ",
            &long,
        ] {
            assert!(problem_with_name(bad).is_some(), "{bad}");
        }
    }

    #[test]
    fn targets() {
        for (name, target) in [
            ("hello", "hello"),
            ("my game!", "my_game"),
            ("Test", "Test_app"),
            ("\u{11f}\u{131}", "app"),
            ("c++ 2", "c___2"),
            ("2048", "2048"),
            ("a.b", "a_b"),
        ] {
            assert_eq!(target_name(name), target, "{name}");
        }
    }

    #[test]
    fn the_texts_are_complete() {
        let marks = |text: &str| text.replace("@NAME@", "").replace("@TARGET@", "").contains('@');
        for template in &TEMPLATES {
            for (name, text) in COMMON.iter().chain(template.files) {
                assert!(text.is_ascii() && !text.is_empty() && !marks(text), "{name}");
                assert!(!text.contains(":\\"), "{name}: a folder of a PC");
            }
            let lists =
                template.files.iter().find(|(name, _)| *name == "CMakeLists.txt").unwrap().1;
            assert!(
                lists.contains("add_test(")
                    && lists.contains("cmake_minimum_required(VERSION 3.25)")
            );
        }
    }

    #[test]
    fn makes_everything_or_nothing() {
        let top = std::env::temp_dir().join(format!("mywc-test-new-{}", std::process::id()));
        let _ = fs::remove_dir_all(&top);
        fs::create_dir_all(&top).unwrap();
        let file = |name: &str| (name.to_string(), format!("text of {name}"));
        let folder = top.join("my project");
        let mut made = Vec::new();
        write(&folder, &[file("a"), file("src/b"), file("src/c")], &mut made).unwrap();
        assert_eq!(fs::read_to_string(folder.join("src/c")).unwrap(), "text of src/c");

        // Again: the folder is there, so nothing happens.
        let mut again = Vec::new();
        assert!(write(&folder, &[file("x")], &mut again).is_err() && again.is_empty());
        assert!(!folder.join("x").exists());

        // Taking it back leaves the user's own files alone.
        fs::write(folder.join("src/mine"), "mine").unwrap();
        remove(&made);
        assert!(folder.join("src/mine").is_file() && !folder.join("a").exists());
        assert!(!folder.join("src/b").exists());

        // An error in the middle: the same name twice.
        let other = top.join("other");
        let mut made = Vec::new();
        assert!(write(&other, &[file("a"), file("b/c"), file("a")], &mut made).is_err());
        remove(&made);
        assert!(!other.exists());
        fs::remove_dir_all(&top).unwrap();
    }
}
