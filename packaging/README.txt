My_W_Compilers - preview for early testers
==========================================

GCC and G++ for Windows 11, with two small commands: mywc for C and mywcpp for C++.

Start
-----
1. Unpack the whole zip to a folder of your own, for example C:\My_W_Compilers.
   Keep the folders together: mywc.exe needs the others.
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
     mywc help                  all commands and options

This preview is not signed
--------------------------
Smart App Control in Windows 11 blocks unsigned programs, and nobody can predict which
ones. This preview therefore works reliably only on PCs where Smart App Control is off
already. Please don't turn it off just to try this preview: it protects the whole PC, and
a signed version is planned. "mywc doctor" shows its state.

Remove
------
Run "mywc cache clean", delete the folder, and take the bin folder out of PATH again.

Licenses
--------
mywc: Apache License 2.0 (LICENSE). The files in share\link become part of your programs
and are free of conditions (0BSD). GCC and the other tools keep their own licenses:
toolchain\share\licenses.

https://github.com/Onwcan/My-W-Compilers
