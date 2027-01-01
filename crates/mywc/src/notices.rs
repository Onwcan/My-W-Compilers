//! `mywc notices`: the license notices that belong to a program that is shared.

use std::path::Path;

use crate::args::Result;
use crate::place;
use crate::toolchain::Toolchain;

const SOURCE: &str = "NOTICES-for-your-programs.txt";
const TARGET: &str = "THIRD-PARTY-NOTICES.txt";

pub fn notices(arguments: usize) -> Result<i32> {
    if arguments > 0 {
        return Err(format!("notices takes no arguments; it writes {TARGET} to this folder"));
    }
    let source = Toolchain::find()?.root.with_file_name(SOURCE);
    write(&source, Path::new(TARGET))?;
    place::note_hidden(Path::new(TARGET));
    println!(
        "{TARGET} is in this folder now. Put it next to your program when you share it:\n\
         every program contains small parts of mingw-w64, and their licenses ask for that."
    );
    Ok(0)
}

/// Copies the notices, but never over a file with other text.
fn write(source: &Path, target: &Path) -> Result<()> {
    let text =
        std::fs::read(source).map_err(|e| format!("can't read {}: {e}", source.display()))?;
    match std::fs::read(target) {
        Ok(there) if there == text => return Ok(()),
        Ok(_) => {
            return Err(format!(
                "{} is here already with other text, and mywc doesn't overwrite it. Rename it, or \
                 add the text of {} to it",
                target.display(),
                source.display()
            ))
        }
        Err(_) => {}
    }
    std::fs::write(target, text).map_err(|e| format!("can't write {}: {e}", target.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn never_overwrites_other_text() {
        let folder = std::env::temp_dir().join(format!("mywc-test-notices-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let (source, target) = (folder.join("source"), folder.join("target"));
        assert!(write(&source, &target).is_err()); // no source
        std::fs::write(&source, "text").unwrap();
        assert!(write(&source, &target).is_ok());
        assert!(write(&source, &target).is_ok()); // the same text is fine
        std::fs::write(&target, "the user's own").unwrap();
        assert!(write(&source, &target).is_err());
        assert_eq!(std::fs::read(&target).unwrap(), b"the user's own");
        std::fs::remove_dir_all(&folder).unwrap();
    }
}
