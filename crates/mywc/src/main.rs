//! mywc and mywcpp: gcc and g++ for Windows 11 with good defaults, plus `run`.

mod args;
mod cache;
mod certificates;
mod doctor;
mod editors;
mod explain;
mod init;
mod json;
mod missing;
mod new;
mod notices;
mod pe;
mod place;
mod project;
mod run;
mod sha256;
mod sign;
mod start;
mod toolchain;
mod tools;
mod update;
mod watch;
mod win;

use std::ffi::{OsStr, OsString};
use std::io::IsTerminal;
use std::path::PathBuf;

use args::{Language, Own, Result};
use toolchain::Toolchain;

const HELP: &str = "\
Build and run C and C++ programs with GCC.

  mywc main.c -o main           build main.exe; every gcc option works
  mywc run main.c               build and run in one step
  mywc run main.c -- one two    the same, with arguments for the program
  mywc watch main.c             the same after every change, until Ctrl+C
  mywcpp main.cpp -o main       the same commands for C++
  mywc gdb main.exe             find bugs with gdb; build with -g first
  mywc make                     run make, or any other tool: windres, ar, objdump, gcov, ...
  mywc gcc main.c -o main       GCC itself, without the defaults of mywc
  mywc init vscode              set up this folder for VS Code
  mywc doctor                   check the setup and explain problems
  mywc cache clean              delete the programs that run has kept
  mywc update                   install the newest version
  mywc update off               don't look for new versions by itself (or on)
  mywc sign on                  sign what you build with your own certificate (or off)
  mywc notices                  write the license notices to share with a program
  mywc help                     this text

Projects with several files, described by a CMakeLists.txt:
  mywc new hello                make a new project; --template shows the others
  mywc build                    build the project in this folder
  mywc test                     build it and run its tests
  mywc run                      build it and start its program (also: mywc watch)
  mywc tools install            get CMake and Ninja, which projects need (or remove)

Options of run and watch, before --:
  --debug    for finding bugs: no optimization, checks in the C++ library
  --fast     full optimization, no debug information
  --time     run only: show the time and memory that the program used

Options for projects:
  --project DIR       the project's folder, if it isn't this one
  --config NAME       debug (default), release, or a configure preset of the project
  --target NAME       which program or library, if there are several (not for test)
  --clean             build everything again and forget the -D options
  --verbose           show every command
  -DNAME=VALUE        a setting for CMake; mywc remembers it until --clean

Options for every build:
  --mywc-stack=SIZE   stack size, such as 8M (default: 256M)
  --mywc-dynamic      use the runtime DLLs and copy them next to the program; for
                      programs that share C++ objects or exceptions with a DLL
  --mywc-no-utf8      leave out the UTF-8 setup of the program and its console
  --mywc-no-pipe      run only: don't add gcc's -pipe
  --mywc-no-sign      don't sign this program, although signing is on
  --mywc-timestamp=URL  not for run: keep the signature valid after the certificate ends
";

fn main() {
    let args: Vec<OsString> = std::env::args_os().skip(1).collect();
    // An update replaces this program, and Ctrl+C has to stop its download.
    if args.first().is_none_or(|a| a != "update") {
        // The shell and the program that we start handle Ctrl+C.
        win::leave_ctrl_c_to_program();
        win::tell_installer_that_we_run();
    }
    editors::refresh();
    let code = dispatch(command_language(), args).unwrap_or_else(|message| {
        eprintln!("mywc: {message}");
        1
    });
    std::process::exit(code);
}

/// mywcpp.exe is the same program under another name. In the Store version, both commands start
/// mywc.exe, and only the command line says which one it was.
fn command_language() -> Language {
    let file = std::env::current_exe().unwrap_or_default();
    let typed = PathBuf::from(std::env::args_os().next().unwrap_or_default());
    let is_cpp = |path: &PathBuf| {
        path.file_stem().is_some_and(|name: &OsStr| name.eq_ignore_ascii_case("mywcpp"))
    };
    if [file, typed].iter().any(is_cpp) {
        Language::Cpp
    } else {
        Language::C
    }
}

fn dispatch(command: Language, mut args: Vec<OsString>) -> Result<i32> {
    // Only the first word can be one of our commands; everything else belongs to gcc.
    match args.first().and_then(|a| a.to_str()) {
        None if args.is_empty() => {
            eprint!("{HELP}");
            wait_in_own_window(
                "mywc works in a terminal: open Windows Terminal or PowerShell, and type the \
                 commands there.\n",
            );
            Ok(1)
        }
        Some("help") => {
            print!("{HELP}");
            Ok(0)
        }
        Some("run") => {
            let code = run::run(command, args.split_off(1))?;
            update::notice();
            Ok(code)
        }
        Some("watch") => watch::watch(command, args.split_off(1)),
        Some("new") => new::new(command, &args[1..]),
        Some("build") => {
            let code = project::build(args.split_off(1))?;
            update::notice();
            Ok(code)
        }
        Some("test") => {
            let code = project::test(args.split_off(1))?;
            update::notice();
            Ok(code)
        }
        Some("tools") => {
            let code = tools::command(&args[1..]);
            // The installer can start this in a window of its own.
            if let Err(e) = &code {
                eprintln!("mywc: {e}");
            }
            wait_in_own_window("");
            Ok(code.unwrap_or(1))
        }
        Some("gdb") => Toolchain::find()?.debug(&args[1..], false),
        // VS Code starts its debugger with this option (vscode/launch.json). gcc has none
        // of that name.
        Some(option) if option.starts_with("--interpreter=") => {
            Toolchain::find()?.debug(&args, true)
        }
        Some("init") => init::init(&args[1..]),
        Some("doctor") => {
            let code = doctor::doctor();
            wait_in_own_window("");
            Ok(code)
        }
        Some("cache") => clean_cache(&args[1..]),
        Some("notices") => notices::notices(args.len() - 1),
        Some("sign") => sign::command(&args[1..]),
        Some("update") => update::update(&args[1..]),
        first => {
            if let (Some(name), Ok(toolchain)) = (first, Toolchain::find()) {
                if toolchain.has_tool(name) {
                    return toolchain.run_tool(name, &args[1..]);
                }
            }
            let code = compile(command, args)?;
            update::notice();
            Ok(code)
        }
    }
}

/// After a double click, a click in the Start menu or a start by the installer, the window
/// would close at once.
fn wait_in_own_window(hint: &str) {
    let (input, messages) = (std::io::stdin(), std::io::stderr());
    if win::alone_in_console() && input.is_terminal() && messages.is_terminal() {
        eprint!("\n{hint}Press Enter to close this window.");
        let _ = input.read_line(&mut String::new());
    }
}

/// Plain mode: gcc's own command line with our defaults.
fn compile(command: Language, args: Vec<OsString>) -> Result<i32> {
    let (own, args) = Own::take(args)?;
    let certificate = if own.sign { sign::chosen() } else { None };
    if own.timestamp.is_some() && certificate.is_none() {
        return Err(
            "--mywc-timestamp needs a signature. To sign what you build: mywc sign on".into()
        );
    }
    let toolchain = Toolchain::find()?;
    let seen = args::expand_files(&args);
    let language = args::language(command, &seen);
    let mut gcc = args::defaults(&own, &seen, &toolchain.link);
    let named = args::name_c_files(command, &args);
    let mixed = named.is_some();
    gcc.extend(named.unwrap_or(args));
    gcc.extend(args::libraries(language, &seen).into_iter().map(OsString::from));
    args::name_import_libraries(&mut gcc, &seen, &toolchain.library_folders());
    let code = toolchain.compile(language, &gcc)?;
    if code != 0 && mixed {
        eprintln!("mywc: {}", explain::C_AND_CPP);
    }
    let Some(program) = args::output(&seen).filter(|_| code == 0) else { return Ok(code) };
    place::note_hidden(&program);
    if args::shared_runtime(&own, &seen) {
        for name in toolchain.copy_runtime(&program)? {
            eprintln!("mywc: copied {name} next to {}", program.display());
        }
    }
    if let Some(certificate) = certificate {
        // An error, so that nobody shares the program and thinks that it is signed.
        sign::sign(&program, &certificate, own.timestamp.as_deref()).map_err(|e| {
            format!(
                "{} is built, but not signed: {e}\nTo build without a signature: --mywc-no-sign, or \
                 for all builds: mywc sign off",
                program.display()
            )
        })?;
    }
    Ok(code)
}

fn clean_cache(args: &[OsString]) -> Result<i32> {
    if args != ["clean"] {
        return Err("the only cache command is: mywc cache clean".into());
    }
    let root: PathBuf = cache::root()?;
    let (left, freed) = cache::clean(&root);
    println!("Freed {:.1} MB.", freed as f64 / f64::from(1 << 20));
    if left > 0 {
        println!("{left} programs are still running and stay in the cache.");
    }
    Ok(0)
}
