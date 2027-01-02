/* Headers Apple's libc++ pulls in transitively but glibc's libstdc++ does not,
 * for building the small C++ wrapper tools (wrapped_clang, libtool, swift
 * worker) as Linux programs. */
#pragma once
#include <algorithm>
#include <cerrno>
#include <cstring>
#include <cstdlib>
#include <functional>
#include <spawn.h>
#include <string>
#include <sys/wait.h>
#include <unistd.h>

/* On a Mac the Swift worker starts its compiler through xcrun; here "swiftc" is found on PATH. */
#define posix_spawn posix_spawnp
