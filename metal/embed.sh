#!/bin/sh
# Puts the text of metal/shaders into metal/src/shaders.blood. Run it after changing a shader, from anywhere.
set -e
cd "$(dirname "$0")"
{
    echo "// Made from metal/shaders by metal/embed.sh, don't edit."
    echo '/// The shaders as text. Metal compiles them when the renderer opens.'
    echo 'namespace sg.metal'
    for n in common main blur mips custom_head custom_tail; do
        printf '\nconst %s: str = r#"' "$(echo $n | tr a-z A-Z)"
        cat "shaders/$n.metal"
        echo '"#'
    done
} > src/shaders.blood
