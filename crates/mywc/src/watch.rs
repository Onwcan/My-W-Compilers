//! `mywc watch`: builds and starts a program, and does it again whenever one of its files
//! changes. Works for single files, like `mywc run`, and for projects.

use std::collections::{BTreeMap, BTreeSet};
use std::ffi::OsString;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::args::{Language, Result};
use crate::project::{self, Project, Request, Verb};
use crate::run::{self, Build, Job};
use crate::{cache, win};

/// How often mywc looks at the files. With many files it looks less often, so that this
/// never takes more than a small part of the processor's time.
const PAUSE: Duration = Duration::from_millis(200);
const PART_OF_TIME: u32 = 20;

/// Editors may write a file in several steps, and "save all" writes several files. Nothing
/// has to change for this long before the next build starts.
const QUIET: Duration = Duration::from_millis(150);

/// mywc doesn't look into more folders than that for new files.
const MANY_FOLDERS: usize = 500;

/// Size and time of a file. Nothing if it isn't there.
type State = Option<(u64, u128)>;

fn state(file: &Path) -> State {
    cache::state(file).ok()
}

/// What gets built again and again.
enum Source {
    /// The command line, because `*.c` can mean other files the next time.
    Files(Language, Vec<OsString>),
    Project {
        project: Box<Project>,
        chosen: Option<String>,
    },
}

/// The result of one build.
struct Outcome {
    /// The program and its arguments. Nothing if the build failed.
    program: Option<(PathBuf, Vec<OsString>)>,
    files: Vec<PathBuf>,
    /// More folders in which the compiler looks for headers.
    folders: Vec<PathBuf>,
    /// The program's place in the cache. Ninja has its own for projects.
    place: Option<cache::Program>,
}

impl Source {
    fn build(&mut self) -> Result<Outcome> {
        match self {
            Source::Files(command, args) => {
                let job = Job::new("watch", *command, args.clone())?;
                run::explain_smart_app_control()?;
                let built = !matches!(job.build()?, Build::Failed(_));
                let program = built.then(|| (job.exe().into(), job.arguments().to_vec()));
                Ok(Outcome {
                    program,
                    files: job.files(),
                    folders: job.header_folders(),
                    place: Some(job.program().clone()),
                })
            }
            Source::Project { project, chosen } => {
                run::explain_smart_app_control()?;
                let exe = project.build_program(chosen)?.ok();
                let files = chosen.as_ref().map(|target| project.files(target));
                Ok(Outcome {
                    program: exe.map(|exe| (exe, project.arguments().to_vec())),
                    files: files.unwrap_or_else(|| project.lists()),
                    folders: Vec::new(),
                    place: None,
                })
            }
        }
    }
}

/// After a failed build, nobody knows which files it would have read: a header may be
/// missing, for example. So all sources next to the known files and in the folders with headers
/// count too, and in a project the ones in all folders below.
fn neighbours(files: &[PathBuf], more: &[PathBuf], below: bool) -> Vec<PathBuf> {
    let mut folders: Vec<&Path> = files.iter().filter_map(|f| f.parent()).collect();
    folders.extend(more.iter().map(PathBuf::as_path));
    folders.sort();
    folders.dedup();
    let mut waiting: Vec<PathBuf> = folders.into_iter().map(PathBuf::from).collect();
    let mut seen = BTreeSet::new();
    let mut found = Vec::new();
    while let Some(folder) = waiting.pop().filter(|_| seen.len() < MANY_FOLDERS) {
        let place = if folder.as_os_str().is_empty() { Path::new(".") } else { &folder };
        let entries = std::fs::read_dir(place).into_iter().flatten().flatten();
        if !seen.insert(folder.clone()) {
            continue;
        }
        for entry in entries {
            // The same names as in the other lists: without "./" in front.
            let path = folder.join(entry.file_name());
            if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
                let name = entry.file_name().to_string_lossy().to_lowercase();
                let results = name.starts_with('.') || ["out", "build"].contains(&&*name);
                waiting.extend((below && !results).then_some(path));
                continue;
            }
            // No other text files: one of them may be a log that this very command writes.
            let lists = entry.file_name().eq_ignore_ascii_case("CMakeLists.txt");
            let extension = path.extension().and_then(|e| e.to_str()).unwrap_or("");
            let kinds = [
                "c", "h", "cc", "cpp", "cxx", "hh", "hpp", "hxx", "inc", "inl", "ipp", "rc",
                "cmake",
            ];
            if lists || kinds.contains(&extension.to_ascii_lowercase().as_str()) {
                found.push(path);
            }
        }
    }
    found
}

/// The states that count as "unchanged" after a build that began at `started`. A file that was
/// saved during the build has to start another one. `written` has the files that changed
/// during the last build. If that happens twice in a row, the build itself writes them, and
/// they must not start it again and again.
fn known_states(
    files: Vec<PathBuf>,
    before: &BTreeMap<PathBuf, State>,
    started: SystemTime,
    written: &mut BTreeSet<PathBuf>,
) -> BTreeMap<PathBuf, State> {
    // File times are up to 16 ms behind the precise clock.
    let started = started.duration_since(UNIX_EPOCH).unwrap_or_default().as_nanos();
    let mut known = BTreeMap::new();
    let mut changed = BTreeSet::new();
    for file in files {
        let now = state(&file);
        let old = match before.get(&file) {
            Some(old) => *old,
            None => now.filter(|(_, time)| *time < started),
        };
        if old != now {
            changed.insert(file.clone());
        }
        let state = if written.contains(&file) { now } else { old };
        known.insert(file, state);
    }
    *written = changed;
    known
}

/// A program that runs, with everything that it starts.
struct Running {
    child: Child,
    group: win::Group,
}

impl Running {
    /// Ends the program. After Ctrl+C it gets a moment to end by itself.
    fn stop(mut self, wait: Duration) {
        let clock = Instant::now();
        while clock.elapsed() < wait && matches!(self.child.try_wait(), Ok(None)) {
            std::thread::sleep(Duration::from_millis(20));
        }
        drop(self.group);
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

/// Waits until one of the files changes, and returns its name. Nothing after Ctrl+C. `more`
/// lists files that count too as soon as they are there.
fn wait(
    running: &mut Option<Running>,
    known: &BTreeMap<PathBuf, State>,
    more: impl Fn() -> Vec<PathBuf>,
) -> Option<PathBuf> {
    let mut told = running.is_none();
    loop {
        if win::ctrl_c_pressed() {
            return None;
        }
        if let (false, Some(program)) = (told, running.as_mut()) {
            if let Ok(Some(status)) = program.child.try_wait() {
                let code = status.code().unwrap_or(1);
                run::explain_end(code);
                eprintln!("mywc: the program ended with exit code {code}. Waiting for a change.");
                told = true;
            }
        }
        let clock = Instant::now();
        if let Some((file, _)) = known.iter().find(|(file, old)| state(file) != **old) {
            return Some(file.clone());
        }
        if let Some(new) = more().into_iter().find(|file| !known.contains_key(file)) {
            return Some(new);
        }
        std::thread::sleep(PAUSE.max(clock.elapsed() * PART_OF_TIME));
    }
}

/// Waits until nobody writes these files any more.
fn settle(known: &BTreeMap<PathBuf, State>) {
    let states = || known.keys().map(|file| state(file)).collect::<Vec<_>>();
    let clock = Instant::now();
    let mut last = states();
    while clock.elapsed() < Duration::from_secs(3) && !win::ctrl_c_pressed() {
        std::thread::sleep(QUIET);
        let now = states();
        if now == last {
            return;
        }
        last = now;
    }
}

pub fn watch(command: Language, args: Vec<OsString>) -> Result<i32> {
    let mut source = if project::is_meant(&args) {
        let project = Project::open(Request::parse(Verb::Watch, args)?)?;
        Source::Project { project: Box::new(project), chosen: None }
    } else {
        Source::Files(command, args)
    };
    win::watch_ctrl_c();
    let mut known: BTreeMap<PathBuf, State> = BTreeMap::new();
    let mut written = BTreeSet::new();
    loop {
        let started = SystemTime::now();
        let before = known.keys().map(|file| (file.clone(), state(file))).collect();
        let mut files: Vec<PathBuf> = known.into_keys().collect();
        let (program, folders, place) = match source.build() {
            Ok(outcome) => {
                if outcome.program.is_some() {
                    files.clear();
                }
                files.extend(outcome.files);
                (outcome.program, outcome.folders, outcome.place)
            }
            // The command line itself is wrong.
            Err(e) if files.is_empty() => return Err(e),
            // A file is gone for a moment, for example.
            Err(e) => {
                eprintln!("mywc: {e}");
                (None, Vec::new(), None)
            }
        };
        if win::ctrl_c_pressed() {
            return Ok(0);
        }
        let is_project = matches!(source, Source::Project { .. });
        let named = files.clone();
        let more = || match (&program, &place) {
            // Such as a header that the compiler would take now instead of another one.
            (Some(_), Some(place)) => place.appeared(),
            (Some(_), None) => Vec::new(),
            (None, _) => neighbours(&named, &folders, is_project),
        };
        if program.is_none() {
            files.extend(more());
        }
        known = known_states(files, &before, started, &mut written);

        let mut running = None;
        if let Some((exe, arguments)) = &program {
            if let Some(child) = run::spawn(exe, arguments)? {
                running = Some(Running { group: win::Group::new(&child), child });
            }
        }
        if running.is_none() {
            eprintln!("mywc: waiting for a change. Ctrl+C stops mywc.");
        }
        let changed = wait(&mut running, &known, more);
        if let Some(program) = running {
            let after_ctrl_c =
                if changed.is_none() { Duration::from_secs(2) } else { Duration::ZERO };
            program.stop(after_ctrl_c);
        }
        let Some(changed) = changed else { return Ok(0) };
        settle(&known);
        let name = changed.file_name().unwrap_or(changed.as_os_str()).to_string_lossy();
        eprintln!("\nmywc: {name} changed");
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;

    #[test]
    fn a_file_saved_during_the_build_counts_as_changed() {
        let folder = std::env::temp_dir().join(format!("mywc-test-watch-{}", std::process::id()));
        fs::create_dir_all(&folder).unwrap();
        let [old, new, gone] = ["old.c", "new.h", "gone.h"].map(|name| folder.join(name));
        fs::write(&old, "1").unwrap();
        fs::write(&new, "1").unwrap();
        let before = BTreeMap::from([(old.clone(), state(&old))]);
        fs::write(&old, "22").unwrap();

        let files = vec![old.clone(), new.clone(), gone.clone()];
        let later = SystemTime::now() + Duration::from_secs(10);
        let mut written = BTreeSet::new();
        let known = known_states(files.clone(), &before, later, &mut written);
        assert_ne!(known[&old], state(&old)); // changed since the build began
        assert_eq!(known[&new], state(&new)); // only the build named it, and it is older
        assert_eq!(known[&gone], None);
        let earlier = SystemTime::now() - Duration::from_secs(10);
        let known = known_states(files.clone(), &before, earlier, &mut written);
        assert_ne!(known[&new], state(&new));
        // Again changed during the build: the build itself does it.
        assert_eq!(known[&old], state(&old));
        assert_eq!(written, BTreeSet::from([old.clone(), new.clone()]));
        assert_eq!(known_states(files, &before, earlier, &mut written)[&new], state(&new));

        let deep = folder.join("deep").join("x.cpp");
        for (sub, name) in
            [("deep", "x.cpp"), ("out", "y.cpp"), (".git", "z.c"), ("deep", "x.o"), ("", "log.txt")]
        {
            fs::create_dir_all(folder.join(sub)).unwrap();
            fs::write(folder.join(sub).join(name), "").unwrap();
        }
        for (below, expected) in [(false, vec![&new, &old]), (true, vec![&deep, &new, &old])] {
            let mut near = neighbours(std::slice::from_ref(&old), &[], below);
            near.sort();
            assert_eq!(near.iter().collect::<Vec<_>>(), expected);
        }
        assert!(neighbours(&[old], &[folder.join("deep")], false).contains(&deep));
        fs::remove_dir_all(&folder).unwrap();
    }
}
