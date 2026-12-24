#!/bin/sh
# Writes absent.c: every function of Windows that spectrin names, for the linker on macOS. Run it from anywhere after a
# package for Windows calls something new.
set -e
cd "$(dirname "$0")/../.."
{
    cat << 'TOP'
// Made by run/mac/absent.sh, don't edit.
//
// An app has the code for Windows inside on macOS too, as far as the linker sees, and Apple's wants every function that's
// named in it. Only a release build throws the code away. These are never called, and gone from a release build.
#define ABSENT(name) __attribute__((weak, visibility("hidden"))) void name(void) { __builtin_trap(); }

TOP
    grep -hoE '= "[A-Z][A-Za-z0-9]+"' win/src/*.blood dwrite/src/*.blood d3d12/src/*.blood com/src/*.blood |
        tr -d '=" ' | LC_ALL=C sort -u | sed 's/.*/ABSENT(&)/'
} > run/mac/absent.c
