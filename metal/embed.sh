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

# What custom_tail.metal becomes for the shaders in pictures/src, which metal/pretend compiles as C++
for n in rings pane; do
    awk '
        FNR == 1 { file++ }
        file == 1 && /struct Params/ { inside = 1; next }
        file == 1 && /^}/ { inside = 0 }
        file == 1 && inside {
            sub(/\/\/.*/, ""); sub(/;.*/, ""); kind = $1; sub(/^ *[A-Za-z0-9]+ /, "")
            floats = kind == "Color" ? 4 : kind == "float" ? 1 : substr(kind, 6) + 0
            many = split($0, names, /, */)
            for (i = 1; i <= many; i++) {
                if (at % 4 + floats > 4) at = (int(at / 4) + 1) * 4
                lines = lines "    u." names[i] " = numbers(" int(at / 4) ")." substr("xyzw", at % 4 + 1, floats) ";\n"
                at += floats
            }
        }
        file == 2 && /\/\/@/ { printf "%s", lines; next }
        file == 2
    ' ../pictures/src/$n.hlsl shaders/custom_tail.metal > pretend/custom_tail_$n.inc
done
