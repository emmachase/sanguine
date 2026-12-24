#!/bin/bash
# BLOOD_CC for a WSL without clang: compiles with the Windows clang and links with gcc. Blood passes relative paths for
# what it compiles, which work on both sides. The Windows clang is at $SG_CLANG.
clang=${SG_CLANG:-/mnt/c/tools/llvm-21.1.8/bin/clang.exe}
compile=
for a in "$@"; do
    case "$a" in
        -c | -S | -E | --version | -v | -dumpmachine | -print-*) compile=1 ;;
    esac
done
if [ -n "$compile" ]; then
    args=()
    for a in "$@"; do
        case "$a" in
            /tmp/* | /home/* | /mnt/* | /usr/*) a=$(wslpath -w "$a" 2>/dev/null || echo "$a") ;;
        esac
        args+=("$a")
    done
    exec "$clang" --target=x86_64-unknown-linux-gnu "${args[@]}"
fi
args=()
for a in "$@"; do
    case "$a" in
        --target=* | -fuse-ld=* | -Wno-override-module) ;;
        *) args+=("$a") ;;
    esac
done
[ -n "$SG_CC_LOG" ] && { printf '%q ' "${args[@]}"; echo; } >> "$SG_CC_LOG"
exec gcc "${args[@]}"
