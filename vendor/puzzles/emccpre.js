/*
 * emccpre.js: one of the Javascript components of an Emscripten-based
 * web/Javascript front end for Puzzles.
 *
 * The other parts of this system live in emcc.c and emcclib.js. It
 * also depends on being run in the context of a web page containing
 * an appropriate collection of bits and pieces (a canvas, some
 * buttons and links etc), which is generated for each puzzle by the
 * script html/jspage.pl.
 *
 * This file contains the Javascript code which is prefixed unmodified
 * to Emscripten's output via the --pre-js option. It declares all our
 * global variables, and provides the puzzle init function and a
 * couple of other helper functions.
 */

// Because this script is run using <script defer>, we can guarantee
// that the DOM is complete, so it's OK to look up elements
// immediately.  On the other hand, the Emscripten runtime hasn't
// started yet, so Module.cwrap isn't safe.

// Error handler to make any failures from here on visible to the
// user, maybe.
window.addEventListener("error", function (e) {
    alert(e.message);
});

// To avoid flicker while doing complicated drawing, we use two
// canvases, the same size. One is actually on the web page, and the
// other is off-screen. We do all our drawing on the off-screen one
// first, and then copy rectangles of it to the on-screen canvas in
// response to draw_update() calls by the game backend.
var onscreen_canvas, offscreen_canvas;

// A persistent drawing context for the offscreen canvas, to save
// requesting it for each individual graphics operation.
var ctx;

// Bounding rectangle for the copy to the onscreen canvas that will be
// done at drawing end time. Updated by js_canvas_draw_update and used
// by js_canvas_end_draw.
var update_xmin, update_xmax, update_ymin, update_ymax;

// Colour strings to use when drawing, to save converting them from C
// every time.
var colours = [];

// Module object for Emscripten. We fill in these parameters to ensure
// that when main() returns nothing will get cleaned up so we remain
// able to call the puzzle's various callbacks.
//
// Page loading order:
//
// 1. The browser starts reading *.html (which comes from jspage.pl)
// 2. It finds the <script> tag.  This is marked defer, so the
//    browser will start fetching and parsing it, but not execute it
//    until the page has loaded.
//
// Now the browser is loading *.html and *.js in parallel.  The
// html is rendered as we go, and the js is deferred.
//
// 3. The HTML finishes loading.  The browser is about to fire the
//    `DOMContentLoaded` event (ie `onload`) but before that, it
//    actually runs the deferred JS.  This consists of
//
//    (i) emccpre.js (this file).  This sets up various JS variables
//      including the emscripten Module object, which includes the
//      environment variables and argv seen by main().
//
//    (ii) emscripten's JS.  This starts the WASM loading.
//
// When this JS execution is complete, the browser fires the `onload`
// event.  This is ignored.  It continues loading the WASM.
//
// 4. The WASM loading and initialisation completes.  Emscripten's
//    runtime calls the C `main` to actually start the puzzle.  It
//    then calls initPuzzle, which:
//
//      (a) finds various DOM elements and bind them to variables,
//      which depends on the HTML having loaded (it has).
//
//      (b) makes various `cwrap` calls into the emscripten module to
//      set up hooks; this depends on the emscripten JS having been
//      loaded (it has).

var Module = {
    'preRun': function() {
        // Merge environment variables from HTML script elements.
        // This means you can add something like this to the HTML:
        // <script id="environment" type="application/json">
        //   { "LOOPY_DEFAULT": "20x10t11dh" }
        // </script>
        var envscript, k, v;
        for (envscript of document.querySelectorAll(
            "script#environment, script.environment"))
            for ([k, v] of
                 Object.entries(JSON.parse(envscript.textContent)))
                ENV[k] = v;
    },
    // Pass argv[1] as the fragment identifier (so that permalinks of
    // the form puzzle.html#game-id can launch the specified id).
    'arguments': [decodeURIComponent(location.hash)],
    'noExitRuntime': true
};

// Variables used by js_canvas_find_font_midpoint().
var midpoint_test_str = "ABCDEFGHIKLMNOPRSTUVWXYZ0123456789";
var midpoint_cache = [];

// Variables used by js_activate_timer() and js_deactivate_timer().
var timer;
var timer_reference;

// void timer_callback(double tplus);
//
// Called every frame while timing is active.
var timer_callback;

// The status bar object, if we have one.
var statusbar = document.getElementById("statusbar");

// Currently live blitters. We keep an integer id for each one on the
// JS side; the C side, which expects a blitter to look like a struct,
// simply defines the struct to contain that integer id.
var blittercount = 0;
var blitters = new Map();

// State for the dialog-box mechanism. dlg_dimmer and dlg_form are the
// page-darkening overlay and the actual dialog box respectively;
// dlg_return_funcs is a list of JS functions to be called when the OK
// button is pressed, to pass the results back to C.
var dlg_dimmer = null, dlg_form = null;

// Whether accepting the dialog now on screen will make a new puzzle, and
// so should say that it's working. The preferences dialog doesn't.
var dialog_generates = false;
var dlg_return_funcs = null;

// void dlg_return_sval(int index, const char *val);
// void dlg_return_ival(int index, int val);
//
// C-side entry points called by functions in dlg_return_funcs, to
// pass back the final value in each dialog control.
var dlg_return_sval, dlg_return_ival;

// Callback for reading from a savefile.  This will be filled in with
// a suitable closure by the JS loading code and called by
// js_savefile_read().  This assumes that only one file can be in the
// process of loading at a time.
var savefile_read_callback;
var get_save_file, free_save_file;
var autosave_key = "filling-autosave";
var autosave_enabled = false;

// void prefs_load_callback(midend *me, const char *prefs);
//
// Callback for passing in preferences data retrieved from localStorage.
var prefs_load_callback;

// The <ul> object implementing the game-type drop-down, and a list of
// the sub-lists inside it. Used by js_add_preset().
var gametypelist = document.getElementById("gametype");
var gametypesubmenus = [gametypelist];

// C entry point for miscellaneous events.
var command;

// C entry point for presses of the on-screen keypad buttons.
var keypad_key;

// The <form> encapsulating the menus.  Used by
// js_get_selected_preset() and js_select_preset().
var menuform = document.getElementById("gamemenu");

// The two anchors used to give permalinks to the current puzzle. Used
// by js_update_permalinks().
var permalink_seed = document.getElementById("permalink-seed");
var permalink_desc = document.getElementById("permalink-desc");

// The various buttons. Undo and redo are used by js_enable_undo_redo().
var specific_button = document.getElementById("specific");
var random_button = document.getElementById("random");
var prefs_button = document.getElementById("prefs");
var new_button = document.getElementById("new");
var daily_button = document.getElementById("daily");
var leaderboard_button = document.getElementById("leaderboard");
var restart_button = document.getElementById("restart");
var undo_button = document.getElementById("undo");
var redo_button = document.getElementById("redo");
var hint_button = document.getElementById("hint");
var solve_button = document.getElementById("solve");
var save_button = document.getElementById("save");
var load_button = document.getElementById("load");
var help_button = document.getElementById("help");
var licence_button = document.getElementById("licence");

// The container for the on-screen keypad, if the page has one. We
// fill this in with one button per key the puzzle asks for, so that
// a device with no physical keyboard can still type into puzzles
// that need it.
var keypad = document.getElementById("keypad");

// Set when the page is being viewed on a small screen, or one whose
// primary pointing device is a finger.
var touch_layout = window.matchMedia !== undefined &&
    window.matchMedia("(pointer: coarse), (max-width: 45em)").matches;

var daily_game_prefix = "13x9#filling-daily-v1-";
var daily_status_element = null;
var daily_attempt = null;
var daily_timer = null;
var daily_attempt_counter = 0;
var daily_notice = null;
var last_game_status = 0;

// A div element enclosing both the puzzle and its status bar, used
// for positioning the resize handle.
var resizable_div = document.getElementById("resizable");

// Alternatively, an extrinsically sized div that we will size the
// puzzle to fit.
var containing_div = document.getElementById("puzzlecanvascontain");

// A page can offer both of the above, in which case we choose between
// them. On a touch screen, dragging a ten-pixel resize handle is not a
// gesture anyone can perform, and a puzzle wider than the viewport
// can't be played at all, so fit the whole puzzle to the space
// available, and let the user pinch to zoom in when the squares come
// out too small to aim at. On a desktop browser, keep the resize
// handle and the remembered size.
if (resizable_div !== null && containing_div !== null) {
    if (touch_layout) {
        resizable_div = null;
        document.body.classList.add("touch-layout");
    } else {
        containing_div = null;
    }
}

// The current front-end scale factor.  This is how many logical
// pixels (as seen by the mid end and back end) there are to one
// physical pixel in the canvas.  It's applied as a scaling to the
// graphics context and also used to adjust co-ordinates for things
// that don't pass through that scaling.
//
// In order to keep pixel boundaries where the back end expects them
// to be, this is always an integer and at least 1, so it's not
// necessarily the same as window.devicePixelRatio.
var fe_scale = 1;

// Quarter turns clockwise from the puzzle's own drawing to the screen.
// Text is turned back by the same amount, so it always reads upright.
var board_turn = 0;

// The space inside the containing div, without its padding.
function puzzle_space() {
    var s = window.getComputedStyle(containing_div);
    return {w: containing_div.clientWidth -
               parseFloat(s.paddingLeft) - parseFloat(s.paddingRight),
            h: containing_div.clientHeight -
               parseFloat(s.paddingTop) - parseFloat(s.paddingBottom)};
}

/*
 * Turn the grid if it fits the space better that way. On a phone held
 * sideways, also keep the grid and the keypad where they were on the
 * phone, so that only the text turns. Returns true if the turn changed.
 */
function update_board_turn() {
    if (containing_div === null) return false;
    var angle = window.orientation !== undefined ? window.orientation :
        window.screen.orientation ? window.screen.orientation.angle : 0;
    // Which side the bottom of the phone is on: 1 is right, 3 is left.
    var side = 0;
    if (window.innerWidth > window.innerHeight && window.innerHeight < 600)
        side = angle === 90 ? 1 : angle === -90 || angle === 270 ? 3 : 0;
    document.body.classList.toggle("sideways", side !== 0);
    document.body.classList.toggle("side-left", side === 3);

    var turn = 0, size = /^(\d+)x(\d+)/.exec(current_params() || "");
    if (size !== null) {
        var space = puzzle_space();
        var across = side ? space.h : space.w, down = side ? space.w : space.h;
        var w = +size[1] + 1, h = +size[2] + 1;
        if (Math.min(across / h, down / w) > Math.min(across / w, down / h))
            turn = 1;
    }
    turn = (turn - side + 4) % 4;
    var changed = turn !== board_turn;
    board_turn = turn;
    return changed;
}

// Helper function to find the absolute position of a given DOM
// element on a page, by iterating upwards through the DOM finding
// each element's offset from its parent, and thus calculating the
// page-relative position of the target element.
function element_coords(element) {
    var ex = 0, ey = 0;
    while (element.offsetParent) {
        ex += element.offsetLeft;
        ey += element.offsetTop;
        element = element.offsetParent;
    }
    return {x: ex, y:ey};
}

// Helper function which is passed a mouse event object and a DOM
// element, and returns the coordinates of the mouse event relative to
// the top left corner of the element.
//
// This uses the element's on-screen rectangle and the event's
// viewport-relative coordinates, so that it stays right when an
// element between this one and the document is scrolled: a puzzle too
// big for a small screen is displayed in a scrolling container, and
// working from page coordinates and offsetLeft/offsetTop would be out
// by the container's scroll offset, aiming clicks at the wrong square.
function relative_mouse_coords(event, element) {
    var rect = element.getBoundingClientRect();
    return {x: event.clientX - rect.left,
            y: event.clientY - rect.top};
}

// Higher-level mouse helper function to specifically map mouse
// coordinates into the coordinates on a canvas that appear under it.
// This depends on the details of how a canvas gets scaled by CSS.
function canvas_mouse_coords(event, element) {
    var rect = element.getBoundingClientRect();
    var rcoords = relative_mouse_coords(event, element);
    // Assume that the CSS object-fit property is "fill" (the default).
    var w = element.width / fe_scale, h = element.height / fe_scale;
    var x = rcoords.x * w / rect.width, y = rcoords.y * h / rect.height;
    switch (board_turn) {
      case 1: return {x: y, y: w - x};
      case 2: return {x: w - x, y: h - y};
      case 3: return {x: h - y, y: x};
    }
    return {x: x, y: y};
}

// Set the font on a CanvasRenderingContext2d based on the CSS font
// for the canvas, the requested size, and whether we want something
// monospaced.
function canvas_set_font(ctx, size, monospaced) {
    var s = window.getComputedStyle(onscreen_canvas);
    // First set something that we're certain will work.  Constructing
    // the font string from the computed style is a bit fragile, so
    // this acts as a fallback.
    ctx.font = `${size}px ` + (monospaced ? "monospace" : "sans-serif");
    // In CSS Fonts Module Level 4, "font-stretch" gets serialised as
    // a percentage, which can't be used in
    // CanvasRenderingContext2d.font, so we omit it.
    ctx.font = `${s.fontStyle} ${s.fontWeight} ${size}px ` +
        (monospaced ? "monospace" : s.fontFamily);
}

// Enable and disable items in the CSS menus.
function disable_menu_item(item, disabledFlag) {
    item.disabled = disabledFlag;
}

// Dialog-box functions called from both C and JS.
function dialog_init(titletext) {
    // Forward compatibility: Delete form and dimmer if they already
    // exist.
    dlg_dimmer = document.getElementById("dlgdimmer");
    if (dlg_dimmer) dlg_dimmer.parentElement.removeChild(dlg_dimmer);
    dlg_form = document.getElementById("dlgform");
    if (dlg_form) dlg_form.parentElement.removeChild(dlg_form);

    // Create an overlay on the page which darkens everything
    // beneath it.
    dlg_dimmer = document.createElement("div");
    dlg_dimmer.id = "dlgdimmer";

    // Now create a form which sits on top of that in turn.
    dlg_form = document.createElement("form");
    dlg_form.id = "dlgform";

    var title = document.createElement("h2");
    title.appendChild(document.createTextNode(titletext));
    dlg_form.appendChild(title);

    // Only C config dialogs have values to return to cfg_end().
    dlg_return_funcs = null;
}

function dialog_launch(ok_function, cancel_function) {
    // Put in the OK and Cancel buttons at the bottom.
    var button;

    if (ok_function) {
        button = document.createElement("input");
        button.type = "button";
        button.value = "OK";
        button.onclick = ok_function;
        dlg_form.appendChild(button);
    }

    if (cancel_function) {
        button = document.createElement("input");
        button.type = "button";
        button.value = "Cancel";
        button.onclick = cancel_function;
        dlg_form.appendChild(button);
    }

    document.body.appendChild(dlg_dimmer);
    document.body.appendChild(dlg_form);
    dlg_form.querySelector("input,select,a").focus();
}

function dialog_cleanup() {
    document.body.removeChild(dlg_dimmer);
    document.body.removeChild(dlg_form);
    dlg_dimmer = dlg_form = null;
    onscreen_canvas.focus();
}

function show_text_dialog(title, source) {
    if (dlg_dimmer !== null || !source) return;
    dialog_init(title);
    var text = document.createElement("div");
    text.className = "dlgtext";
    if (source.tagName === "PRE") {
        var pre = document.createElement("pre");
        pre.textContent = source.textContent;
        text.appendChild(pre);
    } else {
        for (var child of source.childNodes)
            text.appendChild(child.cloneNode(true));
    }
    dlg_form.appendChild(text);
    dialog_launch(dialog_cleanup);
}

/*
 * Fill in a height to go with the width the user has just typed, picking
 * the one that comes closest to using up the space the puzzle has to draw
 * in. Saves working out by hand what shape of grid fits the screen you
 * happen to be playing on.
 *
 * The puzzle is laid out on square tiles with a half-tile margin all
 * round, so a w-by-h grid wants (w+1) by (h+1) tiles, and the height that
 * matches the shape of the space is (w+1) * availheight/availwidth - 1.
 *
 * It's only a suggestion: typing a height in yourself turns it off for the
 * rest of the dialog.
 */
function suggest_dialog_height() {
    if (dlg_form === null) return;
    var width_box = dlg_form.querySelector('input[data-dimension="width"]');
    var height_box = dlg_form.querySelector('input[data-dimension="height"]');
    if (!width_box || !height_box) return;
    if (height_box.dataset.chosenByUser === "yes") return;

    var w = parseInt(width_box.value, 10);
    if (!(w > 0)) return;

    var box = containing_div !== null ? containing_div : onscreen_canvas;
    var avail_w = box.clientWidth || box.offsetWidth;
    var avail_h = box.clientHeight || box.offsetHeight;
    if (!(avail_w > 0) || !(avail_h > 0)) return;

    var h = Math.round((w + 1) * (avail_h / avail_w)) - 1;
    if (h < 1) h = 1;
    height_box.value = h;
}

/*
 * Making a new puzzle can take a noticeable while on a big grid, and it
 * happens on this thread: nothing repaints and no input is handled until
 * it finishes, so without saying anything we'd just look wedged.
 *
 * So put a message up, wait for it to actually appear on screen, and only
 * then start work. The spinner animates a transform, which the compositor
 * keeps going on its own, so it carries on turning even while this thread
 * is inside the generator.
 */
var busy_box = null;

function show_busy(message) {
    if (busy_box === null) {
        var style = document.createElement("style");
        style.textContent =
            "@keyframes puzzle-busy-spin { to { transform: rotate(360deg); } }";
        document.head.appendChild(style);

        busy_box = document.createElement("div");
        busy_box.id = "busy";
        busy_box.style.cssText = [
            "position: fixed", "left: 50%", "top: 50%",
            "transform: translate(-50%, -50%)",
            "display: flex", "align-items: center", "gap: 0.75em",
            "padding: 1em 1.25em",
            "background: rgba(255, 255, 255, 0.95)",
            "border: 1px solid rgb(150, 150, 150)",
            "border-radius: 0.5em",
            "font: inherit", "font-size: 16px", "color: #000",
            "z-index: 200"
        ].join(";");

        var spinner = document.createElement("div");
        spinner.style.cssText = [
            "width: 1.25em", "height: 1.25em", "flex: 0 0 auto",
            "border: 0.2em solid rgba(0, 0, 0, 0.2)",
            "border-top-color: rgba(0, 0, 0, 0.7)",
            "border-radius: 50%",
            "animation: puzzle-busy-spin 0.8s linear infinite"
        ].join(";");
        busy_box.appendChild(spinner);

        var text = document.createElement("span");
        text.className = "busy-text";
        busy_box.appendChild(text);
    }
    busy_box.querySelector(".busy-text").textContent = message;
    if (busy_box.parentNode === null) document.body.appendChild(busy_box);
}

function hide_busy() {
    if (busy_box !== null && busy_box.parentNode !== null)
        busy_box.parentNode.removeChild(busy_box);
}

function host_message(type, details) {
    var message = Object.assign({type: type}, details || {});
    if (window.ReactNativeWebView && window.ReactNativeWebView.postMessage)
        window.ReactNativeWebView.postMessage(JSON.stringify(message));
    window.dispatchEvent(new CustomEvent("puzzle-host-message",
                                         {detail: message}));
}

function daily_date(now_ms) {
    return new Date(now_ms - 25200000).toISOString().slice(0, 10);
}

function format_daily_time(milliseconds) {
    var hundredths = Math.floor(milliseconds / 10);
    var minutes = Math.floor(hundredths / 6000);
    var seconds = Math.floor(hundredths / 100) % 60;
    var centis = hundredths % 100;
    return minutes + ":" + String(seconds).padStart(2, "0") +
        "." + String(centis).padStart(2, "0");
}

function current_daily_elapsed() {
    if (daily_attempt === null) return 0;
    if (daily_attempt.completed) return daily_attempt.elapsed_ms;
    var mono_delta = performance.now() - daily_attempt.started_perf;
    var wall_delta = Date.now() - daily_attempt.started_wall;
    daily_attempt.elapsed_ms = Math.max(
        0, daily_attempt.elapsed_ms, mono_delta, wall_delta);
    return daily_attempt.elapsed_ms;
}

function show_daily_notice(text) {
    daily_notice = text;
    update_daily_status();
}

function update_daily_status() {
    if (daily_status_element === null) return;
    if (daily_attempt === null) {
        if (daily_notice !== null) {
            daily_status_element.textContent = daily_notice;
            daily_status_element.hidden = false;
        } else {
            daily_status_element.hidden = true;
        }
        return;
    }
    var elapsed = current_daily_elapsed();
    var text = "Daily " + format_daily_time(elapsed);
    if (daily_attempt.expired) {
        if (daily_attempt.assisted) text += " · Assisted*";
        text += " · Daily challenge expired. Start today's run.";
    } else if (daily_attempt.completed) {
        text += daily_attempt.assisted ?
            " · Assisted" : " · Complete";
    } else if (daily_attempt.assisted) {
        text += " · Assisted*";
    }
    daily_status_element.textContent = text;
    daily_status_element.hidden = false;
}

function reset_daily_attempt(date, game_id, saved) {
    clearInterval(daily_timer);
    var started_wall = saved ? saved.started_wall : Date.now();
    daily_attempt_counter += 1;
    daily_attempt = {
        attempt_id: daily_attempt_counter,
        date: date,
        game_id: game_id,
        started_perf: performance.now() - (Date.now() - started_wall),
        started_wall: started_wall,
        elapsed_ms: saved && Number.isFinite(saved.elapsed_ms) ? saved.elapsed_ms : 0,
        assisted: saved ? saved.assisted === true : false,
        completed: false,
        expired: false,
        ended_sent: false
    };
    daily_notice = null;
    daily_timer = setInterval(update_daily_status, 100);
    update_daily_status();
    host_message("daily-started", {
        attemptId: daily_attempt.attempt_id,
        date: daily_attempt.date,
        gameId: daily_attempt.game_id
    });
    autosave();
}

function end_daily_attempt() {
    if (daily_timer !== null) clearInterval(daily_timer);
    daily_timer = null;
    if (daily_attempt !== null) {
        var ended = daily_attempt;
        daily_attempt = null;
        if (!ended.ended_sent) {
            ended.ended_sent = true;
            host_message("daily-ended", {
                attemptId: ended.attempt_id,
                date: ended.date,
                gameId: ended.game_id
            });
        }
    }
    daily_notice = null;
    update_daily_status();
}

function mark_daily_assisted() {
    if (daily_attempt === null || daily_attempt.completed) return;
    daily_attempt.assisted = true;
    update_daily_status();
}

function start_daily_challenge() {
    end_daily_attempt();
    while_busy("Generating daily challenge...", function() {
        var date = daily_date(Date.now());
        var id = daily_game_prefix + date;
        if (!use_prepared_game(id, true)) {
            show_daily_notice("Could not generate daily challenge.");
            host_message("daily-error", {date: date});
            return;
        }
        if (daily_date(Date.now()) !== date) {
            show_daily_notice("Daily challenge expired. Start today's run.");
            return;
        }
        reset_daily_attempt(date, id);
    });
}

function game_status_changed(status) {
    if (status === 1 && last_game_status !== 1 &&
        daily_attempt !== null && !daily_attempt.completed) {
        var raw_ms = Math.max(1, current_daily_elapsed());
        var rounded_ms = Math.ceil(raw_ms / 10) * 10;
        daily_attempt.elapsed_ms = rounded_ms;
        daily_attempt.completed = true;
        if (daily_timer !== null) clearInterval(daily_timer);
        daily_timer = null;
        if (rounded_ms >= 86400000) {
            daily_attempt.expired = true;
            update_daily_status();
            if (!daily_attempt.ended_sent) {
                daily_attempt.ended_sent = true;
                host_message("daily-ended", {
                    attemptId: daily_attempt.attempt_id,
                    date: daily_attempt.date,
                    gameId: daily_attempt.game_id
                });
            }
        } else {
            update_daily_status();
            host_message("daily-completed", {
                attemptId: daily_attempt.attempt_id,
                date: daily_attempt.date,
                gameId: daily_attempt.game_id,
                elapsedMs: daily_attempt.elapsed_ms,
                assisted: daily_attempt.assisted
            });
        }
    }
    last_game_status = status;
}

function save_file_text() {
    var ptr = get_save_file();
    try {
        return UTF8ToString(ptr);
    } finally {
        free_save_file(ptr);
    }
}

function read_save_file(bytes, load) {
    var pos = 0;
    savefile_read_callback = function(buf, len) {
        if (len < 0 || pos + len > bytes.length) return false;
        writeArrayToMemory(bytes.subarray(pos, pos + len), buf);
        pos += len;
        return true;
    };
    try {
        return load();
    } finally {
        savefile_read_callback = null;
    }
}

function autosave() {
    // The first post_move() is for the random game, before restore.
    if (!autosave_enabled) return;
    try {
        var daily = null;
        if (daily_attempt !== null && !daily_attempt.completed) {
            daily = {
                date: daily_attempt.date,
                game_id: daily_attempt.game_id,
                started_wall: daily_attempt.started_wall,
                elapsed_ms: current_daily_elapsed(),
                assisted: daily_attempt.assisted
            };
        }
        localStorage.setItem(autosave_key, JSON.stringify({
            save: save_file_text(), daily: daily
        }));
    } catch (error) {
        console.warn(error);
    }
}

function restore_autosave() {
    try {
        if (location.hash.length > 1) return;
        var stored = localStorage.getItem(autosave_key);
        if (stored === null) return;

        var data, loaded = false;
        try {
            data = JSON.parse(stored);
            if (data && typeof data.save === "string") {
                var bytes = new TextEncoder().encode(data.save);
                var restore_game = Module.cwrap('restore_game', 'boolean', []);
                loaded = read_save_file(bytes, restore_game);
            }
        } catch (error) {
            console.warn(error);
        }
        if (!loaded) {
            localStorage.removeItem(autosave_key);
            return;
        }

        var daily = data.daily;
        if (daily && typeof daily.date === "string" &&
            daily.game_id === daily_game_prefix + daily.date &&
            Number.isFinite(daily.started_wall)) {
            var age = Date.now() - daily.started_wall;
            if (age > 0 && age < 86400000)
                reset_daily_attempt(daily.date, daily.game_id, daily);
        }
    } catch (error) {
        console.warn(error);
    } finally {
        autosave_enabled = true;
    }
}

/*
 * Keeping the next puzzle ready.
 *
 * Generating a grid takes long enough on a big one to be worth not
 * waiting for, and it can't be done on this thread without freezing the
 * page. So if the page ships a generator worker, we ask it for a puzzle
 * of the size being played as soon as the current one is on screen. By
 * the time "new game" is asked for, the answer is usually already here
 * and starting it is instant; if it isn't, we fall back to generating
 * the normal way.
 *
 * One puzzle is prepared at a time and then the worker sits idle, so
 * this costs one core for a few seconds after each new game and nothing
 * afterwards.
 */
var generator_worker = null;      // the worker, once started
var prepared_game = null;         // {params, desc} ready to play
var preparing_params = null;      // params we're waiting on
var get_params_string = null;     // C entry points, set up in initPuzzle
var use_prepared_game = null;
var free_text_format_fn = null;

function current_params() {
    if (get_params_string === null) return null;
    var ptr = get_params_string();
    if (!ptr) return null;
    var params = UTF8ToString(ptr);
    free_text_format_fn(ptr);
    return params;
}

function start_generator() {
    if (generator_worker !== null) return generator_worker;
    var source = document.getElementById("puzzlegen");
    if (source === null || !window.Worker) return null;   // page didn't ship one
    try {
        var bytes = Uint8Array.from(atob(source.textContent.trim()),
                                    function(c) { return c.charCodeAt(0); });
        var url = URL.createObjectURL(new Blob([bytes],
                                               {type: "text/javascript"}));
        generator_worker = new Worker(url);
        generator_worker.onmessage = function(event) {
            preparing_params = null;
            if (event.data && event.data.desc)
                prepared_game = {params: event.data.params,
                                 desc: event.data.desc};
        };
        generator_worker.onerror = function() {
            /* Not worth bothering the player about: they just get the
             * ordinary wait when they ask for a new game. */
            generator_worker = null;
            preparing_params = null;
        };
    } catch (e) {
        generator_worker = null;
    }
    return generator_worker;
}

/*
 * Ask for the next puzzle, unless one for these parameters is ready or
 * already on its way. Called after each new game.
 */
function prepare_next_game() {
    var params = current_params();
    if (params === null) return;
    if (prepared_game !== null && prepared_game.params !== params)
        prepared_game = null;          // size changed; that one's no use
    if (prepared_game !== null || preparing_params === params) return;
    var worker = start_generator();
    if (worker === null) return;
    preparing_params = params;
    worker.postMessage({params: params});
}

/*
 * Start a new game, using the prepared one if it fits. Returns true if
 * it managed that, in which case there was no wait to explain.
 */
function start_prepared_game() {
    if (prepared_game === null || use_prepared_game === null) return false;
    var params = current_params();
    if (params === null || prepared_game.params !== params) return false;
    var id = prepared_game.params + ":" + prepared_game.desc;
    prepared_game = null;
    if (!use_prepared_game(id, false)) return false;
    prepare_next_game();
    return true;
}

/*
 * Run something slow with that message up. Two frames of delay: the first
 * gets the message into the next painted frame, the second runs the work
 * once it's there.
 */
function while_busy(message, work) {
    show_busy(message);
    requestAnimationFrame(function() {
        requestAnimationFrame(function() {
            try {
                work();
            } finally {
                hide_busy();
            }
        });
    });
}

function set_capture(element, event) {
    // This is only needed if we don't have Pointer Events available.
    if (element.setCapture !== undefined &&
        element.setPointerCapture === undefined) {
        element.setCapture(true);
        return;
    }
}

// Init function called early in main().
function initPuzzle() {
    // Construct the off-screen canvas used for double buffering.
    onscreen_canvas = document.getElementById("puzzlecanvas");
    offscreen_canvas = document.createElement("canvas");
    ctx = offscreen_canvas.getContext('2d', { alpha: false });

    // Stop right-clicks on the puzzle from popping up a context menu.
    // We need those right-clicks!
    onscreen_canvas.oncontextmenu = function(event) { return false; }

    // Sizing hooks, shared between the resize handle, the two-finger
    // zoom gesture and the automatic fit to the container.
    var resize_puzzle = Module.cwrap('resize_puzzle',
                                     'void', ['number', 'number']);
    var rescale_puzzle = Module.cwrap('rescale_puzzle', 'void', []);
    // Set once the user has chosen a size, after which we stop
    // second-guessing them by refitting to the container.
    var user_sized = false;

    // Set up mouse handlers. We do a bit of tracking of the currently
    // pressed mouse buttons, to avoid sending mousemoves with no
    // button down (our puzzles don't want those events).
    var mousedown = Module.cwrap('mousedown', 'boolean',
                                 ['number', 'number', 'number']);

    var button_phys2log = [null, null, null];
    var buttons_down = function() {
        var i, toret = 0;
        for (i = 0; i < 3; i++)
            if (button_phys2log[i] !== null)
                toret |= 1 << button_phys2log[i];
        return toret;
    };

    // The id of the touch or stylus contact we're currently
    // following for dragging, or null if there isn't one, plus the
    // last position we reported for it.
    var touch_pointer = null, touch_last = null;

    // When a finger was last on the canvas, so that we can recognise
    // the mouse events a browser synthesises just afterwards.
    var touch_recent = -Infinity;

    // Every touch or stylus contact currently on the canvas, by
    // pointer id, so that we can recognise a two-finger gesture.
    var touches = new Map();

    // State of an in-progress two-finger pan and zoom, if any.
    var gesture = null;

    var touch_drag_to = function(xy) {
        /*
         * Walk from the last position we reported to this one, rather
         * than jumping. A finger can cross several squares between
         * two pointer events (browsers coalesce them to about one a
         * frame, and a flick moves fast), and a puzzle is told only
         * the coordinate we give it: Filling, for instance, adds just
         * the square under that one point to its selection. Without
         * this, a quick swipe selects a dotted line of squares.
         *
         * The step is bounded below so that small tiles aren't missed
         * and above so that a very long jump doesn't cost a silly
         * number of calls.
         */
        if (touch_last !== null) {
            var dx = xy.x - touch_last.x, dy = xy.y - touch_last.y;
            var dist = Math.sqrt(dx * dx + dy * dy);
            var step = Math.max(4, dist / 64);
            for (var d = step; d < dist; d += step)
                mousemove(touch_last.x + dx * (d / dist),
                          touch_last.y + dy * (d / dist), 1);
        }
        mousemove(xy.x, xy.y, 1);   // 1 = left button held down
        touch_last = xy;
    };

    var touch_drag_end = function(xy) {
        if (touch_pointer === null) return;
        mouseup(xy.x, xy.y, 0);
        touch_pointer = null;
        touch_last = null;
    };

    // Centre and separation of the two fingers of a gesture, in
    // client coordinates.
    var gesture_geometry = function() {
        var pts = [];
        for (var p of touches.values()) {
            pts.push(p);
            if (pts.length === 2) break;
        }
        var dx = pts[1].x - pts[0].x, dy = pts[1].y - pts[0].y;
        return {cx: (pts[0].x + pts[1].x) / 2, cy: (pts[0].y + pts[1].y) / 2,
                dist: Math.max(1, Math.sqrt(dx * dx + dy * dy))};
    };

    /*
     * Pan and zoom the puzzle in response to a two-finger gesture.
     * Panning scrolls the container; zooming asks the mid end to lay
     * the puzzle out at the new size, so the result stays crisp
     * instead of being a stretched bitmap, and keeps the point
     * between the fingers underneath them.
     *
     * The zoom is measured against the separation the fingers started
     * with, not the last position we saw, because the browser reports
     * one finger at a time: taking each event as an increment would
     * see the separation change every time a single finger moved, and
     * a straight two-finger pan would drift in and out of zoom.
     */
    var pan_zoom = function(now) {
        if (containing_div === null) return;

        containing_div.scrollLeft -= now.cx - gesture.cx;
        containing_div.scrollTop -= now.cy - gesture.cy;
        gesture.cx = now.cx;
        gesture.cy = now.cy;

        var dpr = window.devicePixelRatio || 1;
        var before = onscreen_canvas.getBoundingClientRect();
        var target = gesture.width0 * (now.dist / gesture.dist0);
        // Don't shrink below roughly the space we have, and don't grow
        // beyond a canvas the C side is willing to allocate.
        target = Math.max(containing_div.clientWidth / 2,
                          Math.min(3072 / dpr, target));
        if (Math.abs(target - before.width) < 1) return;

        // Where the fingers are, as a fraction of the puzzle.
        var fx = (now.cx - before.left) / before.width;
        var fy = (now.cy - before.top) / before.height;
        var across = Math.round(target * dpr);
        var down = Math.round(target * dpr * before.height / before.width);
        if (board_turn & 1)
            resize_puzzle(down, across);
        else
            resize_puzzle(across, down);
        user_sized = true;
        // Put the point that was between the fingers back under them.
        var after = onscreen_canvas.getBoundingClientRect();
        containing_div.scrollLeft += after.left + fx * after.width - now.cx;
        containing_div.scrollTop += after.top + fy * after.height - now.cy;
    };

    /*
     * Gesture updates are applied once a frame. The browser delivers a
     * separate event per finger, so acting on each one in turn would
     * work from half-updated finger positions; waiting for the frame
     * also keeps the relayout that zooming causes down to one a frame.
     */
    var gesture_pending = false;
    var gesture_update = function() {
        if (gesture_pending || gesture === null) return;
        gesture_pending = true;
        window.requestAnimationFrame(function() {
            gesture_pending = false;
            if (gesture !== null && touches.size >= 2)
                pan_zoom(gesture_geometry());
        });
    };

    /*
     * When the fingers leave, if the puzzle now fits the space again,
     * go back to sizing it automatically.
     */
    var gesture_finished = function() {
        if (containing_div === null || !user_sized) return;
        if (onscreen_canvas.offsetWidth <= containing_div.clientWidth &&
            onscreen_canvas.offsetHeight <= containing_div.clientHeight) {
            user_sized = false;
            rescale_puzzle();
        }
    };

    onscreen_canvas.onpointerdown = function(event) {
        // Arrange that all mouse (and pointer) events are sent to
        // this element until all buttons are released.  We can assume
        // that if we managed to receive a pointerdown event,
        // Element.setPointerCapture() is available.
        onscreen_canvas.setPointerCapture(event.pointerId);

        // Touches and stylus contacts are handled here rather than
        // via the browser's compatibility mouse events, because those
        // don't include a stream of mousemoves: the browser assumes a
        // moving finger means a scroll, and gives us a single click at
        // the end (or nothing at all). Puzzles that want a drag, such
        // as Filling's drag over several squares to select them, need
        // the intermediate positions. Calling preventDefault() below
        // suppresses the compatibility events, so the puzzle doesn't
        // see the same gesture twice.
        if (event.pointerType === "mouse")
            return;
        event.preventDefault();
        touches.set(event.pointerId, {x: event.clientX, y: event.clientY});

        if (touches.size === 1) {
            // One finger: drag the puzzle's own interface.
            touch_pointer = event.pointerId;
            touch_last = null;
            var xy = canvas_mouse_coords(event, onscreen_canvas);
            mousedown(xy.x, xy.y, 0);
            touch_last = xy;
            onscreen_canvas.focus();
        } else if (touches.size === 2) {
            // A second finger means the user wants to move around the
            // puzzle rather than play it, so end the drag in progress
            // and start panning and zooming instead.
            if (touch_pointer !== null)
                touch_drag_end(canvas_mouse_coords(event, onscreen_canvas));
            gesture = gesture_geometry();
            gesture.dist0 = gesture.dist;
            gesture.width0 = onscreen_canvas.getBoundingClientRect().width;
        }
    }

    onscreen_canvas.onpointermove = function(event) {
        if (!touches.has(event.pointerId))
            return;
        event.preventDefault();
        touches.set(event.pointerId, {x: event.clientX, y: event.clientY});

        if (gesture !== null) {
            gesture_update();
            return;
        }
        if (event.pointerId !== touch_pointer)
            return;
        /*
         * Use the coalesced events if the browser has them: they're
         * the positions it merged into this one event, so following
         * them gives us the finger's real path rather than a chord
         * across it.
         */
        var raw = event.getCoalescedEvents ? event.getCoalescedEvents() : [];
        if (raw.length === 0) raw = [event];
        for (var e of raw)
            touch_drag_to(canvas_mouse_coords(e, onscreen_canvas));
    }

    var touch_release = function(event) {
        if (!touches.has(event.pointerId))
            return;
        event.preventDefault();
        touches.delete(event.pointerId);
        touch_recent = performance.now();
        if (touches.size < 2 && gesture !== null) {
            gesture = null;
            gesture_finished();
        }
        if (event.pointerId === touch_pointer)
            touch_drag_end(canvas_mouse_coords(event, onscreen_canvas));
    }
    onscreen_canvas.onpointerup = touch_release;
    // A cancelled contact (the browser stealing the gesture, the
    // finger leaving the screen edge) still has to end the drag, or
    // the puzzle would be left thinking the button was held down.
    onscreen_canvas.onpointercancel = touch_release;

    /*
     * A browser follows a touch it decides was a tap with a
     * synthesised mouse click, at the point the finger went down, so
     * that pages written for a mouse still work. We've already handled
     * the gesture ourselves through the pointer events above, so those
     * events are a duplicate: the synthesised press landed back on the
     * square where the finger started, and since a left click in
     * Filling clears the selection before selecting a square, a
     * two-square swipe ended up with only its first square selected.
     * (A longer swipe escapes because the browser classifies it as a
     * drag and synthesises nothing.)
     *
     * Cancelling the touch events' default action is what tells a
     * browser not to generate them.
     */
    var suppress_default = function(event) { event.preventDefault(); };
    onscreen_canvas.addEventListener("touchstart", suppress_default,
                                     {passive: false});
    onscreen_canvas.addEventListener("touchend", suppress_default,
                                     {passive: false});

    /*
     * Not every browser honours that, so also ignore mouse events
     * that we can see came from a touch, or that arrive while a finger
     * is down or immediately after one lifted.
     */
    var mouse_from_touch = function(event) {
        if (touches.size > 0 || performance.now() - touch_recent < 500)
            return true;
        return event.sourceCapabilities != null &&
            event.sourceCapabilities.firesTouchEvents;
    };

    onscreen_canvas.onmousedown = function(event) {
        if (event.button >= 3 || mouse_from_touch(event))
            return;

        var xy = canvas_mouse_coords(event, onscreen_canvas);
        var logbutton = event.button;
        if (event.shiftKey)
            logbutton = 1;   // Shift-click overrides to middle button
        else if (event.ctrlKey)
            logbutton = 2;   // Ctrl-click overrides to right button

        if (mousedown(xy.x, xy.y, logbutton))
            event.preventDefault();
        button_phys2log[event.button] = logbutton;

        set_capture(onscreen_canvas, event);
    };
    var mousemove = Module.cwrap('mousemove', 'boolean',
                                 ['number', 'number', 'number']);
    onscreen_canvas.onmousemove = function(event) {
        var down = buttons_down();
        if (down && !mouse_from_touch(event)) {
            var xy = canvas_mouse_coords(event, onscreen_canvas);
            if (mousemove(xy.x, xy.y, down))
                event.preventDefault();
        }
    };
    var mouseup = Module.cwrap('mouseup', 'boolean',
                               ['number', 'number', 'number']);
    onscreen_canvas.onmouseup = function(event) {
        if (event.button >= 3 || mouse_from_touch(event))
            return;

        if (button_phys2log[event.button] !== null) {
            var xy = canvas_mouse_coords(event, onscreen_canvas);
            if (mouseup(xy.x, xy.y, button_phys2log[event.button]))
                event.preventDefault();
            button_phys2log[event.button] = null;
        }
    };

    // Set up keyboard handlers. We call event.preventDefault()
    // in the keydown handler if it looks like we might have
    // done something with the key.  This means that users
    // of this puzzle collection in other media
    // can indulge their instinct to press ^R for redo, for example,
    // without accidentally reloading the page.
    var key = Module.cwrap('key', 'boolean', ['number', 'string', 'string',
                                              'number', 'number', 'number']);
    var arrows = ["ArrowUp", "ArrowRight", "ArrowDown", "ArrowLeft"];
    onscreen_canvas.onkeydown = function(event) {
        var name = event.key, arrow = arrows.indexOf(name);
        if (arrow >= 0)
            name = arrows[(arrow - board_turn + 4) % 4];
        if (key(event.keyCode, name, event.char, event.location,
                event.shiftKey ? 1 : 0, event.ctrlKey ? 1 : 0))
            event.preventDefault();
    };

    // command() is a C function called to pass back events which
    // don't fall into other categories like mouse and key events.
    // Mostly those are button presses, but there's also one for the
    // game-type dropdown having been changed.
    command = Module.cwrap('command', 'void', ['number']);

    // keypad_key() delivers a press of one of the on-screen keypad
    // buttons, which the puzzle sees exactly as if it had been typed.
    keypad_key = Module.cwrap('keypad_key', 'void', ['number']);

    // Entry points for playing a puzzle prepared in the background.
    get_params_string = Module.cwrap('get_params_string', 'number', []);
    use_prepared_game = Module.cwrap('use_prepared_game', 'boolean',
                                     ['string', 'boolean']);
    free_text_format_fn = Module.cwrap('free_text_format', 'void',
                                       ['number']);

    if (menuform !== null) {
        daily_status_element = document.createElement("span");
        daily_status_element.id = "daily-status";
        daily_status_element.hidden = true;
    }


    /*
     * On a small screen the menu bar eats space the puzzle could be
     * using, and most of what's on it is wanted rarely: a size, a
     * restart, a save. So collapse it behind one button, leaving only
     * undo and redo out where they can be reached mid-puzzle.
     */
    if (touch_layout && menuform !== null) {
        var bar = document.createElement("div");
        bar.id = "menubar";

        var menu_button = document.createElement("button");
        menu_button.type = "button";
        menu_button.id = "menubutton";
        menu_button.setAttribute("aria-label", "Menu");
        menu_button.setAttribute("aria-expanded", "false");
        menu_button.textContent = "\u2630";           /* three lines */

        var quick = document.createElement("div");
        quick.id = "quickactions";

        var close_menu = function() {
            document.body.classList.remove("menu-open");
            menu_button.setAttribute("aria-expanded", "false");
        };
        menu_button.onclick = function(event) {
            event.stopPropagation();
            var open = !document.body.classList.contains("menu-open");
            document.body.classList.toggle("menu-open", open);
            menu_button.setAttribute("aria-expanded", open ? "true" : "false");
        };
        /* Anything chosen from the menu, or a tap outside it, closes it. */
        menuform.addEventListener("click", function(event) {
            if (event.target.closest("button, label")) close_menu();
        });
        document.addEventListener("click", function(event) {
            if (document.body.classList.contains("menu-open") &&
                !menuform.contains(event.target) && event.target !== menu_button)
                close_menu();
        });

        bar.appendChild(menu_button);
        bar.appendChild(daily_status_element);
        bar.appendChild(quick);
        menuform.parentNode.insertBefore(bar, menuform);

        /*
         * Undo and redo move up into the bar. They're the same buttons,
         * so they keep working and keep being greyed out in step with
         * the game; only their labels shrink to fit.
         */
        for (var pair of [[undo_button, "Undo", "\u21B6"],
                          [redo_button, "Redo", "\u21B7"]]) {
            if (pair[0] === null) continue;
            pair[0].classList.add("quick-action");
            pair[0].setAttribute("aria-label", pair[1]);
            pair[0].textContent = pair[2];
            quick.appendChild(pair[0]);
        }
    } else if (menuform !== null && daily_status_element !== null) {
        menuform.parentNode.insertBefore(daily_status_element, menuform.nextSibling);
    }
    // Event handlers for buttons and things, which call command().
    if (specific_button) specific_button.onclick = function(event) {
        if (dlg_dimmer === null) {
            end_daily_attempt();
            dialog_generates = true;
            command(0);
        }
    };
    if (random_button) random_button.onclick = function(event) {
        if (dlg_dimmer === null) {
            end_daily_attempt();
            dialog_generates = true;
            command(1);
        }
    };
    gametypelist.addEventListener("change", end_daily_attempt);
    if (new_button) new_button.onclick = function(event) {
        if (dlg_dimmer !== null) return;
        end_daily_attempt();
        if (start_prepared_game()) return;
        while_busy("Generating puzzle...", function() {
            command(5);
            prepare_next_game();
        });
    };
    if (daily_button) daily_button.onclick = function(event) {
        if (dlg_dimmer === null) start_daily_challenge();
    };
    if (leaderboard_button) leaderboard_button.onclick = function(event) {
        host_message("show-leaderboard");
        if (!(window.ReactNativeWebView && window.ReactNativeWebView.postMessage) &&
            dlg_dimmer === null) {
            dialog_init("Daily leaderboard");
            dlg_form.appendChild(document.createTextNode(
                "Platform leaderboards require the native iOS or Android app."));
            dlg_form.appendChild(document.createElement("br"));
            dialog_launch(function() {
                dialog_cleanup();
            });
        }
    };
    if (restart_button) restart_button.onclick = function(event) {
        if (dlg_dimmer !== null) return;
        if (daily_attempt !== null) {
            start_daily_challenge();
            return;
        }
        command(6);
    };
    if (undo_button) undo_button.onclick = function(event) {
        if (dlg_dimmer === null)
            command(7);
    };
    if (redo_button) redo_button.onclick = function(event) {
        if (dlg_dimmer === null)
            command(8);
    };
    if (hint_button) hint_button.onclick = function(event) {
        if (dlg_dimmer !== null) return;
        if (key(72, "h", "h", 0, 0, 0))
            onscreen_canvas.focus();
    };
    if (solve_button) solve_button.onclick = function(event) {
        if (dlg_dimmer !== null) return;
        command(9);
    };
    if (prefs_button) prefs_button.onclick = function(event) {
        if (dlg_dimmer === null) {
            dialog_generates = false;
            command(10);
        }
    };

    if (help_button) help_button.onclick = function(event) {
        show_text_dialog("How to play", document.getElementById("instructions"));
    };
    if (licence_button) licence_button.onclick = function(event) {
        show_text_dialog("Licence", document.getElementById("licencetext"));
    };

    // 'number' is used for C pointers
    get_save_file = Module.cwrap('get_save_file', 'number', []);
    free_save_file = Module.cwrap('free_save_file', 'void', ['number']);
    var load_game = Module.cwrap('load_game', 'void', []);

    if (save_button) save_button.onclick = function(event) {
        if (dlg_dimmer === null) {
            var savefile_text = save_file_text();
            dialog_init("Download saved-game file");
            dlg_form.appendChild(document.createTextNode(
                "Click to download the "));
            var a = document.createElement("a");
            a.download = "puzzle.sav";
            a.href = "data:application/octet-stream," +
                encodeURIComponent(savefile_text);
            a.appendChild(document.createTextNode("saved-game file"));
            dlg_form.appendChild(a);
            dlg_form.appendChild(document.createTextNode("."));
            dlg_form.appendChild(document.createElement("br"));
            dialog_launch(function(event) {
                dialog_cleanup();
            });
        }
    };

    if (load_button) load_button.onclick = function(event) {
        if (dlg_dimmer === null) {
            var input = document.createElement("input");
            input.type = "file";
            input.multiple = false;
            input.addEventListener("change", function(event) {
                if (input.files.length == 1) {
                    var file = input.files.item(0);
                    var reader = new FileReader();
                    reader.addEventListener("load", function() {
                        end_daily_attempt();
                        read_save_file(new Uint8Array(reader.result), load_game);
                    });
                    reader.addEventListener("error", function() {
                        alert("An error occured while loading the file");
                    });
                    reader.readAsArrayBuffer(file);
                }
            });
            input.click();
            onscreen_canvas.focus();
        }
    };

    // Find the next or previous item in a menu, or null if there
    // isn't one.  Skip list items that don't have a child (i.e.
    // separators) or whose child is disabled.
    function isuseful(item) {
        return item.querySelector(":scope > :not(:disabled)");
    }
    function nextmenuitem(item) {
        do item = item.nextElementSibling;
        while (item !== null && !isuseful(item));
        return item;
    }
    function prevmenuitem(item) {
        do item = item.previousElementSibling;
        while (item !== null && !isuseful(item));
        return item;
    }
    function firstmenuitem(menu) {
        var item = menu && menu.firstElementChild;
        while (item !== null && !isuseful(item))
            item = item.nextElementSibling;
        return item;
    }
    function lastmenuitem(menu) {
        var item = menu && menu.lastElementChild;
        while (item !== null && !isuseful(item))
            item = item.previousElementSibling;
        return item;
    }
    // Keyboard handlers for the menus.
    function menukey(event) {
        var target = event.target;
        var key = event.key;
        var thisitem = target.closest("li");
        var thismenu = thisitem.closest("ul");
        var targetitem = null;
        var parentitem;
        var parentitem_up = null;
        var parentitem_sideways = null;
        var submenu;
        function ishorizontal(menu) {
            // Which direction does this menu go in?
            var cs = window.getComputedStyle(menu);
            return cs.display == "flex" && cs.flexDirection == "row";
        }
        if (dlg_dimmer !== null)
            return;
        if (["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"]
            .includes(key)) {
            var shortcutitem = thismenu.querySelectorAll(
                ":scope > li:not([role='separator']")[(Number(key) + 9) % 10];
            if (shortcutitem) {
                target = shortcutitem.firstElementChild;
                target.focus();
                thisitem = target.closest("li");
                key = "Enter";
            }
        }
        if (!["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Enter",
              "Escape", "Backspace", "SoftRight", "F10"]
            .includes(key))
            return;
        if (ishorizontal(thismenu)) {
            // Top-level menu bar.
            if (key == "ArrowLeft")
                targetitem = prevmenuitem(thisitem) || lastmenuitem(thismenu);
            else if (key == "ArrowRight")
                targetitem = nextmenuitem(thisitem) || firstmenuitem(thismenu);
            else if (key == "ArrowUp")
                targetitem = lastmenuitem(thisitem.querySelector("ul"));
            else if (key == "ArrowDown" || key == "Enter")
                targetitem = firstmenuitem(thisitem.querySelector("ul"));
        } else {
            // Ordinary vertical menu.
            parentitem = thismenu.closest("li");
            if (parentitem) {
                if (ishorizontal(parentitem.closest("ul")))
                    parentitem_up = parentitem;
                else
                    parentitem_sideways = parentitem;
            }
            if (key == "ArrowUp")
                targetitem = prevmenuitem(thisitem) || parentitem_up ||
                    lastmenuitem(thismenu);
            else if (key == "ArrowDown")
                targetitem = nextmenuitem(thisitem) || parentitem_up ||
                    firstmenuitem(thismenu);
            else if (key == "ArrowRight")
                targetitem = thisitem.querySelector("li") ||
                    (parentitem_up && nextmenuitem(parentitem_up));
            else if (key == "Enter")
                targetitem = thisitem.querySelector("li");
            else if (key == "ArrowLeft")
                targetitem = parentitem_sideways ||
                    (parentitem_up && prevmenuitem(parentitem_up));
            else if (key == "Backspace")
                targetitem = parentitem;
        }
        if (targetitem)
            targetitem.firstElementChild.focus();
        else if (key == "Enter")
            target.click();
        else if (key == "Escape" || key == "SoftRight" ||
                 key == "F10" || key == "Backspace")
            // Leave the menu entirely.
            onscreen_canvas.focus();
        // Prevent default even if we didn't do anything, as long as this
        // was an interesting key.
        event.preventDefault();
        event.stopPropagation();
    }
    menuform.addEventListener("keydown", menukey);

    // Open documentation links within the application in KaiOS.
    for (var elem of document.querySelectorAll("#gamemenu a[href]")) {
        elem.addEventListener("click", function(event) {
            window.open(event.target.href);
            event.preventDefault();
        });
    }

    // In IE, the canvas doesn't automatically gain focus on a mouse
    // click, so make sure it does
    onscreen_canvas.addEventListener("mousedown", function(event) {
        onscreen_canvas.focus();
    });

    // In our dialog boxes, Return and Escape should be like pressing
    // OK and Cancel respectively
    document.addEventListener("keydown", function(event) {

        if (dlg_dimmer === null) return;
        var enter = event.key === "Enter" || event.keyCode == 13;
        if (!enter && event.key !== "Escape" && event.keyCode != 27) return;

        if (dlg_return_funcs === null) {
            dialog_cleanup();
        } else if (enter) {
            for (var i in dlg_return_funcs)
                dlg_return_funcs[i]();
            command(3);
        } else {
            command(4);
        }
        event.preventDefault();
        event.stopPropagation();
    }, true);

    // Arrange that the softkey labels are clickable.  This logically
    // belongs as a click handler, but by the time the click event
    // fires, the input focus is in the wrong place.
    function button_to_key(key) {
        return function(mevent) {
            mevent.stopPropagation();
            mevent.preventDefault();
            var kevent = new KeyboardEvent("keydown", {
                key: key, view: window, bubbles: true});
            document.activeElement.dispatchEvent(kevent);
        };
    }
    for (var elem of document.querySelectorAll(".lsk"))
        elem.addEventListener("mousedown", button_to_key("SoftLeft"));
    for (var elem of document.querySelectorAll(".csk"))
        elem.addEventListener("mousedown", button_to_key("Enter"));
    for (var elem of document.querySelectorAll(".rsk"))
        elem.addEventListener("mousedown", button_to_key("SoftRight"));

    document.addEventListener("keydown", function(event) {
        // Key to open the menu on KaiOS.
        if ((event.key == "SoftRight" || event.key == "F10") &&
            !menuform.contains(document.activeElement)) {
            menuform.querySelector("li div, li button").focus();
            event.preventDefault();
            event.stopPropagation();
        }
    });

    // Handle "copy" actions.  Browsers don't reliably target the
    // "copy" event at the canvas when it's focused.  Firefox 102
    // targets the containing <div> while Chromium 114 targets the
    // <body>.  So we catch the event at the document level and work
    // out if it's relevant ourselves.
    var get_text_format = Module.cwrap('get_text_format', 'number', []);
    var free_text_format = Module.cwrap('free_text_format', 'void', ['number']);
    document.addEventListener("copy", function(event) {
        // Make sure the target is an ancestor of the canvas.  And if
        // there's a selection assume the user wants to copy that and
        // not the puzzle.
        if (event.target.contains(onscreen_canvas) &&
            window.getSelection().isCollapsed) {
            var ptr = get_text_format();
            event.clipboardData.setData('text/plain', UTF8ToString(ptr));
            event.preventDefault();
            free_text_format(ptr);
        }
    });

    // Event handler to fake :focus-within on browsers too old for
    // it (like KaiOS 2.5).  Browsers without :focus-within are also
    // too old for focusin/out events, so we have to use focus events
    // which don't bubble but can be captured.
    //
    // A button losing focus because it was disabled doesn't generate
    // a blur event, so we do this entirely in the focus handler.
    document.documentElement.addEventListener("focus", function(event) {
        for (var elem = event.target; elem; elem = elem.parentElement)
            elem.classList.add("focus-within");
        for (elem of
             Array.from(document.getElementsByClassName("focus-within")))
            if (!elem.contains(event.target))
                elem.classList.remove("focus-within");
    }, true);

    // Set up the function pointers we haven't already grabbed. 
    dlg_return_sval = Module.cwrap('dlg_return_sval', 'void',
                                   ['number','string']);
    dlg_return_ival = Module.cwrap('dlg_return_ival', 'void',
                                   ['number','number']);
    timer_callback = Module.cwrap('timer_callback', 'void', ['number']);
    prefs_load_callback = Module.cwrap('prefs_load_callback', 'void',
                                       ['number','number']);

    if (resizable_div !== null) {
        var resize_handle = document.getElementById("resizehandle");
        var resize_xbase = null, resize_ybase = null, restore_pending = false;
        var resize_xoffset = null, resize_yoffset = null;
        var restore_puzzle_size = Module.cwrap('restore_puzzle_size',
                                               'void', []);
        resize_handle.oncontextmenu = function(event) { return false; }
        resize_handle.onpointerdown = function(event) {
            resize_handle.setPointerCapture(event.pointerId);
        }
        resize_handle.onmousedown = function(event) {
            if (event.button == 0) {
                var xy = element_coords(onscreen_canvas);
                resize_xbase = xy.x + onscreen_canvas.offsetWidth / 2;
                resize_ybase = xy.y;
                resize_xoffset =
                    xy.x + onscreen_canvas.offsetWidth - event.pageX;
                resize_yoffset =
                    xy.y + onscreen_canvas.offsetHeight - event.pageY;
            } else {
                restore_pending = true;
            }
            set_capture(resize_handle, event);
            event.preventDefault();
        };
        window.addEventListener("mousemove", function(event) {
            if (resize_xbase !== null && resize_ybase !== null) {
                var dpr = window.devicePixelRatio || 1;
                resize_puzzle(
                    (event.pageX + resize_xoffset - resize_xbase) * dpr * 2,
                    (event.pageY + resize_yoffset - resize_ybase) * dpr);
                event.preventDefault();
                // Chrome insists on selecting text during a resize drag
                // no matter what I do
                if (window.getSelection)
                    window.getSelection().removeAllRanges();
                else
                    document.selection.empty();        }
        });
        window.addEventListener("mouseup", function(event) {
            if (resize_xbase !== null && resize_ybase !== null) {
                resize_xbase = null;
                resize_ybase = null;
                onscreen_canvas.focus(); // return focus to the puzzle
                event.preventDefault();
            } else if (restore_pending) {
                // If you have the puzzle at larger than normal size and
                // then right-click to restore, I haven't found any way to
                // stop Chrome and IE popping up a context menu on the
                // revealed piece of document when you release the button
                // except by putting the actual restore into a setTimeout.
                // Gah.
                setTimeout(function() {
                    restore_pending = false;
                    restore_puzzle_size();
                    onscreen_canvas.focus();
                }, 20);
                event.preventDefault();
            }
        });
    }


    /*
     * If the puzzle is sized to fit the page, detect changes of size
     * of the containing element. We use a ResizeObserver where there
     * is one, but KaiOS 2.5 has no ResizeObserver, so we also watch
     * events that might indicate that the div has changed size.
     */
    if (containing_div !== null) {
        var last_w = null, last_h = null;
        var resize_handler = function(event) {
            /*
             * Ignore notifications that leave us the same amount of
             * space, both to avoid pointless relayouts and so that
             * the canvas resize we do in response can't set off
             * another notification.
             */
            var turned = update_board_turn();
            if (!turned && containing_div.clientWidth === last_w &&
                containing_div.clientHeight === last_h)
                return;
            if (turned)
                user_sized = false;
            last_w = containing_div.clientWidth;
            last_h = containing_div.clientHeight;
            // If the user has zoomed the puzzle, leave their size
            // alone; they can pinch back to fit to get this back.
            if (user_sized)
                return;
            rescale_puzzle();
        }
        window.addEventListener("resize", resize_handler);
        window.addEventListener("orientationchange", resize_handler);
        // Also catch the point when the document finishes loading,
        // since sometimes we seem to get the div's size too early.
        window.addEventListener("load", resize_handler);
        if (window.ResizeObserver !== undefined)
            /*
             * Where it's available, watching the div itself is much
             * better: it catches changes with no corresponding window
             * event, such as a mobile browser hiding its toolbar (and
             * so changing what 100dvh means), or the layout simply
             * not having settled when we first measured.
             */
            new ResizeObserver(resize_handler).observe(containing_div);
    }

}

function post_init() {
    /*
     * Arrange to detect changes of device pixel ratio.  Adapted from
     * <https://developer.mozilla.org/en-US/docs/Web/API/Window/
     * devicePixelRatio> (CC0) to work on older browsers.
     */
    var rescale_puzzle = Module.cwrap('rescale_puzzle', 'void', []);
    var mql = null;
    var update_pixel_ratio = function() {
        var dpr = window.devicePixelRatio;
        if (mql !== null)
            mql.removeListener(update_pixel_ratio);
        mql = window.matchMedia(`(resolution: ${dpr}dppx)`);
        mql.addListener(update_pixel_ratio);
        rescale_puzzle();
    }

    // Reveal the puzzle first: if we haven't crashed for one reason
    // or another during setup, it's safe to hide the 'sorry, no
    // puzzle here' div and show the div containing the actual puzzle.
    //
    // This has to happen before the sizing below, because a puzzle
    // sized to fit its container can't be laid out until that
    // container is displayed and therefore has a size to measure.
    var apology = document.getElementById("apology");
    if (apology !== null) apology.style.display = "none";
    document.getElementById("puzzle").style.display = "";

    update_pixel_ratio();

    // Default to giving keyboard focus to the puzzle.
    onscreen_canvas.focus();

    /*
     * Now that a puzzle is on screen, get the next one under way. Do it
     * from an idle callback where there is one, so that starting the
     * worker doesn't compete with the first frames.
     */
    if (window.requestIdleCallback)
        window.requestIdleCallback(prepare_next_game, {timeout: 2000});
    else
        setTimeout(prepare_next_game, 500);
}
