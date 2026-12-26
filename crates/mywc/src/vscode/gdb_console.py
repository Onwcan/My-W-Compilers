# mywc gives this to gdb when VS Code starts it, see Toolchain::debug.
#
# VS Code puts "2>CON 1>CON <CON" behind the program's arguments. gdb then opens the console
# for writing only, so GetConsoleMode fails in the program: it takes its output for a file
# and leaves out colors, for example. gdb opens its "inferior-tty" for reading and writing.
def mywc_console():
    words = (gdb.parameter("args") or "").split(" ")
    kept = words[:-3] + [word for word in words[-3:] if word not in ("2>CON", "1>CON")]
    if kept != words:
        gdb.execute("set args " + " ".join(kept))
        gdb.execute("set inferior-tty CONOUT$")


# gdb runs this before every start of the program.
gdb.execute("define hook-run\npython mywc_console()\nend")
