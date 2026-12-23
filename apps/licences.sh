#!/usr/bin/env bash
#
# licences.sh: write apps/licences.txt, the notices both apps show.
# Run it after changing Rust or Android dependencies.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

out=apps/licences.txt
rule="------------------------"

{
    echo "Filling is built from the open source software below."
    printf '\n%s\nSimon Tatham'"'"'s Portable Puzzle Collection\n%s\n\n' "$rule" "$rule"
    cat vendor/puzzles/LICENCE

    # Only crates that end up in the app: no build tools, no proc macros.
    cargo tree -q -p filling-native --target aarch64-linux-android \
        -e normal,no-proc-macro --prefix none --format '{p}' |
        awk '$1 !~ /^filling-/ {print $1, substr($2, 2)}' | sort -u |
        while read -r name version; do
            dir=$(ls -d "${CARGO_HOME:-$HOME/.cargo}"/registry/src/*/"$name-$version" | head -1)
            printf '\n%s\n%s %s (Rust)\n' "$rule" "$name" "$version"
            grep -m1 -E '^(license|repository) *=' "$dir/Cargo.toml" | sed 's/^[^"]*"\(.*\)"$/\1/'
            printf '%s\n\n' "$rule"
            # Prefer MIT text where a crate offers a choice.
            text=$(ls "$dir"/LICENSE-MIT* "$dir"/LICENSE* "$dir"/LICENCE* "$dir"/COPYING* 2>/dev/null | head -1 || true)
            if [ -n "$text" ]; then
                cat "$text"
            elif grep -q '^license = "MPL-2.0"' "$dir/Cargo.toml"; then
                echo "Mozilla Public License 2.0, printed at the end. Source: https://crates.io/crates/$name/$version"
            else
                echo "MISSING LICENCE TEXT: $name" | tee /dev/stderr
            fi
        done

    printf '\n%s\nAndroid app only\n%s\n\n' "$rule" "$rule"
    cat apps/notices/android.txt
    printf '\n%s\nApache License 2.0\n%s\n\n' "$rule" "$rule"
    cat apps/notices/Apache-2.0.txt
    printf '\n%s\nMozilla Public License 2.0\n%s\n\n' "$rule" "$rule"
    cat apps/notices/MPL-2.0.txt
} >"$out"

echo "$(grep -c '(Rust)$' "$out") Rust crates, $(wc -c <"$out") bytes"
