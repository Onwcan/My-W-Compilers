# Privacy

My_W_Compilers collects nothing. There are no statistics, no crash reports and no accounts.

Two things in `mywc` use the internet, and both only ask GitHub, where the releases are:

- **Looking for a new version.** At most once a day, after you build or run something in a
  terminal, `mywc` asks GitHub for the list of releases. It only tells you about a new
  version and installs nothing by itself. The first question comes a day after `mywc` has told
  you about this.
- **`mywc update`.** It asks for the same list and downloads the new installer.

What GitHub gets is an ordinary web request: the address of the page, the name `mywc`, and
your internet address, as with every web page you open. Nothing about you, your PC, your code
or your programs is in it, not even which version you have. GitHub's
[privacy statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement)
says what GitHub does with requests.

To turn the daily question off, run `mywc update off`, or clear the checkbox in the installer.
`mywc update on` turns it on again. It never happens in scripts and CI runs. The version for the
Microsoft Store doesn't do it at all, because the Store takes care of updates.

`gcc`, `g++`, `gdb`, `make` and the other tools of the toolchain don't look for updates. The
programs you build contain nothing from us that uses the internet.
