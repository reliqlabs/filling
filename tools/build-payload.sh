#!/bin/sh
#
# Build the offline puzzle payload: assets/filling.html, one file with the
# WebAssembly engine embedded in it.
#
# The app doesn't need this script to run. assets/filling.html is checked in;
# this only regenerates it after a change to the engine in vendor/puzzles.
#
# Needs emscripten. If EMSDK isn't already set up, point EMSDK_ENV at an
# emsdk_env.sh, or install it:
#
#   git clone https://github.com/emscripten-core/emsdk ~/emsdk
#   cd ~/emsdk && ./emsdk install latest && ./emsdk activate latest
#
set -e

root=$(cd "$(dirname "$0")/.." && pwd)
puzzles="$root/vendor/puzzles"
build="$root/.build/wasm"
out="$root/assets/filling.html"

if ! command -v emcc >/dev/null 2>&1; then
    for candidate in "$EMSDK_ENV" "$HOME/emsdk/emsdk_env.sh" \
                     /opt/emsdk/emsdk_env.sh /tmp/emsdk/emsdk_env.sh; do
        if [ -n "$candidate" ] && [ -f "$candidate" ]; then
            # shellcheck disable=SC1090
            . "$candidate" >/dev/null 2>&1
            break
        fi
    done
fi

if ! command -v emcc >/dev/null 2>&1; then
    echo "build-payload: emcc not found. See the comment at the top of this" >&2
    echo "script for how to install emscripten, or set EMSDK_ENV." >&2
    exit 1
fi

if ! command -v perl >/dev/null 2>&1; then
    echo "build-payload: perl is needed to generate the page." >&2
    exit 1
fi

echo "building engine (single file, wasm embedded)"
# SINGLE_FILE embeds the .wasm in the .js as base64, so the page makes no
# network or file requests of its own: that's what lets it run from a string
# inside a WebView with no server and no file permissions.
#
# The browser minimums are raised from the ones the puzzle collection
# declares because current emscripten refuses to target versions that old.
emcmake cmake -S "$puzzles" -B "$build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DMIN_FIREFOX_VERSION=79 \
    -DMIN_CHROME_VERSION=85 \
    -DCMAKE_EXE_LINKER_FLAGS="-sSINGLE_FILE=1" >/dev/null
ninja -C "$build" filling >/dev/null

echo "building background generator"
# A second, much smaller build of the same generator, for a Web Worker:
# generating a grid takes seconds on a big one, and doing it on the page's
# own thread is what makes "new game" freeze. MODULARIZE gives us a
# factory to call once the worker is up.
mkdir -p "$build/gen"
emcc -O3 -ffile-prefix-map="$root/=" \
    -sSINGLE_FILE=1 -sENVIRONMENT=worker -sMODULARIZE=1 \
    -sEXPORT_NAME=createGenerator --no-entry \
    -sEXPORTED_FUNCTIONS='["_generate_description","_free_description","_malloc","_free"]' \
    -sEXPORTED_RUNTIME_METHODS='["ccall","UTF8ToString"]' \
    -I"$puzzles" \
    "$root/tools/gen/generator.c" \
    "$puzzles/filling.c" "$puzzles/nullfe.c" "$puzzles/malloc.c" \
    "$puzzles/misc.c" "$puzzles/random.c" "$puzzles/dsf.c" \
    -o "$build/gen/generator.js"
cat "$build/gen/generator.js" "$root/tools/gen/worker-glue.js" \
    > "$build/gen/worker.js"

echo "generating page"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
: > "$work/footer.html"
(cd "$work" && perl "$puzzles/html/jspage.pl" "$work/footer.html" \
    "$puzzles/html/filling.html" >/dev/null)

echo "assembling $out"
python3 - "$work/filling.html" "$build/filling.js" "$out" "$root/payload.json" \
    "$build/gen/worker.js" "$puzzles/LICENCE" <<'PY'
import base64, html, sys, re

page_path, js_path, out_path = sys.argv[1:4]
page = open(page_path, encoding="utf-8").read()
js = open(js_path, encoding="utf-8").read()

try:
    with open(sys.argv[6], encoding="utf-8") as f:
        licence = f.read()
except OSError as e:
    sys.exit(f"build-payload: cannot read LICENCE: {e}")
if not licence.strip():
    sys.exit("build-payload: LICENCE is empty")
licence_tag = f'<pre id="licencetext" hidden>{html.escape(licence)}</pre>\n'

# WebView cannot download saves, so the game autosaves. Restore leaderboard after 1.0 with LEADERBOARDS_ENABLED in App.tsx.
omit = ("save", "leaderboard")
for item in omit:
    pattern = rf'<li>\s*<button type="button" id="{item}">[^<]*</button>\s*</li>'
    page, count = re.subn(pattern, '', page)
    if count != 1:
        sys.exit(f"build-payload: expected one {item} menu item, found {count}")

# Inline the engine in place of its <script src>, so the result is one file.
script_tag = re.compile(r'<script defer type="text/javascript" src="[^"]*filling\.js"></script>')
if not script_tag.search(page):
    sys.exit("build-payload: didn't find the engine script tag to inline")

# Carry the engine in a data URL rather than as an inline <script>. It embeds
# the WebAssembly module as a string of raw bytes, and putting those through
# the HTML parser corrupts them: the page is declared as ASCII, and the
# parser's script-data states react to sequences like "<!--" that the binary
# can easily contain. Base64 in a data URL keeps the bytes away from both.
#
# The engine reads the DOM the moment it runs, which on the web page is
# arranged by loading it from <head> with 'defer'. Rather than depend on
# defer applying to a data: URL, move the script to the end of <body>, where
# the markup it looks for has already been parsed. 'defer' is kept as well:
# belt and braces, and harmless.
js_b64 = base64.b64encode(js.encode("utf-8")).decode("ascii")
engine_script = ('<script defer type="text/javascript" '
                 'src="data:text/javascript;charset=utf-8;base64,%s"></script>' % js_b64)
page = script_tag.sub('', page, count=1)
if '</body>' not in page:
    sys.exit("build-payload: no </body> to put the engine before")
page = page.replace('</body>', licence_tag + engine_script + '\n</body>', 1)

# The generated page says ASCII; the app payload is UTF-8.
page = page.replace('content="text/html; charset=ASCII"',
                    'content="text/html; charset=UTF-8"', 1)

# Trim the page furniture that belongs on a web page rather than in an app,
# and allow for the notch. Hiding rather than deleting keeps every element the
# engine looks up present in the DOM.
app_head = '''<meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no, viewport-fit=cover" />
<style>
/* Running as an app: no page headings, instructions or permalinks. */
body > h1, body > h2, body > hr, body > p, body > ul, body > div#apology,
body > address, #puzzle > p, #instructions {
    display: none !important;
}
body {
    margin: 0;
    background: #fff;
    /* Keep the puzzle clear of the notch and the home indicator. */
    padding: env(safe-area-inset-top) env(safe-area-inset-right)
             env(safe-area-inset-bottom) env(safe-area-inset-left);
    -webkit-user-select: none;
    user-select: none;
    -webkit-tap-highlight-color: transparent;
}
body.touch-layout #puzzle {
    /* The app owns the whole window. */
    height: calc(100dvh - env(safe-area-inset-top) - env(safe-area-inset-bottom));
}
.keypad-key {
    /* iOS tints buttons with the system accent colour, which turns the
     * digits blue; the puzzle's own text is black. */
    color: #000;
    -webkit-appearance: none;
    appearance: none;
}
</style>
'''
page = page.replace('<meta name="viewport" content="width=device-width, initial-scale=1" />',
                    app_head, 1)

# The generator worker travels in the page too, base64 again so that its
# bytes don't meet the HTML parser. The front end looks for this element,
# and does without background preparation if it isn't there.
worker_js = open(sys.argv[5], encoding="utf-8").read()
worker_b64 = base64.b64encode(worker_js.encode("utf-8")).decode("ascii")
worker_tag = ('<script id="puzzlegen" type="text/plain">%s</script>\n'
              % worker_b64)
page = page.replace('</body>', worker_tag + '</body>', 1)

open(out_path, "w", encoding="utf-8").write(page)

# The app imports the page as JSON: Metro bundles that without any asset or
# filesystem plumbing, and JSON escaping copes with a payload that contains
# backticks, "${" and raw bytes, which a TypeScript template literal would
# not.
import json
json_path = sys.argv[4]
with open(json_path, "w", encoding="utf-8") as f:
    json.dump({"html": page}, f)
print("  %.0f KB" % (len(page) / 1024))
PY

echo "done"
