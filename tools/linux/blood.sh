#!/bin/bash
# Runs Blood in WSL on a copy of this checkout inside Linux's own file system, where it's much faster:
#   MSYS_NO_PATHCONV=1 wsl.exe -d Ubuntu -- bash -l /mnt/g/code/sanguine/tools/linux/blood.sh test wayland
set -e
here=$(cd "$(dirname "$0")/../.." && pwd)
copy=$HOME/.cache/sanguine/$(basename "$here")
mkdir -p "$copy"
rsync -a --delete --exclude .git --exclude .blood --exclude .claude --exclude out "$here/" "$copy/"
command -v clang > /dev/null || { sed 's/\r$//' "$here/tools/linux/cc.sh" > "$copy/../cc.sh"; chmod +x "$copy/../cc.sh"; export BLOOD_CC=$copy/../cc.sh; }
export PATH=$HOME/.blood/bin:$PATH
cd "$copy"
"${SG_RUN:-blood}" "$@"
