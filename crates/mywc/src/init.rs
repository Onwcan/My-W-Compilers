//! `mywc init vscode`: sets up a folder for VS Code. A folder with a CMakeLists.txt gets the
//! settings for a project, every other one the settings for single files.
//!
//! The files name only the command `mywc`, no folders of this PC. So they stay right after
//! an update, and they work for everybody who gets the project. Only the version from the
//! Microsoft Store needs a path for one of them (see `editors`).

use std::ffi::OsString;
use std::io::ErrorKind;
use std::path::Path;

use crate::args::Result;
use crate::{doctor, editors, place, project};

pub const FOLDER: &str = ".vscode";
const FILES: [(&str, &str); 4] = [
    ("tasks.json", include_str!("vscode/tasks.json")),
    ("launch.json", include_str!("vscode/launch.json")),
    ("c_cpp_properties.json", include_str!("vscode/c_cpp_properties.json")),
    ("extensions.json", include_str!("vscode/extensions.json")),
];

/// The same for a project. The texts between @ and @ are filled in.
const PROJECT_FILES: [(&str, &str); 4] = [
    ("tasks.json", include_str!("vscode/project/tasks.json")),
    ("launch.json", include_str!("vscode/project/launch.json")),
    ("c_cpp_properties.json", include_str!("vscode/project/c_cpp_properties.json")),
    ("extensions.json", include_str!("vscode/extensions.json")),
];
const PROGRAM: &str = include_str!("vscode/project/launch-program.json");

pub fn init(args: &[OsString]) -> Result<i32> {
    if args != ["vscode"] {
        return Err("the only init command is: mywc init vscode".into());
    }
    let is_project = Path::new("CMakeLists.txt").is_file();
    let files = if is_project {
        match project::programs(Path::new("."))? {
            Ok(programs) => for_project(&programs),
            Err(code) => return Ok(code),
        }
    } else {
        FILES.map(|(name, text)| (name, editors::in_settings(text))).into()
    };
    write(Path::new(FOLDER), &files)?;
    place::note_hidden(Path::new(FOLDER));
    let (what, test) = if is_project {
        ("then:", "\n  Terminal > Run Task > mywc: test   build it and run its tests")
    } else {
        ("then. With a .c or .cpp file open:", "")
    };
    println!(
        "This folder is ready for VS Code: the settings are in {FOLDER}.\n\n\
         Open the folder in VS Code and install Microsoft's C/C++ extension, which VS Code\n\
         offers {what}\n\n  \
         Ctrl+Shift+B                       build it\n  \
         F5                                 build and debug it\n  \
         Terminal > Run Task > mywc: run    build and run it in the terminal{test}"
    );
    explain_path();
    Ok(0)
}

/// The settings for a project with these programs: their names, and their places below the
/// project's folder.
pub fn for_project(programs: &[(String, String)]) -> Vec<(&'static str, String)> {
    let entries: Vec<String> = programs
        .iter()
        .map(|(name, place)| PROGRAM.replace("@NAME@", name).replace("@PROGRAM@", place))
        .collect();
    let fill = |text: &str| editors::in_settings(&text.replace("@PROGRAMS@", &entries.join(",\n")));
    PROJECT_FILES.map(|(name, text)| (name, fill(text))).into()
}

/// VS Code starts mywc by its name.
pub fn explain_path() {
    if !doctor::on_path_as_command() {
        eprintln!(
            "\nmywc: VS Code can't find mywc yet, because it isn't on PATH. \"mywc doctor\" says \
             how to\nchange that. Restart VS Code afterwards."
        );
    }
}

/// Writes all files, or none if one is there already with other text.
fn write(folder: &Path, files: &[(&str, String)]) -> Result<()> {
    let mut missing = Vec::new();
    let mut others = Vec::new();
    for (name, text) in files {
        match std::fs::read_to_string(folder.join(name)) {
            // Git may have changed the line endings.
            Ok(there) if lines(&there) == lines(text) => {}
            Err(e) if e.kind() == ErrorKind::NotFound => missing.push((name, text)),
            _ => others.push(*name),
        }
    }
    if !others.is_empty() {
        return Err(format!(
            "{FOLDER} has other settings already: {}. mywc doesn't overwrite them and wrote \
             nothing. Rename them, or run this in another folder and copy what you need",
            others.join(", ")
        ));
    }
    let failed = |e| format!("can't write to {}: {e}", folder.display());
    std::fs::create_dir_all(folder).map_err(failed)?;
    for (name, text) in missing {
        std::fs::write(folder.join(name), text).map_err(failed)?;
    }
    Ok(())
}

fn lines(text: &str) -> String {
    text.replace("\r\n", "\n")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn writes_all_files_or_none() {
        let folder = std::env::temp_dir().join(format!("mywc-test-init-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&folder);
        let files = FILES.map(|(name, text)| (name, text.to_string()));
        let write = |folder: &Path| super::write(folder, &files);
        write(&folder).unwrap();
        for (name, text) in FILES {
            assert_eq!(std::fs::read_to_string(folder.join(name)).unwrap(), text);
        }

        // Again, with one file missing and one with other line endings.
        let (tasks, launch) = (folder.join("tasks.json"), folder.join("launch.json"));
        let windows = lines(FILES[0].1).replace('\n', "\r\n");
        std::fs::write(&tasks, &windows).unwrap();
        std::fs::remove_file(&launch).unwrap();
        write(&folder).unwrap();
        assert_eq!(std::fs::read_to_string(&tasks).unwrap(), windows);
        assert!(launch.is_file());

        std::fs::write(&tasks, "the user's own").unwrap();
        std::fs::remove_file(&launch).unwrap();
        assert!(write(&folder).unwrap_err().contains("tasks.json"));
        assert_eq!(std::fs::read_to_string(&tasks).unwrap(), "the user's own");
        assert!(!launch.exists());
        std::fs::remove_dir_all(&folder).unwrap();
    }

    #[test]
    fn no_folder_of_this_pc_in_the_files() {
        for (name, text) in FILES.iter().chain(&PROJECT_FILES) {
            assert!(!text.contains(":\\") && !text.contains(":/"), "{name}");
        }
    }

    #[test]
    fn every_program_of_a_project_can_be_debugged() {
        let program = |name: &str| (name.to_string(), format!("out/{name}.exe"));
        let files = for_project(&[program("a"), program("b")]);
        let launch = &files.iter().find(|(name, _)| *name == "launch.json").unwrap().1;
        let json: String = launch.lines().filter(|l| !l.trim().starts_with("//")).collect();
        let json = crate::json::Json::parse(&json).unwrap();
        let entries = json.get("configurations").unwrap().list();
        let program = |i: usize| entries[i].get("program").unwrap().text().unwrap();
        assert_eq!((entries.len(), program(1)), (2, "${workspaceFolder}/out/b.exe"));
        assert!(files.iter().all(|(_, text)| !text.contains('@')));
    }
}
