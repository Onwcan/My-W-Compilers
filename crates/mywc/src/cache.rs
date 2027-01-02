//! The cache of `mywc run`: one folder for each program, with its exe and a record of
//! everything the exe was built from.

use std::fmt::Write as _;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use crate::args::Result;
use crate::missing::{self, Names};
use crate::win;

const RECORD: &str = "build.txt";
/// Starts the lines of the record with a folder and the names that weren't in it.
const MISSING: &str = "missing ";
const RECORD_FORMAT: &str = "mywc-cache 2";

/// When the cache is bigger than this, the programs that weren't used for the longest
/// time are deleted.
const MAX_BYTES: u64 = 1 << 30;

/// Collects a 64-bit FNV-1a hash. It finds accidental differences; nothing here depends
/// on it for security.
pub struct Hash(u64);

impl Hash {
    pub fn new() -> Self {
        Hash(0xCBF2_9CE4_8422_2325)
    }

    /// Adds one value. The length goes in too, so that "ab","c" differs from "a","bc".
    pub fn add(&mut self, bytes: &[u8]) -> &mut Self {
        for byte in (bytes.len() as u64).to_le_bytes().iter().chain(bytes) {
            self.0 = (self.0 ^ u64::from(*byte)).wrapping_mul(0x0100_0000_01B3);
        }
        self
    }

    pub fn hex(&self) -> String {
        format!("{:016x}", self.0)
    }
}

/// `%LOCALAPPDATA%\My_W_Compilers`: everything that mywc keeps for this user.
pub fn home() -> Result<PathBuf> {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .map(|p| home_in(p, win::package_family()))
        .ok_or_else(|| "the variable LOCALAPPDATA isn't set; Windows normally sets it".into())
}

/// The programs of `mywc run`.
pub fn root() -> Result<PathBuf> {
    home().map(|home| home.join("cache"))
}

/// Windows deletes the own folder of a package together with the package, so nothing stays
/// behind.
pub fn home_in(local: PathBuf, package: Option<String>) -> PathBuf {
    let base = match package {
        Some(name) => local.join("Packages").join(name).join("LocalCache"),
        None => local,
    };
    base.join("My_W_Compilers")
}

/// Whether this is the first time, for messages that appear only once. An empty file in
/// `folder` remembers it.
pub fn first_time(folder: &Path, name: &str) -> bool {
    let _ = fs::create_dir_all(folder);
    fs::File::create_new(folder.join(name)).is_ok()
}

/// Size and time of a file.
pub fn state(path: &Path) -> io::Result<(u64, u128)> {
    let meta = fs::metadata(path)?;
    let time = meta.modified()?.duration_since(UNIX_EPOCH).unwrap_or_default();
    Ok((meta.len(), time.as_nanos()))
}

fn content_hash(path: &Path) -> io::Result<String> {
    Ok(Hash::new().add(&fs::read(path)?).hex())
}

/// A file that a program was built from, as it was then.
struct Known {
    size: u64,
    time: u128,
    /// The time of the last change of any kind. It tells when a program has written the file and
    /// then put `time` back. 0 if the drive has none.
    changed: i64,
    hash: String,
    path: PathBuf,
}

impl Known {
    fn new(path: &Path) -> io::Result<Known> {
        let (size, time, changed) = Known::look(path)?;
        Ok(Known { size, time, changed, hash: content_hash(path)?, path: path.into() })
    }

    fn look(path: &Path) -> io::Result<(u64, u128, i64)> {
        let (meta, changed) = win::last_change(path)?;
        let time = meta.modified()?.duration_since(UNIX_EPOCH).unwrap_or_default();
        Ok((meta.len(), time.as_nanos(), changed))
    }

    /// Reads the file only if its times have changed. A file that was only touched still counts
    /// as the same.
    fn is_same(&self) -> bool {
        Known::look(&self.path).is_ok_and(|(size, time, changed)| {
            // OneDrive changes the second time when it takes the contents off this PC. Reading
            // them would fetch them again, or fail without a connection.
            let same_times =
                time == self.time && (changed == self.changed || win::is_online_only(&self.path));
            let same = || content_hash(&self.path).is_ok_and(|hash| hash == self.hash);
            size == self.size && (same_times || same())
        })
    }

    fn read(line: &str) -> Option<Known> {
        let mut fields = line.splitn(5, ' ');
        Some(Known {
            size: fields.next()?.parse().ok()?,
            time: fields.next()?.parse().ok()?,
            changed: fields.next()?.parse().ok()?,
            hash: fields.next()?.into(),
            path: fields.next()?.into(),
        })
    }
}

/// What a program was built from.
struct Record {
    /// Stands for the compiler and its command line.
    key: String,
    /// Size and time of the exe.
    exe: String,
    files: Vec<Known>,
    missing: Names,
}

impl Record {
    fn read(text: &str) -> Option<Record> {
        let mut lines = text.lines();
        if lines.next()? != RECORD_FORMAT {
            return None;
        }
        let (key, exe) = (lines.next()?.into(), lines.next()?.into());
        let mut record = Record { key, exe, files: Vec::new(), missing: Names::new() };
        for line in lines {
            if let Some(line) = line.strip_prefix(MISSING) {
                // No name on Windows has this character.
                let mut names = line.split('|');
                let folder = PathBuf::from(names.next()?);
                record.missing.insert(folder, names.map(String::from).collect());
            } else {
                record.files.push(Known::read(line)?);
            }
        }
        Some(record)
    }
}

/// One program's folder in the cache. The exe always keeps the same path, because
/// Windows Firewall remembers its answers by path.
#[derive(Clone)]
pub struct Program {
    pub dir: PathBuf,
    pub exe: PathBuf,
}

impl Program {
    pub fn new(root: &Path, id: &str, name: &str) -> Program {
        let dir = root.join(id);
        let exe = dir.join(format!("{name}.exe"));
        Program { dir, exe }
    }

    /// Whether the exe is there and was built from exactly the same things. `key` stands
    /// for the compiler and its command line.
    pub fn is_fresh(&self, key: &str) -> bool {
        let exe = state(&self.exe).map(|(size, time)| format!("{size} {time}"));
        self.read_record().is_some_and(|record| {
            record.key == key
                && exe.is_ok_and(|exe| exe == record.exe)
                && record.files.iter().all(Known::is_same)
                && missing::appeared(&record.missing).is_empty()
        })
    }

    fn read_record(&self) -> Option<Record> {
        Record::read(&fs::read_to_string(self.dir.join(RECORD)).ok()?)
    }

    /// Remembers what the exe was built from: `files`, and that nothing of `missing` was
    /// there. `started` is when the build began: if a file changed after that, nobody knows
    /// which version the compiler saw, so nothing is recorded and the next run builds again.
    pub fn record(&self, key: &str, files: &[PathBuf], missing: &Names, started: SystemTime) {
        if let Some(text) = self.describe(key, files, missing, started) {
            // Without a record the next run just builds again. On a full disk, the first part
            // of one can stay, and that would look like a complete record with fewer files.
            if fs::write(self.dir.join(RECORD), text).is_err() {
                self.forget();
            }
        }
    }

    fn describe(
        &self,
        key: &str,
        files: &[PathBuf],
        missing: &Names,
        started: SystemTime,
    ) -> Option<String> {
        // File times are up to 16 ms behind the precise clock.
        let limit = (started - Duration::from_millis(50)).duration_since(UNIX_EPOCH).ok()?;
        let (size, time) = state(&self.exe).ok()?;
        let mut text = format!("{RECORD_FORMAT}\n{key}\n{size} {time}\n");
        for file in files {
            let Known { size, time, changed, hash, path } = Known::new(file).ok()?;
            if time >= limit.as_nanos() {
                return None;
            }
            writeln!(text, "{size} {time} {changed} {hash} {}", path.to_str()?).ok()?;
        }
        for (folder, names) in missing {
            let names: Vec<&str> = names.iter().map(String::as_str).collect();
            writeln!(text, "{MISSING}{}|{}", folder.to_str()?, names.join("|")).ok()?;
        }
        Some(text)
    }

    /// The files in the record.
    pub fn files(&self) -> Vec<PathBuf> {
        let files = self.read_record().map(|record| record.files).unwrap_or_default();
        files.into_iter().map(|file| file.path).collect()
    }

    /// Files that have come since the build and would change its result.
    pub fn appeared(&self) -> Vec<PathBuf> {
        self.read_record().map(|record| missing::appeared(&record.missing)).unwrap_or_default()
    }

    /// Forgets the record, so that a failed build can't leave an old one behind.
    pub fn forget(&self) {
        let _ = fs::remove_file(self.dir.join(RECORD));
    }

    /// Notes that the program was used just now.
    pub fn touch(&self) {
        if let Ok(file) = fs::File::options().write(true).open(self.dir.join(RECORD)) {
            let _ = file.set_modified(SystemTime::now());
        }
    }

    /// An empty folder for one build. Several builds of a program can run at once.
    pub fn build_folder(&self) -> Result<PathBuf> {
        for entry in entries(&self.dir) {
            let name = entry.file_name().to_string_lossy().into_owned();
            let old = entry
                .metadata()
                .and_then(|m| m.modified())
                .is_ok_and(|t| t.elapsed().is_ok_and(|age| age > Duration::from_secs(3600)));
            // Left over from builds that were killed, or from programs that were still
            // running when they were replaced. Files in use can't be deleted.
            if name.starts_with("new-") && old {
                let _ = fs::remove_dir_all(entry.path());
            } else if name.starts_with("old-") {
                let _ = fs::remove_file(entry.path());
            }
        }
        let folder = self.dir.join(format!("new-{}", std::process::id()));
        let _ = fs::remove_dir_all(&folder);
        fs::create_dir_all(&folder)
            .map_err(|e| format!("can't create the folder {}: {e}", folder.display()))?;
        Ok(folder)
    }

    /// Puts a new exe in place of the old one, even while the old one is running:
    /// Windows doesn't let us overwrite it then, but renaming it is allowed.
    pub fn replace_exe(&self, new: &Path) -> Result<()> {
        let mut tries = 0;
        loop {
            let error = match fs::rename(new, &self.exe) {
                Ok(()) => return Ok(()),
                Err(e) => e,
            };
            let old = format!("old-{}-{tries}.exe", std::process::id());
            let _ = fs::rename(&self.exe, self.dir.join(old));
            tries += 1;
            // An antivirus scan can hold a new file for a moment.
            if tries > 20 {
                return Err(format!("can't write {}: {error}", self.exe.display()));
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }
}

fn entries(dir: &Path) -> impl Iterator<Item = fs::DirEntry> {
    fs::read_dir(dir).into_iter().flatten().flatten()
}

/// The program folders in the cache. Anything with another kind of name isn't ours.
fn programs(root: &Path) -> Vec<PathBuf> {
    entries(root)
        .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
        .filter(|e| {
            e.file_name().to_str().is_some_and(|n| {
                n.len() == 16 && n.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
            })
        })
        .map(|e| e.path())
        .collect()
}

fn folder_size(dir: &Path) -> u64 {
    entries(dir)
        .filter_map(|e| Some((e.path(), e.metadata().ok()?)))
        .map(|(path, meta)| if meta.is_dir() { folder_size(&path) } else { meta.len() })
        .sum()
}

/// Number of programs in the cache and their size in bytes.
pub fn size(root: &Path) -> (usize, u64) {
    let programs = programs(root);
    (programs.len(), programs.iter().map(|p| folder_size(p)).sum())
}

/// Deletes every program in the cache. Returns how many are left because they are
/// running, and how many bytes were freed.
pub fn clean(root: &Path) -> (usize, u64) {
    let before = size(root).1;
    for program in programs(root) {
        delete(&program);
    }
    let (left, after) = size(root);
    (left, before.saturating_sub(after))
}

/// Deletes the record first: without it, a half-deleted program is just built again.
fn delete(program: &Path) {
    let _ = fs::remove_file(program.join(RECORD));
    let _ = fs::remove_dir_all(program);
}

/// Keeps the cache below its maximum size, but never deletes `keep`.
pub fn trim(root: &Path, keep: &Path) {
    trim_to(root, keep, MAX_BYTES);
}

fn trim_to(root: &Path, keep: &Path, max: u64) {
    let mut found: Vec<(SystemTime, u64, PathBuf)> = programs(root)
        .into_iter()
        .map(|dir| {
            let used = fs::metadata(dir.join(RECORD)).and_then(|m| m.modified());
            (used.unwrap_or(UNIX_EPOCH), folder_size(&dir), dir)
        })
        .collect();
    let mut total: u64 = found.iter().map(|f| f.1).sum();
    found.sort();
    for (_, size, dir) in found {
        if total <= max {
            return;
        }
        if dir != keep {
            delete(&dir);
            total -= size;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::slice::from_ref;

    /// A folder that is deleted at the end of the test.
    struct Temp(PathBuf);

    impl Temp {
        fn new(name: &str) -> Temp {
            let dir = std::env::temp_dir().join(format!("mywc-test-{name}-{}", std::process::id()));
            let _ = fs::remove_dir_all(&dir);
            fs::create_dir_all(&dir).unwrap();
            Temp(dir)
        }
    }

    impl Drop for Temp {
        fn drop(&mut self) {
            let _ = fs::remove_dir_all(&self.0);
        }
    }

    fn set_age(path: &Path, seconds: u64) {
        let time = SystemTime::now() - Duration::from_secs(seconds);
        fs::File::options().write(true).open(path).unwrap().set_modified(time).unwrap();
    }

    fn program(root: &Path, id: &str) -> Program {
        let program = Program::new(root, id, "main");
        fs::create_dir_all(&program.dir).unwrap();
        fs::write(&program.exe, "exe").unwrap();
        program
    }

    #[test]
    fn a_package_has_its_own_folder() {
        let home = |package: Option<&str>| home_in("local".into(), package.map(String::from));
        assert!(home(None).ends_with("local/My_W_Compilers"));
        let packaged = home(Some("My_1a2b"));
        assert!(packaged.ends_with("local/Packages/My_1a2b/LocalCache/My_W_Compilers"));
    }

    #[test]
    fn first_time_is_only_once() {
        let temp = Temp::new("first");
        let folder = temp.0.join("new folder");
        assert!(first_time(&folder, "a") && first_time(&folder, "b"));
        assert!(!first_time(&folder, "a") && !first_time(&folder, "b"));
        assert!(!first_time(&temp.0.join("new folder").join("a"), "c")); // can't remember it
    }

    #[test]
    fn hash_separates_values() {
        let hash = |parts: &[&str]| {
            let mut h = Hash::new();
            parts.iter().for_each(|p| {
                h.add(p.as_bytes());
            });
            h.hex()
        };
        assert_ne!(hash(&["ab", "c"]), hash(&["a", "bc"]));
        assert_ne!(hash(&["a"]), hash(&["a", ""]));
        assert_eq!(hash(&["a", "b"]), hash(&["a", "b"]));
        assert_eq!(hash(&[]).len(), 16);
    }

    #[test]
    fn fresh_only_while_nothing_changed() {
        let temp = Temp::new("fresh");
        let program = program(&temp.0, "0123456789abcdef");
        let source = temp.0.join("my main.c");
        let missing = temp.0.join("config.h");
        let names = Names::from([(temp.0.clone(), ["config.h".to_string()].into())]);
        fs::write(&source, "int main;").unwrap();
        set_age(&source, 60);
        assert!(!program.is_fresh("key"));
        let record = || {
            program.record("key", from_ref(&source), &names, SystemTime::now());
        };
        record();
        assert!(program.is_fresh("key"));
        assert!(!program.is_fresh("other key"));

        set_age(&source, 30); // only touched
        assert!(program.is_fresh("key"));
        fs::write(&source, "int mAin;").unwrap(); // same size, other content
        set_age(&source, 30);
        assert!(!program.is_fresh("key"));
        record();
        assert!(program.is_fresh("key"));
        assert_eq!(program.files(), from_ref(&source));

        // Same size, other content, and somebody puts the old time back.
        let time = fs::metadata(&source).unwrap().modified().unwrap();
        fs::write(&source, "int main;").unwrap();
        fs::File::options().write(true).open(&source).unwrap().set_modified(time).unwrap();
        assert!(!program.is_fresh("key"));
        record();
        assert!(program.is_fresh("key") && program.appeared().is_empty());

        fs::write(&missing, "").unwrap(); // a file appears that wasn't there
        assert!(!program.is_fresh("key"));
        assert_eq!(program.appeared(), from_ref(&missing));
        fs::remove_file(&missing).unwrap();
        assert!(program.is_fresh("key"));

        fs::write(&program.exe, "other exe").unwrap();
        assert!(!program.is_fresh("key"));
        record();
        fs::remove_file(&source).unwrap();
        assert!(!program.is_fresh("key"));
    }

    #[test]
    fn a_file_saved_during_the_build_is_not_recorded() {
        let temp = Temp::new("race");
        let program = program(&temp.0, "0123456789abcdef");
        let source = temp.0.join("main.c");
        let started = SystemTime::now();
        fs::write(&source, "int main;").unwrap();
        program.record("key", &[source], &Names::new(), started);
        assert!(!program.is_fresh("key"));
    }

    #[test]
    fn clean_and_trim_touch_only_program_folders() {
        let temp = Temp::new("clean");
        let ids = ["00000000000000aa", "00000000000000bb", "00000000000000cc"];
        for (i, id) in ids.iter().enumerate() {
            let p = program(&temp.0, id);
            fs::write(&p.exe, [0; 1000]).unwrap();
            fs::write(p.dir.join(RECORD), "").unwrap();
            set_age(&p.dir.join(RECORD), 100 * (i as u64 + 1));
        }
        let other = temp.0.join("not ours");
        fs::create_dir(&other).unwrap();
        assert_eq!(size(&temp.0), (3, 3000));

        // The oldest is cc, but it is in use right now.
        trim_to(&temp.0, &temp.0.join(ids[2]), 2500);
        assert!(temp.0.join(ids[0]).exists() && temp.0.join(ids[2]).exists());
        assert!(!temp.0.join(ids[1]).exists());

        assert_eq!(clean(&temp.0), (0, 2000));
        assert!(other.exists());
    }
}
