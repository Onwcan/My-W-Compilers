# gdb runs this file at start-up (configured with --with-system-gdbinit).
#
# It turns on GCC's pretty-printers for the C++ standard library, so that gdb shows
# std::string, std::vector and std::map values instead of their internals. GCC's own
# way (a script next to libstdc++-6.dll) only works for programs that use that DLL,
# and ours link libstdc++ statically by default.

import glob
import os
import sys


def _register_libstdcxx_printers():
    # This file is share/mywc/gdbinit.py; the printers are in share/gcc-*/python.
    share = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    for folder in glob.glob(os.path.join(glob.escape(share), "gcc-*", "python")):
        sys.path.insert(0, folder)
        from libstdcxx.v6 import register_libstdcxx_printers

        register_libstdcxx_printers(None)
        return


_register_libstdcxx_printers()
del _register_libstdcxx_printers
