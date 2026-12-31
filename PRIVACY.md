# Privacy

My_W_Compilers collects nothing. There are no statistics, no crash reports and no accounts.

`mywc` uses the internet for three things of its own, and all of them only ask GitHub:

- **Looking for a new version.** At most once a day, after you build or run something in a
  terminal, `mywc` asks GitHub for the list of releases. It only tells you about a new
  version and installs nothing by itself. The first question comes a day after `mywc` has told
  you about this.
- **`mywc update`.** It asks for the same list and downloads the new installer.
- **CMake and Ninja.** Projects with several files need these two programs. `mywc` downloads them
  from their own release pages on GitHub (`Kitware/CMake` and `ninja-build/ninja`) after you say
  yes to its question, run `mywc tools install`, or choose it on the installer's last page. It
  never does this by itself, and never in scripts and CI runs unless they run `mywc tools
  install`.

What GitHub gets is an ordinary web request: the address of the page, the name `mywc`, and
your internet address, as with every web page you open. Nothing about you, your PC, your code
or your programs is in it, not even which version you have. GitHub's
[privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)
says what GitHub does with requests.

To turn the daily question off, run `mywc update off`, or clear the checkbox in the installer.
`mywc update on` turns it on again. It never happens in scripts and CI runs. The version for the
Microsoft Store doesn't do it at all, because the Store takes care of updates.

## Signing

`mywc sign` uses a certificate that is already on your PC. `mywc` stores only its number, in
`%LOCALAPPDATA%\My_W_Compilers` (the version for the Microsoft Store: in its own folder, which
Windows deletes with it), and sends nothing. Two things can use the internet, and neither
goes to us:

- **`--mywc-timestamp=URL`**, only in builds where you write it. Windows then sends a hash of the
  signature to the server you name, and gets a time stamp back. Your program isn't sent.
- **Your certificate's own software**, if the key is with a signing service instead of on your PC.

A signed program contains your certificate, with the name in it. Everybody who gets the program
can read it.

## Everything else

`gcc`, `g++`, `gdb`, `make` and the other tools of the toolchain don't look for updates. Neither
do CMake and Ninja; a project's own `CMakeLists.txt` can tell CMake to download something. The
programs you build contain nothing from us that uses the internet.
