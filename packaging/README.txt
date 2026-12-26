My_W_Compilers - preview for early testers
==========================================

GCC and G++ for Windows 11, with two small commands: mywc for C and mywcpp for C++.

Start
-----
1. Unpack the whole zip, for example to C:\. That gives you the folder C:\My_W_Compilers.
   Keep the folders in it together: mywc.exe needs the others.
2. Add the bin folder to PATH: open Start, type "environment variables", choose
   "Edit environment variables for your account", select Path, Edit, New, and enter
   the bin folder, for example C:\My_W_Compilers\bin. Open a new terminal afterwards.
3. Check the setup:

     mywc doctor

Use
---
     mywc main.c -o main        build main.exe
     mywc run main.c            build and run in one step
     mywcpp main.cpp -o main    the same for C++
     mywc gdb main.exe          find bugs with gdb; build with -g first
     mywc init vscode           set up a project folder for VS Code
     mywc notices               write the license notices to share with a program
     mywc help                  all commands and options

This preview is not signed
--------------------------
Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which
ones. This preview therefore works reliably only on PCs where Smart App Control is off
already. Please don't turn it off just to try this preview: it protects the whole PC, and
a signed version is planned. "mywc doctor" shows its state.

If you share your programs
--------------------------
You can share and sell what you build. Every program contains small parts of mingw-w64 (its
C runtime and thread library), and their licenses ask for their notices to come along. So
run "mywc notices" and put the file that it writes, THIRD-PARTY-NOTICES.txt, next to the
program. It has the same text as NOTICES-for-your-programs.txt in this folder.

Remove
------
Delete this folder and %LOCALAPPDATA%\My_W_Compilers, where "mywc run" keeps programs, and
take the bin folder out of PATH again.

Licenses
--------
mywc: Apache License 2.0 (LICENSE). The files in share\link become part of your programs
and are free of conditions (0BSD). mywc.exe contains parts of Rust's standard library:
share\licenses. GCC and the other tools keep their own licenses: toolchain\share\licenses.

Source code
-----------
The source code of everything in this folder, with our changes and build scripts, is on
the page where this version is offered, in the file whose name ends in -source.zip:

https://github.com/Onwcan/My-W-Compilers/releases

Questions and problems: https://github.com/Onwcan/My-W-Compilers/issues
