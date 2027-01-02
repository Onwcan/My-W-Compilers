//! Projects: `mywc build`, `mywc test`, and `mywc run` without a source file. CMake describes
//! the project, Ninja builds it, CTest tests it, all with our compiler.
//!
//! CMake sees gcc and g++ themselves, with the settings of resources/mywc.cmake. mywc isn't
//! the compiler, so that CMake finds the other tools next to gcc, and its throw-away test
//! programs never get signed.

use std::collections::{BTreeMap, HashSet};
use std::ffi::OsString;
use std::fs::{self, File, TryLockError};
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::process::Command;

use crate::args::{self, Own, Result};
use crate::json::Json;
use crate::start::{self, Output};
use crate::toolchain::Toolchain;
use crate::tools::{self, Tools};
use crate::{cache, certificates, editors, explain, new, pe, place, run, sign, win};

/// Everything that is built, below the project's folder. No other tool uses this name:
/// Visual Studio, for example, puts its own files into out/build.
const FOLDER: &str = "out/mywc";

/// The configs that every project has.
const USUAL_CONFIGS: [&str; 2] = ["debug", "release"];

/// Proves that a build folder is ours, and says what it was made with.
const STAMP: &str = "mywc.txt";
const STAMP_FORMAT: &str = "mywc-build 1";
/// The last line of a stamp, once CMake has finished.
const STAMP_DONE: &str = "done\n";

/// What mywc did with each program after it was linked.
const FINISHED: &str = "mywc-finished.txt";
const FINISHED_FORMAT: &str = "mywc-finished 2";
/// Stands for a signature that isn't from mywc.
const OTHER_SIGNER: &str = "other";
const TEST_RESULTS: &str = "mywc-tests.xml";

/// Variables that CMake reads when it sets up a project.
const CMAKE_VARIABLES: &[&str] = &["CFLAGS", "CXXFLAGS", "LDFLAGS", "RCFLAGS"];

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Verb {
    Build,
    Test,
    Run,
    Watch,
}

impl Verb {
    fn name(self) -> &'static str {
        match self {
            Verb::Build => "build",
            Verb::Test => "test",
            Verb::Run => "run",
            Verb::Watch => "watch",
        }
    }
}

/// A command line for a project, taken apart.
#[derive(Debug)]
pub struct Request {
    verb: Verb,
    folder: PathBuf,
    /// "debug", "release", or the name of a configure preset.
    config: String,
    target: Option<String>,
    clean: bool,
    verbose: bool,
    time: bool,
    own: Own,
    /// `NAME=VALUE` for CMake.
    definitions: Vec<String>,
    /// Everything after `--`: for the program, or for CTest.
    more: Vec<OsString>,
}

/// Whether `run` or `watch` got a project instead of source files.
pub fn is_meant(args: &[OsString]) -> bool {
    let own: Vec<OsString> = args.iter().take_while(|a| *a != "--").cloned().collect();
    let named = |a: &OsString| {
        let a = a.to_string_lossy();
        ["--project", "--target", "--config"].contains(&a.split('=').next().unwrap_or(""))
    };
    own.iter().any(named)
        || (args::input_positions(&args::expand_files(&own)).is_empty()
            && Path::new("CMakeLists.txt").is_file())
}

impl Request {
    pub fn parse(verb: Verb, args: Vec<OsString>) -> Result<Request> {
        let name = verb.name();
        let mut args = args.into_iter();
        let own: Vec<OsString> = args.by_ref().take_while(|a| a != "--").collect();
        let (own, words) = Own::take(own)?;
        let mut request = Request {
            verb,
            folder: ".".into(),
            config: "debug".into(),
            target: None,
            clean: false,
            verbose: false,
            time: false,
            own,
            definitions: Vec::new(),
            more: args.collect(),
        };
        if request.own.timestamp.is_some() && verb != Verb::Build {
            return Err(format!(
                "--mywc-timestamp is for programs that you share, so {name} doesn't take it. Use \
                 it with: mywc build"
            ));
        }
        if verb == Verb::Build && !request.more.is_empty() {
            return Err("build starts nothing, so it takes no arguments after --".into());
        }

        let starts = matches!(verb, Verb::Run | Verb::Watch);
        let mut words = words.into_iter();
        while let Some(word) = words.next() {
            let text = word.to_string_lossy().into_owned();
            let (option, value) = match text.split_once('=') {
                Some((option, value)) if option.starts_with("--") => (option, Some(value)),
                _ => (&*text, None),
            };
            let mut value = || match value {
                Some(value) => Ok(value.to_string()),
                None => words
                    .next()
                    .map(|v| v.to_string_lossy().into_owned())
                    .ok_or_else(|| format!("{option} needs a value")),
            };
            match option {
                "--project" => request.folder = value()?.into(),
                "--config" => request.config = config_name(&value()?)?,
                "--target" if verb != Verb::Test => request.target = Some(value()?),
                "--debug" if starts => request.config = "debug".into(),
                "--fast" if starts => request.config = "release".into(),
                "--time" if verb == Verb::Run => request.time = true,
                "--clean" => request.clean = true,
                "--verbose" => request.verbose = true,
                "-D" => request.definitions.push(value()?),
                _ if option.starts_with("-D") => request.definitions.push(text[2..].into()),
                _ if args::is_source(word.as_ref()) => {
                    return Err(format!(
                        "{name} takes a project here, not single files such as {text}. For files: \
                         mywc {}",
                        if starts { "run main.c" } else { "main.c -o main" }
                    ))
                }
                _ => return Err(format!("{name} doesn't know {text}; see: mywc help")),
            }
        }
        if let Some(bad) = request.definitions.iter().find(|d| !d.contains('=')) {
            return Err(format!("-D{bad}: CMake needs a name and a value, such as -DNAME=ON"));
        }
        if request.definitions.iter().any(|d| d.contains(['\n', '\r'])) {
            return Err("a value for CMake can't have several lines".into());
        }
        Ok(request)
    }
}

/// The names of the two usual configs may have capital letters, as CMake writes them.
fn config_name(text: &str) -> Result<String> {
    if let Some(usual) = USUAL_CONFIGS.iter().find(|c| text.eq_ignore_ascii_case(c)) {
        return Ok(usual.to_string());
    }
    // It becomes the name of a folder.
    match new::problem_with_name(text) {
        Some(problem) => Err(format!("--config {text}: {problem}")),
        None => Ok(text.into()),
    }
}

/// The part of `NAME=VALUE` or `NAME:TYPE=VALUE` that says which setting it is.
fn definition_name(definition: &str) -> &str {
    definition.split([':', '=']).next().unwrap_or(definition)
}

#[derive(Debug, PartialEq, Eq, Clone, Copy)]
enum Kind {
    Program,
    Dll,
    Other,
}

/// Something that the project builds, as CMake's File API describes it.
#[derive(Debug)]
pub struct Target {
    pub name: String,
    /// CMake's own name for it, and those of the targets that it needs.
    id: String,
    needs: Vec<String>,
    kind: Kind,
    /// The program or library.
    pub file: PathBuf,
    /// Where its CMakeLists.txt keeps its files, below the build folder.
    place: String,
    cpp: bool,
}

impl Target {
    /// `tests`: the text of the files that name the tests.
    fn is_test(&self, tests: &str) -> bool {
        let file = self.file.to_string_lossy().replace('\\', "/");
        // A path with a $ is [[path]] or, in older versions of CMake, "path" with \$ in it.
        [format!("\"{file}\""), format!("[{file}]"), format!("\"{}\"", file.replace('$', "\\$"))]
            .iter()
            .any(|written| tests.contains(written))
    }
}

/// A target and everything that it needs, directly or not: what Ninja builds for it. Without a
/// name, all targets.
fn with_needs<'a>(targets: &'a [Target], name: Option<&str>) -> Vec<&'a Target> {
    let Some(name) = name else { return targets.iter().collect() };
    let mut found: Vec<&Target> = targets.iter().filter(|t| t.name == name).collect();
    let mut next = 0;
    while let Some(target) = found.get(next).copied() {
        for needed in targets.iter().filter(|t| target.needs.contains(&t.id)) {
            if !found.iter().any(|known| known.id == needed.id) {
                found.push(needed);
            }
        }
        next += 1;
    }
    found
}

pub struct Project {
    request: Request,
    /// The folder with the main CMakeLists.txt.
    source: PathBuf,
    folder: PathBuf,
    toolchain: Toolchain,
    tools: Tools,
}

/// A program or DLL that has everything it needs outside of the toolchain.
#[derive(Debug, Default, PartialEq, Eq)]
struct Finished {
    /// Size and time of the file. If they are different now, it was linked again.
    state: (u64, u128),
    /// The thumbprint of the certificate that mywc has signed it with, or nothing.
    signer: String,
    /// The server that its time stamp is from, or nothing.
    server: String,
}

fn read_finished(text: &str) -> BTreeMap<PathBuf, Finished> {
    let entry = |line: &str| {
        let mut fields = line.splitn(5, '\t');
        let mut next = || fields.next();
        let state = (next()?.parse().ok()?, next()?.parse().ok()?);
        let (signer, server) = (next()?.into(), next()?.into());
        Some((next()?.into(), Finished { state, signer, server }))
    };
    match text.split_once('\n') {
        Some((FINISHED_FORMAT, entries)) => entries.lines().filter_map(entry).collect(),
        _ => BTreeMap::new(),
    }
}

fn finished_text(all: &BTreeMap<PathBuf, Finished>) -> String {
    let mut text = format!("{FINISHED_FORMAT}\n");
    for (file, Finished { state: (size, time), signer, server }) in all {
        text.push_str(&format!("{size}\t{time}\t{signer}\t{server}\t{}\n", file.display()));
    }
    text
}

impl Project {
    pub fn open(request: Request) -> Result<Project> {
        let shown = request.folder.display().to_string();
        let source = std::path::absolute(&request.folder)
            .map_err(|e| format!("can't use the folder {shown}: {e}"))?;
        if !source.join("CMakeLists.txt").is_file() {
            let here = if shown == "." { "this folder".into() } else { shown };
            return Err(format!(
                "there is no CMakeLists.txt in {here}. {} works with projects.\nTo start a new \
                 one: mywc new hello. For single files: mywc run main.c, or mywc main.c -o main",
                request.verb.name()
            ));
        }
        if let Some(reason) = place::cant_build_in(&source).or_else(place::endless_temp) {
            return Err(reason);
        }
        let toolchain = Toolchain::find()?;
        let tools = tools::get()?;
        // A build can start programs of the project, and nobody may be there to close a dialog.
        win::no_error_dialogs();
        let folder = clean_path(&source.join(FOLDER).join(&request.config));
        let project = Project { request, source, folder, toolchain, tools };
        let config = &project.request.config;
        if !USUAL_CONFIGS.contains(&config.as_str()) {
            let presets = project.presets()?;
            if !presets.contains(config) {
                return Err(format!(
                    "there is no config {config}. Use debug, release, or the name of a configure \
                     preset of this project{}{}",
                    if presets.is_empty() { "" } else { ": " },
                    presets.join(", ")
                ));
            }
        }
        Ok(project)
    }

    /// The build folder as the user sees it from the project's folder.
    fn shown_folder(&self) -> String {
        clean_path(&Path::new(FOLDER).join(&self.request.config)).display().to_string()
    }

    /// One mywc at a time: a build in the editor and `watch` would disturb each other. The
    /// lock ends with the value.
    fn lock(&self) -> Result<File> {
        let failed = |e: std::io::Error| format!("can't write to {}: {e}", self.folder.display());
        let all = self.source.join(FOLDER);
        fs::create_dir_all(&all).map_err(failed)?;
        // Git leaves the folder alone in every project.
        let ignore = all.join(".gitignore");
        if !ignore.exists() {
            fs::write(&ignore, "# Made by mywc. Everything here can be built again.\n*\n")
                .map_err(failed)?;
        }
        let lock = File::create(all.join(format!("{}.lock", self.request.config)));
        let lock = lock.map_err(failed)?;
        if let Err(TryLockError::WouldBlock) = lock.try_lock() {
            eprintln!("mywc: waiting for another mywc that builds this project");
            lock.lock().map_err(failed)?;
        }
        Ok(lock)
    }

    /// A tool that works in the build folder. The project's own commands find our gcc. No
    /// input: that is for the program of `run`.
    fn command(&self, program: &Path) -> Command {
        let mut command = Command::new(program);
        command.current_dir(&self.folder);
        if let Some(path) = path_with(vec![self.toolchain.bin()]) {
            command.env("PATH", path);
        }
        // The first one changes the output that mywc reads. The others are for Visual Studio,
        // and CMake refuses them together with Ninja.
        for name in ["NINJA_STATUS", "CMAKE_GENERATOR_PLATFORM", "CMAKE_GENERATOR_TOOLSET"] {
            command.env_remove(name);
        }
        command
    }

    /// Runs a tool in the terminal and returns its exit code. When a program follows, the
    /// output goes to the error output, so that the program has the normal one for itself.
    fn show(&self, mut command: Command, hidden: bool) -> Result<i32> {
        let output = match self.request.verb {
            _ if hidden => Output::Hidden,
            Verb::Run | Verb::Watch => Output::AsMessages,
            _ => Output::Shown,
        };
        let console = win::Utf8Console::new();
        let ended = start::run(&mut command, false, output);
        drop(console);
        Ok(ended.map_err(|e| cant_start(&command, &e))?.code)
    }

    /// Runs a tool and returns whether it succeeded, its output and its messages.
    fn output(&self, program: &Path, args: &[&str]) -> Result<(bool, String, String)> {
        let mut command = self.command(program);
        command.args(args);
        let ended = start::run(&mut command, false, Output::Caught);
        let ended = ended.map_err(|e| cant_start(&command, &e))?;
        let text = |bytes: &[u8]| String::from_utf8_lossy(bytes).into_owned();
        Ok((ended.code == 0, text(&ended.output), text(&ended.messages)))
    }

    /// What the build folder has to be made with, as the text of its stamp. CMake's settings
    /// from earlier builds stay until `--clean`.
    fn stamp(&self, old: &str) -> String {
        let mut settings: Vec<String> =
            old.lines().filter_map(|l| l.strip_prefix("setting ")).map(String::from).collect();
        let own = &self.request.own;
        let mut new = self.request.definitions.clone();
        new.extend(own.dynamic.then(|| "MYWC_DYNAMIC=ON".into()));
        new.extend((!own.utf8).then(|| "MYWC_NO_UTF8=ON".into()));
        new.extend(own.stack.map(|size| format!("MYWC_STACK={size}")));
        for setting in new {
            settings.retain(|s| definition_name(s) != definition_name(&setting));
            settings.push(setting);
        }
        settings.sort();

        let compilers = ["gcc.exe", "g++.exe"].map(|name| self.toolchain.bin().join(name));
        let [gcc, gpp] = &compilers;
        let mut key =
            run::tools_key(&self.toolchain, &[gcc, gpp, &self.tools.cmake, &self.tools.ninja]);
        for name in CMAKE_VARIABLES {
            key.add(std::env::var_os(name).unwrap_or_default().as_encoded_bytes());
        }
        // CMake itself doesn't notice changes in these two.
        for name in ["CMakePresets.json", "CMakeUserPresets.json"] {
            key.add(&fs::read(self.source.join(name)).unwrap_or_default());
        }
        let mut text = format!(
            "{STAMP_FORMAT}\nmywc made this folder and can make it again, so you can delete it.\n\
             project {}\nmade with {}\n",
            self.source.display(),
            key.hex()
        );
        for setting in settings {
            text.push_str(&format!("setting {setting}\n"));
        }
        text
    }

    /// Makes the build folder ready: CMake runs if something changed that matters for it.
    /// Returns an exit code if that failed.
    fn set_up(&self) -> Result<Option<i32>> {
        let failed = self.set_up_folder()?;
        self.help_editors();
        Ok(failed)
    }

    /// CMake writes down how it compiles each file, and editors ask that compiler for its headers.
    fn help_editors(&self) {
        let Some(compiler) = editors::compiler() else { return };
        let list = self.folder.join("compile_commands.json");
        let Ok(old) = fs::read_to_string(&list) else { return };
        let new = editors::name_compiler(&old, &self.toolchain.bin(), &compiler);
        if new != old {
            let _ = fs::write(&list, new);
        }
    }

    fn set_up_folder(&self) -> Result<Option<i32>> {
        let folder = &self.folder;
        let failed = |e: std::io::Error| format!("can't write to {}: {e}", folder.display());
        let stamp = folder.join(STAMP);
        // Every build reads these two.
        let needed = [stamp.clone(), self.source.join("CMakePresets.json")];
        if let Some(reason) = place::not_fetched(needed) {
            return Err(reason);
        }
        let mut old = fs::read_to_string(&stamp).unwrap_or_default();
        let empty = fs::read_dir(folder).map_or(true, |mut entries| entries.next().is_none());
        if !empty && old.lines().next() != Some(STAMP_FORMAT) {
            return Err(format!(
                "{} isn't from mywc, so mywc leaves it alone. Rename or delete it",
                folder.display()
            ));
        }
        if self.request.clean && !empty {
            if let Err(e) = fs::remove_dir_all(folder) {
                // Still ours, although the stamp may be gone.
                let _ = fs::write(&stamp, STAMP_FORMAT);
                return Err(format!(
                    "can't delete {}: {e}\nA program from this folder may still be running",
                    folder.display()
                ));
            }
            old.clear();
        }
        let wanted = self.stamp(&old);
        if old.strip_suffix(STAMP_DONE) == Some(&wanted) {
            return self.set_up_again();
        }

        // CMake answers these two questions about the project in its File API.
        let api = folder.join(".cmake/api/v1/query/client-mywc");
        fs::create_dir_all(&api).map_err(failed)?;
        for question in ["codemodel-v2", "cmakeFiles-v1"] {
            fs::write(api.join(question), "").map_err(failed)?;
        }
        fs::write(&stamp, &wanted).map_err(failed)?;

        let mut cmake = self.command(&self.tools.cmake);
        cmake.current_dir(&self.source);
        if !old.is_empty() && old != wanted {
            cmake.arg("--fresh");
        }
        let config = &self.request.config;
        if self.presets()?.contains(config) {
            cmake.args(["--preset", config]);
        }
        // The project can overrule what the variables say, in a preset or in CMakeLists.txt.
        match config.as_str() {
            "debug" => cmake.env("CMAKE_BUILD_TYPE", "Debug"),
            "release" => cmake.env("CMAKE_BUILD_TYPE", "Release"),
            _ => &mut cmake,
        };
        cmake.env("CMAKE_EXPORT_COMPILE_COMMANDS", "ON").env("CMAKE_COLOR_DIAGNOSTICS", "ON");
        cmake.arg("-S").arg(&self.source).arg("-B").arg(folder).args(["-G", "Ninja"]);
        for (name, file) in [
            ("CMAKE_MAKE_PROGRAM", self.tools.ninja.clone()),
            ("CMAKE_TOOLCHAIN_FILE", self.toolchain.link.dir.join("mywc.cmake")),
        ] {
            let mut setting = OsString::from(format!("-D{name}="));
            setting.push(file);
            cmake.arg(setting);
        }
        cmake.args(
            wanted.lines().filter_map(|l| l.strip_prefix("setting ")).map(|s| format!("-D{s}")),
        );

        eprintln!("mywc: setting up {} with CMake", self.shown_folder());
        place::note_hidden(&self.source.join("out"));
        let code = self.show(cmake, !self.request.verbose)?;
        if code != 0 {
            self.explain_failure();
            eprintln!("mywc: {}", explain::SET_UP_FAILED);
            if let Some(reason) = place::deep_project(&self.source) {
                eprintln!("mywc: {reason}");
            }
            return Ok(Some(code));
        }
        fs::write(&stamp, wanted + STAMP_DONE).map_err(failed)?;
        let shares = |t: &Target| t.kind == Kind::Dll && t.cpp;
        if !self.setting_is_on("MYWC_DYNAMIC") && self.targets()?.iter().any(shares) {
            eprintln!("mywc: {}", explain::PROJECT_WITH_DLLS);
        }
        Ok(None)
    }

    /// After a failed build: names a reason that isn't in the project itself.
    fn explain_failure(&self) {
        self.toolchain.explain_failure();
        if let Some(reason) = place::project_not_fetched(&self.source) {
            eprintln!("mywc: {reason}");
        }
    }

    /// Ninja knows which files CMake has read, and runs it again if one of them changed. This
    /// is separate from the build, so that errors in CMakeLists.txt are told apart.
    fn set_up_again(&self) -> Result<Option<i32>> {
        let (ok, text, messages) = self.output(&self.tools.ninja, &["build.ninja"])?;
        let noise = ["-- ", "[0/1] ", "ninja: no work", "ninja: error: rebuilding", "FAILED: "];
        // CMake writes to Ninja's own output and error output here.
        let lines: Vec<&str> = text
            .lines()
            .chain(messages.lines())
            .filter(|l| !noise.iter().any(|n| l.starts_with(n)))
            .filter(|l| !l.contains("--regenerate-during-build"))
            .collect();
        let shown = lines.join("\n");
        if !shown.trim().is_empty() {
            let console = win::Utf8Console::new();
            eprintln!("{}\n", shown.trim());
            drop(console);
        }
        if !ok {
            self.explain_failure();
            eprintln!("mywc: {}", explain::SET_UP_FAILED);
        }
        Ok((!ok).then_some(1))
    }

    /// The configure presets that work on this PC. CMake knows about conditions, hidden presets
    /// and files that include others.
    fn presets(&self) -> Result<Vec<String>> {
        let there = |name: &str| self.source.join(name).is_file();
        if !there("CMakePresets.json") && !there("CMakeUserPresets.json") {
            return Ok(Vec::new());
        }
        let mut cmake = self.command(&self.tools.cmake);
        cmake.current_dir(&self.source).arg("--list-presets=configure");
        let ended = start::run(&mut cmake, false, Output::Caught);
        let ended = ended.map_err(|e| cant_start(&cmake, &e))?;
        if ended.code != 0 {
            return Err(format!(
                "CMake can't read the presets of this project:\n{}",
                String::from_utf8_lossy(&ended.messages).trim()
            ));
        }
        Ok(preset_names(&String::from_utf8_lossy(&ended.output)))
    }

    fn setting_is_on(&self, name: &str) -> bool {
        // From the cache, because a preset can set it too.
        let cache = fs::read_to_string(self.folder.join("CMakeCache.txt")).unwrap_or_default();
        let value = cache.lines().find(|l| definition_name(l) == name && l.contains('='));
        value.and_then(|l| l.split_once('=')).is_some_and(|(_, value)| {
            ["1", "ON", "YES", "TRUE", "Y"].contains(&value.to_uppercase().as_str())
        })
    }

    /// CMake's newest answer to one of our questions.
    fn answer(&self, question: &str) -> Option<Json> {
        let folder = self.folder.join(".cmake/api/v1/reply");
        let index = fs::read_dir(&folder)
            .ok()?
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .filter(|name| name.starts_with("index-"))
            .max()?;
        let read = |name: &str| Json::parse(&fs::read_to_string(folder.join(name)).ok()?);
        let index = read(&index)?;
        read(index.get("reply")?.get("client-mywc")?.get(question)?.get("jsonFile")?.text()?)
    }

    pub fn targets(&self) -> Result<Vec<Target>> {
        self.read_targets().ok_or_else(|| {
            format!(
                "CMake's description of the project isn't readable. This makes a new one: mywc {} \
                 --clean",
                self.request.verb.name()
            )
        })
    }

    fn read_targets(&self) -> Option<Vec<Target>> {
        let model = self.answer("codemodel-v2")?;
        let mut targets = Vec::new();
        for entry in model.get("configurations")?.list().first()?.get("targets")?.list() {
            let file = Path::new(".cmake/api/v1/reply").join(entry.get("jsonFile")?.text()?);
            let target = Json::parse(&fs::read_to_string(self.folder.join(file)).ok()?)?;
            targets.push(self.read_target(&target)?);
        }
        targets.sort_by(|a, b| a.name.cmp(&b.name));
        Some(targets)
    }

    fn read_target(&self, target: &Json) -> Option<Target> {
        let text = |json: &Json, name: &str| json.get(name)?.text().map(String::from);
        let kind = match target.get("type")?.text()? {
            "EXECUTABLE" => Kind::Program,
            "SHARED_LIBRARY" | "MODULE_LIBRARY" => Kind::Dll,
            _ => Kind::Other,
        };
        let name = text(target, "nameOnDisk").unwrap_or_default();
        let files: Vec<String> = target
            .get("artifacts")
            .map(|a| a.list().iter().filter_map(|a| text(a, "path")).collect())
            .unwrap_or_default();
        let file = files.iter().find(|f| f.rsplit('/').next() == Some(&name)).or(files.first());
        let groups = target.get("compileGroups").map(Json::list).unwrap_or_default();
        let needs = target.get("dependencies").map(Json::list).unwrap_or_default();
        Some(Target {
            name: text(target, "name")?,
            id: text(target, "id")?,
            needs: needs.iter().filter_map(|needed| text(needed, "id")).collect(),
            kind,
            file: clean_path(&self.folder.join(file.map_or("", String::as_str))),
            place: target.get("paths").and_then(|p| text(p, "build")).unwrap_or_default(),
            cpp: groups.iter().any(|g| text(g, "language").as_deref() == Some("CXX")),
        })
    }

    /// The program that `run` and `watch` start. If there are several, the user decides.
    pub fn choose<'a>(&self, targets: &'a [Target]) -> Result<&'a Target> {
        let mut programs: Vec<&Target> =
            targets.iter().filter(|t| t.kind == Kind::Program).collect();
        let names =
            |list: &[&Target]| list.iter().map(|t| t.name.as_str()).collect::<Vec<_>>().join(", ");
        if let Some(wanted) = &self.request.target {
            let found = programs.iter().find(|t| t.name == *wanted);
            return found.copied().ok_or_else(|| match &programs[..] {
                [] => "this project has no program".into(),
                _ => format!("this project has no program {wanted}. It has: {}", names(&programs)),
            });
        }
        if programs.is_empty() {
            return Err(
                "this project builds no program, only libraries. Its tests: mywc test".into()
            );
        }
        // Programs that are only tests don't count, if there are others.
        let tests = self.test_files(targets);
        if programs.iter().any(|t| !t.is_test(&tests)) {
            programs.retain(|t| !t.is_test(&tests));
        }
        if let [only] = programs[..] {
            return Ok(only);
        }
        let mut question = String::from("mywc: this project has several programs:\n");
        for (i, program) in programs.iter().enumerate() {
            question.push_str(&format!("  {}  {}\n", i + 1, program.name));
        }
        question.push_str(&format!("Which one? [1-{}] ", programs.len()));
        let Some(answer) = tools::ask(&question) else {
            return Err(format!(
                "this project has several programs: {}. Choose one, for example: mywc {} --target {}",
                names(&programs),
                self.request.verb.name(),
                programs[0].name
            ));
        };
        let number = answer.parse::<usize>().ok().and_then(|n| programs.get(n.checked_sub(1)?));
        let named = programs.iter().find(|t| t.name == answer);
        number.or(named).copied().ok_or_else(|| "no program was chosen".into())
    }

    /// The text of CMake's files that name the tests, for finding out which programs are tests.
    /// CTest itself can't say that before they are built.
    fn test_files(&self, targets: &[Target]) -> String {
        let mut places: Vec<&str> = targets.iter().map(|t| t.place.as_str()).collect();
        places.push(".");
        places.sort();
        places.dedup();
        let files = places.iter().map(|p| self.folder.join(p).join("CTestTestfile.cmake"));
        files.filter_map(|file| fs::read_to_string(file).ok()).collect()
    }

    /// What Ninja still has to do for a target, or for everything. Nothing if it can't say
    /// that, for example because a source file is missing.
    fn steps_left(&self, target: Option<&str>) -> Result<Option<Vec<String>>> {
        let args = [&["-n"][..], target.as_slice()].concat();
        let (ok, text, _) = self.output(&self.tools.ninja, &args)?;
        let step = |line: &str| Some(line.strip_prefix('[')?.split_once("] ")?.1.to_string());
        Ok(ok.then(|| text.lines().filter_map(step).collect()))
    }

    /// Compiles and links. Returns an exit code if that failed.
    fn compile(&self, target: Option<&str>, targets: &[Target]) -> Result<Option<i32>> {
        // "ninja: no work to do." would stand in front of every program's output.
        if self.request.verb != Verb::Build && self.steps_left(target)? == Some(vec![]) {
            return Ok(None);
        }
        let mut ninja = self.command(&self.tools.ninja);
        ninja.args(self.request.verbose.then_some("-v")).args(target);
        let code = self.show(ninja, false)?;
        if code == 0 {
            return Ok(None);
        }
        self.explain_failure();
        let left = self.steps_left(target)?.unwrap_or_default();
        let linking = !left.is_empty() && left.iter().all(|step| step.starts_with("Linking "));
        let in_use = |file: &Path| {
            let opened = File::options().write(true).open(file);
            opened.is_err_and(|e| e.raw_os_error() == Some(win::ERROR_IN_USE))
        };
        match targets.iter().find(|t| linking && t.kind != Kind::Other && in_use(&t.file)) {
            Some(target) => eprintln!(
                "mywc: {} is still running, so it can't be replaced. Close it and try again.",
                target.name
            ),
            None if linking => eprintln!("mywc: {}", explain::LINK_FAILED),
            None => eprintln!("mywc: the project isn't built; the messages above say why."),
        }
        Ok(Some(code))
    }

    /// Gives new programs and DLLs what they need outside of the toolchain: GCC's runtime
    /// DLLs, if they use them, and a signature, if the user wants one. `wanted` is the target
    /// that was built, if not all: programs that it doesn't need stay as they are.
    fn finish(&self, targets: &[Target], wanted: Option<&str>) -> Result<()> {
        let own = &self.request.own;
        let certificate = match self.request.verb {
            Verb::Build => own.sign.then(sign::chosen).flatten(),
            _ => sign::chosen_for_run(own.sign),
        };
        if own.timestamp.is_some() && certificate.is_none() {
            return Err(
                "--mywc-timestamp needs a signature. To sign what you build: mywc sign on".into()
            );
        }
        let note = self.folder.join(FINISHED);
        let old = fs::read_to_string(&note).unwrap_or_default();
        let mut all = read_finished(&old);
        // mywc 0.3.0 wrote only the certificate, after it had signed everything.
        let time = |file: &Path| fs::metadata(file).and_then(|m| m.modified()).ok();
        let old_signer = Some(old).filter(|old| old.len() == 40).zip(time(&note));
        let save = |all: &BTreeMap<PathBuf, Finished>| {
            fs::write(&note, finished_text(all))
                .map_err(|e| format!("can't write {}: {e}", note.display()))
        };
        let mut result = Ok(());
        let built = with_needs(targets, wanted);
        for target in targets.iter().filter(|t| t.kind != Kind::Other) {
            let file = &target.file;
            let is_built = built.iter().any(|t| t.id == target.id);
            let Ok(state) = cache::state(file) else { continue }; // not built
            if all.get(file).is_none_or(|done| done.state != state) {
                let signer = match &old_signer {
                    Some((signer, end)) if time(file) <= Some(*end) && pe::is_signed(file) => {
                        signer
                    }
                    _ => "",
                };
                if is_built {
                    for name in self.toolchain.copy_runtime(file)? {
                        eprintln!("mywc: copied {name} next to {}", file.display());
                    }
                } else if signer.is_empty() {
                    continue; // for the build that it belongs to
                }
                all.insert(
                    file.clone(),
                    Finished { state, signer: signer.into(), ..<_>::default() },
                );
            }
            let Some(done) = all.get_mut(file).filter(|_| is_built && result.is_ok()) else {
                continue;
            };
            result = self.sign(file, done, certificate.as_deref());
            if done.state != state {
                // At once: without this note, mywc wouldn't know its own signature again.
                save(&all)?;
            }
        }
        save(&all)?;
        match result {
            // An error, so that nobody shares the program and thinks that it is signed.
            Err(e) if self.request.verb == Verb::Build => Err(e),
            Err(e) => {
                eprintln!("mywc: {}: {e}", explain::NOT_SIGNED);
                Ok(()) // the next run tries again
            }
            Ok(()) => Ok(()),
        }
    }

    /// Gives a program or DLL the signature that this build wants, also if nothing was linked
    /// again. Changes only signatures that are from mywc: a project can sign by itself.
    fn sign(&self, file: &Path, done: &mut Finished, certificate: Option<&str>) -> Result<()> {
        let server = self.request.own.timestamp.as_deref();
        let build = self.request.verb == Verb::Build;
        match certificate {
            Some(wanted) => {
                if done.signer == wanted && server.is_none_or(|server| server == done.server) {
                    return Ok(());
                }
                let first = done.signer.is_empty();
                if done.signer == OTHER_SIGNER || first && pe::is_signed(file) {
                    if first || server.is_some() {
                        eprintln!("mywc: {} {}", file.display(), explain::OTHER_SIGNATURE);
                    }
                    done.signer = OTHER_SIGNER.into();
                    return Ok(());
                }
                sign::sign(file, wanted, server).map_err(|e| match build {
                    true => format!(
                        "{} is built, but {}: {e}\nTo build without a signature: --mywc-no-sign, \
                         or for all builds: mywc sign off",
                        file.display(),
                        if first { "not signed" } else { "still has its old signature" }
                    ),
                    false => e,
                })?;
                done.signer = wanted.into();
                done.server = server.unwrap_or_default().into();
            }
            // "run" doesn't sign on most PCs, but it leaves the signature of a build alone.
            None if build && !["", OTHER_SIGNER].contains(&&*done.signer) => {
                certificates::remove_signature(file)?;
                done.signer.clear();
                done.server.clear();
            }
            None => return Ok(()),
        }
        done.state = cache::state(file).map_err(|e| format!("lost {}: {e}", file.display()))?;
        Ok(())
    }

    /// Everything up to the finished program that `run` and `watch` start, or an exit code.
    /// `chosen` keeps the answer of the user for the next time.
    pub fn build_program(
        &self,
        chosen: &mut Option<String>,
    ) -> Result<std::result::Result<PathBuf, i32>> {
        let _lock = self.lock()?;
        if let Some(code) = self.set_up()? {
            return Ok(Err(code));
        }
        let targets = self.targets()?;
        let kept = targets.iter().find(|t| Some(&t.name) == chosen.as_ref());
        let program = match kept {
            Some(target) => target,
            None => self.choose(&targets)?,
        };
        *chosen = Some(program.name.clone());
        if let Some(code) = self.compile(Some(&program.name), &targets)? {
            return Ok(Err(code));
        }
        self.finish(&targets, Some(&program.name))?;
        find_own_dlls(&targets);
        Ok(Ok(program.file.clone()))
    }

    /// The files whose changes matter for a target: sources, headers and CMake's own files.
    /// Nothing that the build itself writes, because that would start it again.
    pub fn files(&self, target: &str) -> Vec<PathBuf> {
        let ninja = |args: &[&str]| match self.output(&self.tools.ninja, args) {
            Ok((true, text, _)) => text,
            _ => String::new(),
        };
        // Names with spaces are in quotation marks.
        let inputs = ninja(&["-t", "inputs", target]);
        let mut files: Vec<String> =
            inputs.lines().map(|line| line.trim_matches('"').to_string()).collect();
        let headers = headers(&ninja(&["-t", "deps"]), &files);
        files.extend(headers);
        let outputs = ninja(&["-t", "targets", "all"]);
        let written: HashSet<&str> =
            outputs.lines().filter_map(|l| l.rsplit_once(": ").map(|(file, _)| file)).collect();
        files.retain(|f| !written.contains(f.as_str()));

        let mut files: Vec<PathBuf> =
            files.iter().map(|file| clean_path(&self.folder.join(file))).collect();
        files.extend(self.lists());
        let ours = clean_path(&self.source.join(FOLDER));
        files.retain(|f| !f.starts_with(&self.toolchain.root) && !f.starts_with(&ours));
        files.sort();
        files.dedup();
        files
    }

    /// The files that describe the project: CMakeLists.txt, what it includes, and presets.
    pub fn lists(&self) -> Vec<PathBuf> {
        let names = ["CMakeLists.txt", "CMakePresets.json", "CMakeUserPresets.json"];
        let mut files: Vec<PathBuf> = names.map(|name| self.source.join(name)).into();
        for input in self.answer("cmakeFiles-v1").iter().filter_map(|a| a.get("inputs")) {
            let foreign = |file: &&Json| {
                ["isGenerated", "isExternal", "isCMake"]
                    .iter()
                    .any(|name| file.get(name) == Some(&Json::Truth(true)))
            };
            let own = input.list().iter().filter(|f| !foreign(f));
            files.extend(
                own.filter_map(|f| Some(clean_path(&self.source.join(f.get("path")?.text()?)))),
            );
        }
        files.sort();
        files.dedup();
        files
    }

    /// What comes after `--`.
    pub fn arguments(&self) -> &[OsString] {
        &self.request.more
    }

    /// The names of the tests that Smart App Control didn't let run, and whether every test
    /// that failed is one of them.
    fn blocked_tests(&self) -> (Vec<String>, bool) {
        let results = fs::read(self.folder.join(TEST_RESULTS)).unwrap_or_default();
        blocked_tests(&String::from_utf8_lossy(&results))
    }
}

fn cant_start(command: &Command, error: &std::io::Error) -> String {
    let program = Path::new(command.get_program());
    match error.raw_os_error() {
        Some(win::ERROR_BLOCKED) => format!(
            "Windows Smart App Control blocked {}. mywc can use the official version instead: mywc \
             tools install",
            program.display()
        ),
        _ => format!("can't start {}: {error}", program.display()),
    }
}

/// One kind of slash, and no "." in the middle.
fn clean_path(path: &Path) -> PathBuf {
    path.components().collect()
}

/// `  "debug" - Debug build`: the names in CMake's list of presets.
fn preset_names(text: &str) -> Vec<String> {
    let name = |line: &str| Some(line.trim().strip_prefix('"')?.split_once('"')?.0.to_string());
    text.lines().filter_map(name).collect()
}

/// The headers that Ninja has noted for some object files: `x.obj: #deps 2, ...`, then one
/// line for each file, then an empty line.
fn headers(text: &str, objects: &[String]) -> Vec<String> {
    let mut found = Vec::new();
    let mut wanted = false;
    for line in text.lines() {
        match line.strip_prefix("    ") {
            Some(file) => found.extend(wanted.then(|| file.to_string())),
            None => {
                let object = line.rsplit_once(": #deps ").map(|(object, _)| object);
                wanted = object.is_some_and(|o| objects.iter().any(|known| known == o));
            }
        }
    }
    found
}

/// The tests in CTest's result file (JUnit's format) that didn't start or lost a DLL to Smart
/// App Control, and whether no other test failed.
fn blocked_tests(xml: &str) -> (Vec<String>, bool) {
    let value = |text: &str, name: &str| {
        let start = text.find(&format!(" {name}=\""))? + name.len() + 3;
        let value = text[start..].split('"').next()?;
        let mut value = value.to_string();
        for (code, letter) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] {
            value = value.replace(code, letter);
        }
        Some(value)
    };
    let mut blocked = Vec::new();
    let mut only = true;
    for test in xml.split("<testcase ").skip(1) {
        // Everything after that was written by the test itself.
        let test = format!(" {}", test.split("<system-out>").next().unwrap_or(test));
        let status = value(&test, "status").unwrap_or_default();
        let message = value(&test, "message").unwrap_or_default();
        if message == "BAD_COMMAND" || message.to_lowercase().contains("0xc0e90002") {
            blocked.extend(value(&test, "name"));
        } else if status != "run" && status != "disabled" {
            only = false;
        }
    }
    (blocked, only)
}

/// Windows looks for DLLs next to the program and on PATH. CMake puts the DLLs of a project
/// into other folders than its programs, so these go onto PATH for the programs we start.
fn find_own_dlls(targets: &[Target]) {
    let mut folders: Vec<PathBuf> = targets
        .iter()
        .filter(|t| t.kind == Kind::Dll)
        .filter_map(|t| t.file.parent().map(PathBuf::from))
        .collect();
    folders.sort();
    folders.dedup();
    if let Some(path) = path_with(folders) {
        std::env::set_var("PATH", path);
    }
}

/// PATH with these folders in front, or nothing if they are there already.
fn path_with(mut folders: Vec<PathBuf>) -> Option<OsString> {
    let old = std::env::var_os("PATH").unwrap_or_default();
    folders.retain(|folder| !std::env::split_paths(&old).any(|known| known == *folder));
    if folders.is_empty() {
        return None;
    }
    std::env::join_paths(folders.into_iter().chain(std::env::split_paths(&old))).ok()
}

/// `mywc build`
pub fn build(args: Vec<OsString>) -> Result<i32> {
    let project = Project::open(Request::parse(Verb::Build, args)?)?;
    let _lock = project.lock()?;
    if let Some(code) = project.set_up()? {
        return Ok(code);
    }
    let targets = project.targets()?;
    let wanted = project.request.target.as_deref();
    if let Some(name) = wanted.filter(|name| !targets.iter().any(|t| t.name == **name)) {
        let names: Vec<&str> = targets.iter().map(|t| t.name.as_str()).collect();
        return Err(format!("this project has no target {name}. It has: {}", names.join(", ")));
    }
    if let Some(code) = project.compile(wanted, &targets)? {
        return Ok(code);
    }
    project.finish(&targets, wanted)?;
    let built = |t: &&Target| {
        t.kind != Kind::Other && wanted.is_none_or(|name| t.name == name) && t.file.is_file()
    };
    let shown: Vec<String> = targets
        .iter()
        .filter(built)
        .map(|t| t.file.strip_prefix(&project.source).unwrap_or(&t.file).display().to_string())
        .collect();
    match &shown[..] {
        [] => println!("Built: {}", project.shown_folder()),
        [some @ .., last] if some.len() < 10 => {
            println!("Built: {}{last}", some.iter().map(|s| format!("{s}, ")).collect::<String>());
        }
        many => println!("Built {} programs and DLLs in {}", many.len(), project.shown_folder()),
    }
    Ok(0)
}

/// `mywc test`
pub fn test(args: Vec<OsString>) -> Result<i32> {
    let project = Project::open(Request::parse(Verb::Test, args)?)?;
    let lock = project.lock()?;
    if let Some(code) = project.set_up()? {
        return Ok(code);
    }
    let targets = project.targets()?;
    if let Some(code) = project.compile(None, &targets)? {
        return Ok(code);
    }
    project.finish(&targets, None)?;
    drop(lock);

    let (_, list, _) = project.output(&project.tools.ctest, &["--show-only=json-v1"])?;
    let list = Json::parse(&list);
    if list.as_ref().and_then(|l| l.get("tests")).is_none_or(|tests| tests.list().is_empty()) {
        eprintln!("mywc: {}", explain::NO_TESTS);
        return Ok(1);
    }
    run::explain_smart_app_control()?;
    find_own_dlls(&targets);
    let _ = fs::remove_file(project.folder.join(TEST_RESULTS));
    let mut ctest = Command::new(&project.tools.ctest);
    ctest
        .current_dir(&project.folder)
        .args(["--output-on-failure", "--no-tests=error", "--output-junit", TEST_RESULTS])
        // Otherwise, a test that lacks a DLL shows a dialog and waits until somebody closes it.
        .args(["--interactive-debug-mode", "0"])
        .args(&project.request.more);
    let console = win::Utf8Console::new();
    let ended = start::run_outside(&mut ctest, false, Output::Shown);
    drop(console);
    let code = ended.map_err(|e| cant_start(&ctest, &e))?.code;
    if code == 0 || win::smart_app_control() != win::SmartAppControl::On {
        return Ok(code);
    }
    let (blocked, only) = project.blocked_tests();
    if blocked.is_empty() {
        return Ok(code);
    }
    eprintln!("\nmywc: {}\n{}", blocked.join(", "), explain::TESTS_BLOCKED);
    Ok(if only { run::CANT_START } else { code })
}

/// `mywc run` for a project.
pub fn run(args: Vec<OsString>) -> Result<i32> {
    let project = Project::open(Request::parse(Verb::Run, args)?)?;
    run::explain_smart_app_control()?;
    let exe = match project.build_program(&mut None)? {
        Ok(exe) => exe,
        Err(code) => return Ok(code),
    };
    let _ = std::io::stderr().flush();
    let code = run::start(&exe, &project.request.more, project.request.time)?;
    if code != run::CANT_START {
        run::explain_firewall(&exe, &project.folder);
    }
    Ok(code)
}

/// The programs of the project in a folder, with their paths below it. For the settings of an
/// editor.
pub fn programs(folder: &Path) -> Result<std::result::Result<Vec<(String, String)>, i32>> {
    let mut request = Request::parse(Verb::Build, Vec::new())?;
    request.folder = folder.into();
    let project = Project::open(request)?;
    let _lock = project.lock()?;
    if let Some(code) = project.set_up()? {
        return Ok(Err(code));
    }
    let program = |t: &Target| {
        let below = t.file.strip_prefix(&project.source).ok()?;
        Some((t.name.clone(), below.to_str()?.replace('\\', "/")))
    };
    let targets = project.targets()?;
    let tests = project.test_files(&targets);
    // The first one is what F5 starts, so tests come last.
    let mut programs: Vec<&Target> = targets.iter().filter(|t| t.kind == Kind::Program).collect();
    programs.sort_by_key(|t| t.is_test(&tests));
    Ok(Ok(programs.into_iter().filter_map(program).collect()))
}

/// Where a program of a new project will be, for the settings of an editor.
pub fn program_place(name: &str) -> String {
    format!("{FOLDER}/debug/{name}.exe")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn os(args: &[&str]) -> Vec<OsString> {
        args.iter().map(OsString::from).collect()
    }

    fn parse(verb: Verb, args: &[&str]) -> Result<Request> {
        Request::parse(verb, os(args))
    }

    #[test]
    fn remembers_what_it_has_signed() {
        let done = |signer: &str| Finished {
            state: (5, 7),
            signer: signer.into(),
            server: "http://x/y z".into(),
        };
        let all =
            BTreeMap::from([("a b.exe".into(), done("AB")), ("c.dll".into(), Finished::default())]);
        assert_eq!(read_finished(&finished_text(&all)), all);
        // mywc 0.3.0 wrote only the certificate.
        assert!(read_finished("AB").is_empty() && read_finished("").is_empty());
    }

    #[test]
    fn splits_the_command_line() {
        let r = parse(Verb::Run, &["--project", "my app", "--target=hello", "--config", "Release"]);
        let r = r.unwrap();
        assert_eq!((r.folder, r.config), (PathBuf::from("my app"), "release".to_string()));
        assert_eq!(r.target.as_deref(), Some("hello"));
        let r = parse(Verb::Run, &["--time", "-DA=1", "-D", "B:STRING=x y", "--", "--clean", "--"]);
        let r = r.unwrap();
        assert!(r.time && !r.clean && r.config == "debug");
        assert_eq!(r.definitions, ["A=1", "B:STRING=x y"]);
        assert_eq!(r.more, os(&["--clean", "--"]));
        assert_eq!(parse(Verb::Run, &["--fast"]).unwrap().config, "release");
        assert_eq!(parse(Verb::Test, &["--config", "ci-mingw"]).unwrap().config, "ci-mingw");
        assert!(
            parse(Verb::Build, &["--clean", "--verbose", "--mywc-dynamic"]).unwrap().own.dynamic
        );
    }

    #[test]
    fn refuses_what_does_not_fit() {
        for (verb, bad) in [
            (Verb::Build, &["main.c"][..]),
            (Verb::Build, &["--", "x"]),
            (Verb::Build, &["--time"]),
            (Verb::Build, &["--config"]),
            (Verb::Build, &["--config", "../x"]),
            (Verb::Build, &["-DNAME"]),
            (Verb::Test, &["--target", "x"]),
            (Verb::Test, &["--fast"]),
            (Verb::Run, &["--mywc-timestamp=http://a"]),
            (Verb::Run, &["-O2"]),
        ] {
            assert!(parse(verb, bad).is_err(), "{verb:?} {bad:?}");
        }
    }

    #[test]
    fn projects_and_single_files_stay_apart() {
        // There is no CMakeLists.txt in the folder of the tests.
        assert!(is_meant(&os(&["--project", "x"])) && is_meant(&os(&["--target=x", "--", "a"])));
        assert!(!is_meant(&os(&["main.c", "--", "--target", "x"])) && !is_meant(&os(&["--fast"])));
    }

    #[test]
    fn reads_the_answers_of_the_tools() {
        let presets = "Available configure presets:\n\n  \"debug\"   - Debug build\n  \"x y\"\n";
        assert_eq!(preset_names(presets), ["debug", "x y"]);
        assert_eq!(definition_name("A:BOOL=x=y"), "A");
        assert_eq!(definition_name("A=x:y"), "A");
        let deps = "a.obj: #deps 2, deps mtime 82 (VALID)\n    C:/x y/a.c\n    b.h\n\n\
                    c.obj: #deps 1, deps mtime 82 (VALID)\n    c.h\n\n";
        assert_eq!(headers(deps, &["a.obj".into()]), ["C:/x y/a.c", "b.h"]);
        assert!(headers(deps, &["x".into()]).is_empty());
    }

    #[test]
    fn recognizes_tests() {
        let target = |file: &str| Target {
            name: "x".into(),
            id: "x::@1".into(),
            needs: Vec::new(),
            kind: Kind::Program,
            file: file.into(),
            place: ".".into(),
            cpp: false,
        };
        let is_test = |file: &str, tests: &str| target(file).is_test(tests);
        assert!(is_test("C:/a b/t.exe", "add_test(\"t\" \"C:/a b/t.exe\" \"x\")"));
        assert!(is_test("C:/$a/t.exe", "add_test(\"t\" [[C:/$a/t.exe]])"));
        assert!(is_test("C:/$a/t.exe", "add_test(\"t\" [=[C:/$a/t.exe]=])"));
        assert!(is_test("C:/$a/t.exe", "add_test(t \"C:/\\$a/t.exe\")"));
        assert!(!is_test("C:/a/t.exe", "add_test(\"t\" \"C:/a/t.exe.txt\" \"-xC:/a/t.exe\")"));
    }

    #[test]
    fn finds_what_a_target_needs() {
        let target = |name: &str, needs: &[&str]| Target {
            name: name.into(),
            id: format!("{name}::@1"),
            needs: needs.iter().map(|needed| format!("{needed}::@1")).collect(),
            kind: Kind::Program,
            file: name.into(),
            place: ".".into(),
            cpp: false,
        };
        let all = [
            target("app", &["middle", "part"]),
            target("deep", &["middle"]), // in a circle
            target("middle", &["deep", "not here"]),
            target("other", &["part"]),
            target("part", &[]),
        ];
        let names = |name: Option<&str>| {
            let mut names: Vec<&str> =
                with_needs(&all, name).iter().map(|t| t.name.as_str()).collect();
            names.sort();
            names.join(" ")
        };
        assert_eq!(names(Some("app")), "app deep middle part");
        assert_eq!(names(Some("other")), "other part");
        assert_eq!(names(Some("part")), "part");
        assert_eq!(names(Some("none")), "");
        assert_eq!(names(None), "app deep middle other part");
    }

    #[test]
    fn finds_blocked_tests() {
        let test = |name: &str, status: &str, message: &str| {
            format!(
                "<testcase name=\"{name}\" classname=\"x\" time=\"0\" status=\"{status}\">\n\
                 <failure message=\"{message}\"/><system-out>status=\"fail\"</system-out></testcase>"
            )
        };
        let good = test("good", "run", "");
        let blocked = test("a &amp; b", "fail", "BAD_COMMAND");
        let dll = test("dll", "fail", "Exit code 0xc0e90002\n");
        let bad = test("bad", "fail", "Failed");
        let names = |tests: &[&String]| {
            blocked_tests(&tests.iter().map(|t| t.as_str()).collect::<String>())
        };
        assert_eq!(names(&[&good, &blocked, &dll]), (vec!["a & b".into(), "dll".into()], true));
        assert_eq!(names(&[&blocked, &bad]), (vec!["a & b".into()], false));
        assert_eq!(names(&[&good]), (vec![], true));
    }
}
