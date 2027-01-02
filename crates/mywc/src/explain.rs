//! Plain-language explanations of how a program ended.

/// Explains an exit code that Windows sets when a program crashes or can't start.
/// Returns nothing for codes that the program chose itself.
pub fn exit_code(code: i32) -> Option<&'static str> {
    Some(match code as u32 {
        0xC000_0005 => {
            "it used memory that isn't its own (access violation, a \"segmentation fault\" on \
             Linux). Typical causes: a null or dangling pointer, an index past the end of an \
             array, or sometimes recursion that never ends."
        }
        0xC000_00FD => {
            "it ran out of stack (stack overflow). Typical causes: recursion that never ends, \
             or a very large local array."
        }
        0xC000_0094 => "it divided an integer by zero.",
        0xC000_0095 => "an integer division overflowed.",
        0xC000_001D => {
            "it ran an instruction that this CPU doesn't have, or reached code that can't be \
             reached (for example a function without its return)."
        }
        0xC000_0374 => {
            "its heap is damaged. Typical causes: writing past the end of allocated memory, or \
             freeing it twice."
        }
        0xC000_0409 => {
            "it stopped itself (abort). Typical causes: a C++ exception that nothing catches, a \
             failed assert, or a buffer overrun that was detected."
        }
        0x8000_0003 => "it hit a breakpoint or a trap without a debugger.",
        0xC000_0135 => "a DLL that it needs was not found.",
        0xC000_0139 => "a DLL that it needs is there, but in a version that doesn't fit.",
        0xC000_0142 => "a DLL that it needs failed to start.",
        0xC0E9_0002 => {
            "Windows Smart App Control blocked a DLL that it needs. This is not a bug in the \
             program."
        }
        _ => return None,
    })
}

/// Shown when Smart App Control refuses to start the user's program.
pub const PROGRAM_BLOCKED: &str = "\
Windows Smart App Control blocked this program. This is not a bug in your code.
Smart App Control checks every new program that has no trusted signature, and nobody can
predict the result: a program that ran can be blocked after the next edit.
Your choices:
  - Build it again after your next change; the new file may be allowed.
  - If you already have a certificate for signing programs, mywc can use it: mywc sign
  - Turn Smart App Control off yourself, in Windows Security > App & browser control.
    That lowers the protection of the whole PC, and mywc never does it for you. On an
    up-to-date Windows 11 you can turn it on again later. Microsoft's explanation:
    https://support.microsoft.com/kb/5008908";

/// The same for a program that mywc has signed with the user's certificate.
pub const SIGNED_PROGRAM_BLOCKED: &str = "\
Windows Smart App Control blocked this program, although it is signed. This is not a bug in
your code. Smart App Control counts only certificates from issuers that Windows trusts on
every PC, so a certificate that you or your company made yourselves doesn't help here.
Build it again after your next change; the new file may be allowed.";

/// Shown once, at the first `run` on a PC where Smart App Control is on.
pub const SMART_APP_CONTROL_IS_ON: &str = "\
Smart App Control is turned on. It checks every new program that has no trusted signature,
so Windows may block programs that you build, and nobody can predict which ones.
That is not a bug in your code. \"mywc doctor\" explains it again; this message appears
only once.";

/// Shown once for each program that can receive network connections.
pub const FIREWALL: &str = "\
if Windows Firewall asked about this program: Cancel is fine when only this PC connects to
it. \"mywc doctor\" explains more.";

/// Shown when Smart App Control refuses to start a part of My_W_Compilers.
pub const TOOL_BLOCKED: &str = "\
Windows Smart App Control blocked a part of My_W_Compilers. This is not a bug in your code.
To see which part, and what you can do, run: mywc doctor";

/// Shown when a part of My_W_Compilers is gone, or a virus scanner doesn't let it start.
pub const TOOL_LOST: &str = "\
A part of My_W_Compilers is missing. A virus scanner may have removed it. Run: mywc doctor";

/// Before the reason why a program got no signature.
pub const NOT_SIGNED: &str = "\
this program isn't signed, so Smart App Control may block it";

/// Shown when a build with C and C++ files fails.
pub const C_AND_CPP: &str = "\
this builds the .c files as C and the others as C++. C++ code can call a C function only if
its declaration has extern \"C\" in front. To build everything as C++: mywcpp";

/// Shown when a project has signed a program by itself.
pub const OTHER_SIGNATURE: &str = "\
has a signature that isn't from mywc, so mywc leaves it as it is";

/// Shown when CMake can't set up a project.
pub const SET_UP_FAILED: &str = "\
CMake can't set up this project, so nothing was built. The messages above say why. To see
everything that CMake does, add --verbose.";

/// Shown when only the last step of a project's build fails.
pub const LINK_FAILED: &str = "\
every file compiled, but linking them failed. Typical causes: a function that is declared but
not written anywhere, a source file that is missing in CMakeLists.txt, or a library that is
missing in target_link_libraries.";

/// The same, after the long text was shown once.
pub const BLOCKED_AGAIN: &str =
    "Windows Smart App Control blocked this program too. This is not a bug in your code.";

/// Shown when a project that builds DLLs is set up.
pub const PROJECT_WITH_DLLS: &str = "\
this project builds DLLs in C++. By default, they and the programs have a C++ runtime each, so
exceptions can't cross between them. If the project needs that: mywc build --mywc-dynamic";

/// Shown by `mywc test` when there is nothing to test.
pub const NO_TESTS: &str = "\
this project has no tests. A test is a program that ends with 0 if everything is right.
CMakeLists.txt names it like this, after enable_testing():
  add_test(NAME my_test COMMAND my_test)";

/// Shown when Smart App Control blocks tests of a project. Their names come first.
pub const TESTS_BLOCKED: &str = "\
Windows Smart App Control blocked them, so they didn't run. This is not a bug in your code:
it checks every new program that has no trusted signature. \"mywc doctor\" explains more.";

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn explains_crashes_but_not_normal_exit_codes() {
        assert!(exit_code(-1073741819).unwrap().contains("access violation"));
        assert!(exit_code(0xC000_00FDu32 as i32).unwrap().contains("stack overflow"));
        assert!(exit_code(0xC0E9_0002u32 as i32).unwrap().contains("Smart App Control"));
        for code in [0, 1, 2, 3, 42, 255, -1] {
            assert_eq!(exit_code(code), None);
        }
    }
}
