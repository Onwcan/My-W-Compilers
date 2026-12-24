//! Reads which DLLs a 64-bit exe or DLL needs.

/// The names of the DLLs that a program imports. Empty for anything that isn't a 64-bit
/// Windows program (object files, for example) or that is damaged.
pub fn imports(file: &[u8]) -> Vec<String> {
    read_imports(file).unwrap_or_default()
}

fn u16_at(file: &[u8], at: usize) -> Option<usize> {
    Some(u16::from_le_bytes(file.get(at..at + 2)?.try_into().ok()?).into())
}

fn u32_at(file: &[u8], at: usize) -> Option<usize> {
    Some(u32::from_le_bytes(file.get(at..at + 4)?.try_into().ok()?) as usize)
}

fn read_imports(file: &[u8]) -> Option<Vec<String>> {
    if !file.starts_with(b"MZ") {
        return None;
    }
    let pe = u32_at(file, 0x3C)?;
    if file.get(pe..pe + 4)? != b"PE\0\0" {
        return None;
    }
    let sections = u16_at(file, pe + 6)?;
    let optional = pe + 24;
    let table = optional + u16_at(file, pe + 20)?;
    if u16_at(file, optional)? != 0x20B {
        return None; // not PE32+
    }
    // Turns an address in memory into a position in the file.
    let position = |address: usize| -> Option<usize> {
        (0..sections).find_map(|i| {
            let section = table + i * 40;
            let start = u32_at(file, section + 12)?;
            let size = u32_at(file, section + 16)?;
            let data = u32_at(file, section + 20)?;
            (start..start + size).contains(&address).then(|| address - start + data)
        })
    };
    let directory = u32_at(file, optional + 120)?;
    if directory == 0 {
        return Some(Vec::new());
    }
    let mut names = Vec::new();
    let mut entry = position(directory)?;
    loop {
        let name = u32_at(file, entry + 12)?;
        if name == 0 {
            return Some(names);
        }
        let start = position(name)?;
        let length = file.get(start..)?.iter().position(|&b| b == 0)?;
        names.push(String::from_utf8_lossy(&file[start..start + length]).into_owned());
        entry += 20;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_imports_of_this_test_program() {
        let own = std::fs::read(std::env::current_exe().unwrap()).unwrap();
        let names = imports(&own);
        assert!(names.iter().any(|n| n.eq_ignore_ascii_case("kernel32.dll")), "{names:?}");
    }

    #[test]
    fn other_and_damaged_files_have_no_imports() {
        let own = std::fs::read(std::env::current_exe().unwrap()).unwrap();
        for file in [&b""[..], b"MZ", b"!<arch>\n", &own[..64], &own[..200], &own[..1000]] {
            assert!(imports(file).is_empty());
        }
    }
}
