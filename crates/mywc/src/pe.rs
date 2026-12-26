//! Reads what a 64-bit exe or DLL needs from other DLLs.

use std::io::Read;
use std::path::Path;

/// The names of the DLLs that a program imports. Empty for anything that isn't a 64-bit
/// Windows program (object files, for example) or that is damaged.
pub fn imports(file: &[u8]) -> Vec<String> {
    let dlls = Image::parse(file).and_then(|image| image.dlls()).unwrap_or_default();
    dlls.into_iter().map(|(name, _)| name).collect()
}

/// Whether a program imports this function by its name from one of these DLLs.
pub fn imports_function(file: &[u8], dlls: &[&str], function: &str) -> bool {
    let Some(image) = Image::parse(file) else { return false };
    image
        .dlls()
        .unwrap_or_default()
        .into_iter()
        .filter(|(name, _)| dlls.iter().any(|dll| name.eq_ignore_ascii_case(dll)))
        .any(|(_, list)| image.functions(list).unwrap_or_default().iter().any(|f| f == function))
}

/// Whether this is a 64-bit program or DLL. Reads only the start of the file.
pub fn is_program(file: &Path) -> bool {
    start_of(file).is_some_and(|start| Image::parse(&start).is_some())
}

/// Whether a program has a signature. It says nothing about who trusts it.
pub fn is_signed(file: &Path) -> bool {
    let start = start_of(file).unwrap_or_default();
    Image::parse(&start).is_some_and(|image| image.signature > 0)
}

fn start_of(file: &Path) -> Option<Vec<u8>> {
    let mut start = Vec::new();
    std::fs::File::open(file).ok()?.take(4096).read_to_end(&mut start).ok()?;
    Some(start)
}

struct Image<'a> {
    file: &'a [u8],
    /// Position and number of the section headers.
    sections: (usize, usize),
    /// Address of the list of DLLs, or 0.
    imports: usize,
    /// Size of the signature, or 0.
    signature: usize,
}

impl Image<'_> {
    fn parse(file: &[u8]) -> Option<Image<'_>> {
        let mut image = Image { file, sections: (0, 0), imports: 0, signature: 0 };
        let pe = image.u32_at(0x3C)?;
        if !file.starts_with(b"MZ") || file.get(pe..pe + 4)? != b"PE\0\0" {
            return None;
        }
        let optional = pe + 24;
        if image.u16_at(optional)? != 0x20B {
            return None; // not PE32+
        }
        image.sections = (optional + image.u16_at(pe + 20)?, image.u16_at(pe + 6)?);
        image.imports = image.u32_at(optional + 120)?;
        image.signature = image.u32_at(optional + 148)?;
        Some(image)
    }

    fn u16_at(&self, at: usize) -> Option<usize> {
        Some(u16::from_le_bytes(self.file.get(at..at + 2)?.try_into().ok()?).into())
    }

    fn u32_at(&self, at: usize) -> Option<usize> {
        Some(u32::from_le_bytes(self.file.get(at..at + 4)?.try_into().ok()?) as usize)
    }

    /// Turns an address in memory into a position in the file.
    fn position(&self, address: usize) -> Option<usize> {
        let (table, count) = self.sections;
        (0..count).find_map(|i| {
            let section = table + i * 40;
            let start = self.u32_at(section + 12)?;
            let size = self.u32_at(section + 16)?;
            let data = self.u32_at(section + 20)?;
            (start..start + size).contains(&address).then(|| address - start + data)
        })
    }

    fn text(&self, address: usize) -> Option<String> {
        let rest = self.file.get(self.position(address)?..)?;
        let length = rest.iter().position(|&b| b == 0)?;
        Some(String::from_utf8_lossy(&rest[..length]).into_owned())
    }

    /// The imported DLLs, each with the address of its list of functions.
    fn dlls(&self) -> Option<Vec<(String, usize)>> {
        let mut found = Vec::new();
        if self.imports == 0 {
            return Some(found);
        }
        let mut entry = self.position(self.imports)?;
        loop {
            let name = self.u32_at(entry + 12)?;
            if name == 0 {
                return Some(found);
            }
            let list = match self.u32_at(entry)? {
                0 => self.u32_at(entry + 16)?,
                names => names,
            };
            found.push((self.text(name)?, list));
            entry += 20;
        }
    }

    /// The names in one list of functions. Functions without a name are left out.
    fn functions(&self, list: usize) -> Option<Vec<String>> {
        let mut found = Vec::new();
        let mut entry = self.position(list)?;
        loop {
            let (name, high) = (self.u32_at(entry)?, self.u32_at(entry + 4)?);
            if (name, high) == (0, 0) {
                return Some(found);
            }
            if high == 0 {
                found.push(self.text(name + 2)?); // after a number of two bytes
            }
            entry += 8;
        }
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
        assert!(imports_function(&own, &["KERNEL32.dll"], "GetConsoleOutputCP"));
        assert!(!imports_function(&own, &["KERNEL32.dll"], "NoSuchFunction"));
        assert!(!imports_function(&own, &["other.dll"], "GetConsoleOutputCP"));
    }

    #[test]
    fn other_and_damaged_files_have_no_imports() {
        let own = std::fs::read(std::env::current_exe().unwrap()).unwrap();
        for file in [&b""[..], b"MZ", b"!<arch>\n", &own[..64], &own[..200], &own[..1000]] {
            assert!(imports(file).is_empty());
            assert!(!imports_function(file, &["kernel32.dll"], "GetConsoleOutputCP"));
        }
    }
}
