# CMake's settings for the compiler of My_W_Compilers. "mywc build" uses this file, and it
# gives projects the same defaults as "mywc main.c". CMake can also use it without mywc:
#   cmake -G Ninja -DCMAKE_TOOLCHAIN_FILE=<this file> ...
#
# Settings for mywc's own options (crates/mywc/src/project.rs):
#   MYWC_DYNAMIC   use GCC's runtime DLLs, like --mywc-dynamic
#   MYWC_NO_UTF8   like --mywc-no-utf8
#   MYWC_STACK     size of the stack in bytes, like --mywc-stack

# CMake reads this file again for every small test program that it builds.
list(APPEND CMAKE_TRY_COMPILE_PLATFORM_VARIABLES MYWC_DYNAMIC MYWC_NO_UTF8 MYWC_STACK)

get_filename_component(MYWC_LINK "${CMAKE_CURRENT_LIST_DIR}" ABSOLUTE)
get_filename_component(MYWC_BIN "${CMAKE_CURRENT_LIST_DIR}/../../toolchain/bin" ABSOLUTE)
set(CMAKE_C_COMPILER "${MYWC_BIN}/gcc.exe")
set(CMAKE_CXX_COMPILER "${MYWC_BIN}/g++.exe")
set(CMAKE_RC_COMPILER "${MYWC_BIN}/windres.exe")

# printf with long double and %zu as in the C standard.
set(CMAKE_C_FLAGS_INIT "-D__USE_MINGW_ANSI_STDIO=1")
set(CMAKE_CXX_FLAGS_INIT "-D__USE_MINGW_ANSI_STDIO=1")
# Checks in the C++ library, like "mywc run --debug".
set(CMAKE_CXX_FLAGS_DEBUG_INIT "-D_GLIBCXX_ASSERTIONS")

# Libraries that GCC doesn't link by itself on Windows. std::println, stack traces and "import std"
# need the first one, and atomic variables of 16 bytes the second one. Programs that use nothing
# of them stay the same. The others are CMake's own list.
set(MYWC_LIBRARIES "-latomic -lkernel32 -luser32 -lgdi32 -lwinspool -lshell32 -lole32 -loleaut32 -luuid -lcomdlg32 -ladvapi32")
set(CMAKE_C_STANDARD_LIBRARIES "${MYWC_LIBRARIES}"
  CACHE STRING "Libraries linked by default with all C applications.")
set(CMAKE_CXX_STANDARD_LIBRARIES "-lstdc++exp ${MYWC_LIBRARIES}"
  CACHE STRING "Libraries linked by default with all C++ applications.")

if(MYWC_NO_UTF8)
  set(MYWC_LINK_FLAGS "-specs=\"${MYWC_LINK}/mywc-no-utf8.specs\"")
else()
  set(MYWC_LINK_FLAGS "-specs=\"${MYWC_LINK}/mywc.specs\" -B\"${MYWC_LINK}/utf8/\"")
endif()
# A DLL shares its runtime with the program that loads it, so it is never linked statically.
set(CMAKE_SHARED_LINKER_FLAGS_INIT "${MYWC_LINK_FLAGS}")
set(CMAKE_MODULE_LINKER_FLAGS_INIT "${MYWC_LINK_FLAGS}")
if(MYWC_STACK)
  string(APPEND MYWC_LINK_FLAGS " -Wl,--stack,${MYWC_STACK}")
endif()
if(NOT MYWC_DYNAMIC)
  string(PREPEND MYWC_LINK_FLAGS "-static ")
endif()
set(CMAKE_EXE_LINKER_FLAGS_INIT "${MYWC_LINK_FLAGS}")
