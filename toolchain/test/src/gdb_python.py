# Run inside gdb: checks the Python that is built into gdb.exe.
import importlib
import os
import sys

import gdb

toolchain = os.path.normcase(os.path.realpath(os.path.join(gdb.PYTHONDIR, "..", "..", "..")))

print("version: %d.%d.%d" % sys.version_info[:3])

outside = [p for p in sys.path if not os.path.normcase(os.path.realpath(p)).startswith(toolchain + os.sep)]
print("folders outside the toolchain:", outside or "none")

# Everything built into gdb.exe, and parts of the standard library that gdb scripts use.
names = sorted(sys.builtin_module_names) + """
    argparse ast asyncio base64 collections contextlib csv dataclasses
    datetime decimal difflib email enum fractions functools glob hashlib heapq hmac html
    http.client inspect io itertools json logging multiprocessing operator pathlib pickle
    platform pprint queue random re shlex shutil signal socket statistics string struct
    subprocess sysconfig tempfile textwrap threading time traceback typing unittest
    urllib.request uuid weakref xml.etree.ElementTree zipfile
    gdb.printing gdb.types gdb.unwinder gdb.xmethod libstdcxx.v6.printers
    """.split()
broken = []
for name in names:
    try:
        importlib.import_module(name)
    except Exception as e:
        broken.append("%s (%s: %s)" % (name, type(e).__name__, e))
print("modules that don't load:", ", ".join(broken) or "none")
print("modules checked: %d" % len(names))

import hashlib
import subprocess

print("sha256:", hashlib.sha256(b"abc").hexdigest()[:16])
print("subprocess:", subprocess.run(["cmd", "/c", "echo works"], capture_output=True, text=True).stdout.strip())
