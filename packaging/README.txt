My_W_Compilers
==============

GCC and G++ for Windows 11, with two small commands: mywc for C and mywcpp for C++.

Start
-----
With the installer (setup.exe), everything is ready. Open a new terminal and try the commands
below.

With the zip:
1. Unpack all of it, for example to C:\. That gives you the folder C:\My_W_Compilers. Keep
   the folders in it together: mywc.exe needs the others.
2. Make the commands work in every folder. Run this in PowerShell or cmd, with your folder:

     powershell -ExecutionPolicy Bypass -File C:\My_W_Compilers\install.ps1

   It puts the bin folder on your PATH and changes nothing else. At the end of the line, you
   can add -Gcc to have gcc, g++, gdb and make on PATH too. If other programs with these
   names are on the PATH of the whole PC, Windows starts those; the script tells you.
3. Open a new terminal and check the setup:

     mywc doctor

Use
---
     mywc main.c -o main        build main.exe
     mywc run main.c            build and run in one step
     mywcpp main.cpp -o main    the same for C++
     mywc watch main.c          build and run again after every change
     mywc gdb main.exe          find bugs with gdb; build with -g first
     mywc make                  run make, or any other tool: windres, ar, objdump, ...
     mywc init vscode           set up a project folder for VS Code
     mywc notices               write the license notices to share with a program
     mywc sign on               sign what you build with your own certificate, if you have one
     mywc update                install the newest version
     mywc help                  all commands and options

Projects with several files
---------------------------
     mywc new hello             make the folder hello with a small project
     cd hello
     mywc run                   build it and start its program
     mywc test                  build it and run its tests

This needs CMake and Ninja. The first project asks before it downloads them from GitHub
(54 MB); "mywc tools install" does the same at any time. These commands also work in other
folders with a CMakeLists.txt.

New versions
------------
Once a day, mywc asks GitHub whether there is a new version, and tells you in one line. It
installs nothing by itself, and it sends nothing about you, your PC or your programs. To turn
this off, run "mywc update off". Details:
https://github.com/Onwcan/My-W-Compilers/blob/main/PRIVACY.md

"mywc update" installs the new version if you used the installer. With the zip, it shows you
where the new one is.

Smart App Control
-----------------
Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which
ones. "mywc doctor" shows whether it is on. Please don't turn it off just for this: it
protects the whole PC.

The version in the Microsoft Store is signed by Microsoft, so use that one if Smart App
Control is on: https://apps.microsoft.com/detail/9NZC81PBCH2B

The files of the installer and the zip are not signed. They work reliably only on PCs where
Smart App Control is off already.

The programs that you build have no signature in any version, so Windows can still block
them. If you have a certificate for signing programs, "mywc sign on" uses it.

If you share your programs
--------------------------
You can share and sell what you build. Every program contains small parts of mingw-w64 (its
C runtime and thread library), and their licenses ask for their notices to come along. So
run "mywc notices" and put the file that it writes, THIRD-PARTY-NOTICES.txt, next to the
program. It has the same text as NOTICES-for-your-programs.txt in this folder.

Remove
------
Installed with setup.exe: open Windows' Settings > Apps > Installed apps, and uninstall
My_W_Compilers there.

Unpacked from the zip: run install.ps1 as above, with -Remove at the end of the line. Then
delete this folder and %LOCALAPPDATA%\My_W_Compilers, where "mywc run" keeps programs, and
mywc CMake and Ninja.

Licenses
--------
mywc: Apache License 2.0 (LICENSE). The files in share\link become part of your programs
and are free of conditions (0BSD). mywc.exe contains parts of Rust's standard library:
share\licenses. GCC and the other tools keep their own licenses: toolchain\share\licenses.
The installer is made with Inno Setup (https://jrsoftware.org).

Source code
-----------
The source code of everything in this folder, with our changes and build scripts, is on
the page where this version is offered, in the file whose name ends in -source.zip:

https://github.com/Onwcan/My-W-Compilers/releases

Questions and problems: https://github.com/Onwcan/My-W-Compilers/issues
