//! Starts the tools that start other tools: gcc, CMake and Ninja.
//!
//! In the Store version, Windows lets only programs of our package start gcc and the others.
//! CMake is no part of it, and neither is the cmd that it starts, so they get that right from us.

use std::io;
use std::process::{Command, Stdio};

use crate::win;

/// Where a tool's output goes. Its messages go to our error output, if they aren't caught too.
#[derive(Debug, PartialEq, Eq, Clone, Copy)]
pub enum Output {
    Shown,
    /// To the error output as well.
    AsMessages,
    Hidden,
    Caught,
}

/// How a tool ended, and what it wrote if that was caught.
pub struct Ended {
    pub code: i32,
    pub output: Vec<u8>,
    pub messages: Vec<u8>,
}

/// Runs a tool until it ends. `input`: whether it can read our input.
pub fn run(command: &mut Command, input: bool, output: Output) -> io::Result<Ended> {
    if win::package_family().is_some() {
        return win::run_in_package(command, input, output);
    }
    run_outside(command, input, output)
}

/// The same for a program that starts the user's programs: those must not notice that mywc comes
/// from a package.
pub fn run_outside(command: &mut Command, input: bool, output: Output) -> io::Result<Ended> {
    command.stdin(if input { Stdio::inherit() } else { Stdio::null() });
    command.stdout(match output {
        Output::Shown => Stdio::inherit(),
        Output::AsMessages => io::stderr().into(),
        Output::Hidden => Stdio::null(),
        Output::Caught => Stdio::piped(),
    });
    command.stderr(if output == Output::Caught { Stdio::piped() } else { Stdio::inherit() });
    let child = command.spawn()?;
    win::end_with_us(&child);
    let ended = child.wait_with_output()?;
    let code = ended.status.code().unwrap_or(1);
    Ok(Ended { code, output: ended.stdout, messages: ended.stderr })
}

/// Adds a part to a command line, so that the program gets exactly this text. Windows programs
/// split the line themselves, by the rules of Microsoft's C library.
#[cfg_attr(not(windows), allow(dead_code))]
pub fn add_part(line: &mut Vec<u16>, part: &[u16]) {
    const QUOTE: u16 = b'"' as u16;
    const BACKSLASH: u16 = b'\\' as u16;
    if !line.is_empty() {
        line.push(b' ' as u16);
    }
    line.push(QUOTE);
    let mut backslashes = 0;
    for &letter in part {
        if letter == QUOTE {
            // Backslashes count only in front of a quotation mark, and there they need another
            // one each. So does the mark.
            line.extend(std::iter::repeat_n(BACKSLASH, backslashes + 1));
        }
        backslashes = if letter == BACKSLASH { backslashes + 1 } else { 0 };
        line.push(letter);
    }
    line.extend(std::iter::repeat_n(BACKSLASH, backslashes));
    line.push(QUOTE);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parts_of_a_command_line() {
        let line = |parts: &[&str]| {
            let mut line = Vec::new();
            for part in parts {
                add_part(&mut line, &part.encode_utf16().collect::<Vec<u16>>());
            }
            String::from_utf16(&line).unwrap()
        };
        assert_eq!(line(&["a.exe", "b c", ""]), r#""a.exe" "b c" """#);
        assert_eq!(line(&[r"C:\a b\", r"\\x\y"]), r#""C:\a b\\" "\\x\y""#);
        assert_eq!(line(&[r#"-DX="1""#, r#"\""#, r#"a\\"b"#]), r#""-DX=\"1\"" "\\\"" "a\\\\\"b""#);
    }
}
