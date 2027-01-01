# mywc gives this to gdb when a person starts it, see Toolchain::debug.
#
# Without debug information, gdb can't show lines and variables. It says only that it found no
# symbols, and not what to do. Looking into the file isn't enough: a library in the program can
# have debug information of its own. So this asks gdb for the program's first function.
import os


def mywc_hint(event):
    file = event.new_objfile
    if file.filename != gdb.current_progspace().filename or file.filename.lower().endswith(".dll"):
        return
    gdb.events.new_objfile.disconnect(mywc_hint)
    if not any(map(file.lookup_global_symbol, ("main", "WinMain", "wmain", "wWinMain"))):
        gdb.write(
            "mywc: %s was built without -g, so gdb can't show its lines and variables. Build it "
            "again with -g, for example: mywc -g main.c -o main\n" % os.path.basename(file.filename),
            gdb.STDERR,
        )


gdb.events.new_objfile.connect(mywc_hint)
