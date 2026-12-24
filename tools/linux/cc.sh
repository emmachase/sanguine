#!/bin/bash
# BLOOD_CC for a WSL without clang: compiles with the Windows clang and links with gcc. Blood passes relative paths for
# what it compiles, which work on both sides. The Windows clang is at $SP_CLANG.
clang=${SP_CLANG:-/mnt/c/tools/llvm-21.1.8/bin/clang.exe}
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
            # Only lld understands the table. GNU ld takes what is named there and nowhere else for a wrong symbol.
            -faddrsig) a=-fno-addrsig ;;
        esac
        args+=("$a")
    done
    exec "$clang" --target=x86_64-unknown-linux-gnu "${args[@]}"
fi
# Blood's own library was compiled with that table. This makes a copy without it, once, and a list of files that names it.
without_table() {
    local list=$1 lib kept
    lib=$(grep -o '[^" ]*/libblood_std-[^" ]*\.a' "$list" | head -1)
    [ -z "$lib" ] && return
    kept=$HOME/.cache/spectrin/$(basename "$lib")
    if [ ! -f "$kept" ]; then
        objcopy --remove-section=.llvm_addrsig --strip-unneeded "$lib" "$kept.$$" && mv "$kept.$$" "$kept"
    fi
    sed -i "s|$lib|$kept|" "$list"
}
args=()
for a in "$@"; do
    case "$a" in
        @*) without_table "${a#@}"; args+=("$a") ;;
        --target=* | -fuse-ld=* | -Wno-override-module) ;;
        *) args+=("$a") ;;
    esac
done
[ -n "$SP_CC_LOG" ] && { printf '%q ' "${args[@]}"; echo; } >> "$SP_CC_LOG"
exec gcc "${args[@]}"
