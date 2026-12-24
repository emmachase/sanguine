#!/bin/sh
# Puts the text of metal/shaders into metal/src/shaders.blood. Run it after changing a shader, from anywhere.
#
# As bytes and not as text: the linker on Linux keeps all text of a file when any of it is used, so every app there would
# carry the shaders for macOS.
set -e
cd "$(dirname "$0")"
{
    echo "// Made from metal/shaders by metal/embed.sh, don't edit."
    echo '/// The shaders as text. Metal compiles them when the renderer opens.'
    echo 'namespace sp.metal'
    for n in common main blur grow mips custom_head custom_tail; do
        printf '\nconst %s: [u8; %d] = b"' "$(echo $n | tr a-z A-Z)" "$(wc -c < shaders/$n.metal)"
        sed 's/\\/\\\\/g; s/"/\\"/g; s/$/\\n/' "shaders/$n.metal" | tr -d '\n'
        echo '"'
    done
} > src/shaders.blood
