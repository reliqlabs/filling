#!/usr/bin/perl

use strict;
use warnings;

my $jspath = "";
while ($ARGV[0] =~ /^-/) {
    my $opt = shift @ARGV;
    last if $opt eq "--";
    if ($opt =~ /^--jspath=(.+)$/) {
        $jspath = $1;
    } else {
        die "jspage.pl: unrecognised option '$opt'\n";
    }
}

open my $footerfile, "<", shift @ARGV or die "footer: open: $!\n";
my $footer = "";
$footer .= $_ while <$footerfile>;
close $footerfile;

for my $arg (@ARGV) {
    $arg =~ /(.*\/)?([^\/]+)\.html$/ or die;
    my $filename = $2;
    open my $gamefile, "<", $arg or die "$arg: open: $!\n";
    my $unfinished = 0;
    my $docname = $filename;
    chomp(my $puzzlename = <$gamefile>);
    while ($puzzlename =~ s/^([^:=]+)(=([^:]+))?://) {
        if ($1 eq "unfinished") {
            $unfinished = 1;
        } elsif ($1 eq "docname") {
            $docname = $3;
        } else {
            die "$arg: unknown keyword '$1'\n";
        }
    }
    my $instructions = "";
    $instructions .= $_ while <$gamefile>;
    close $gamefile;

    open my $outpage, ">", "${filename}.html";

    my $unfinishedtitlefragment = $unfinished ? "an unfinished puzzle " : "";
    my $unfinishedheading = $unfinished ? "<h2 align=center>an unfinished puzzle</h2>\n" : "";
    my $unfinishedpara;
    my $links;
    if ($unfinished) {
        $unfinishedpara = <<EOF;
<p>
You have found your way to a page containing an <em>unfinished</em>
puzzle in my collection, not linked from the <a href="../">main
puzzles page</a>. Don't be surprised if things are hard to understand
or don't work as you expect.
EOF
        $links = <<EOF;
<p align="center">
<a href="../">Back to main puzzles page</a> (which does not link to this)
EOF
    } else {
        $unfinishedpara = "";
        $links = <<EOF;
<p align="center">
<a href="../doc/${docname}.html#${docname}">Full instructions</a>
|
<a href="../">Back to main puzzles page</a>
EOF
    }

    print $outpage <<EOF;
<!DOCTYPE html>
<html>
<head>
<meta http-equiv="Content-Type" content="text/html; charset=ASCII" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>${puzzlename}, ${unfinishedtitlefragment}from Simon Tatham's Portable Puzzle Collection</title>
<script defer type="text/javascript" src="${jspath}${filename}.js"></script>
<style>
/* Colours and shapes used by the touch layout, kept in one place. */
:root {
    --ink: #1c1c1e;
    --ink-faint: rgba(60, 60, 67, 0.4);
    --bg: #f2f2f7;
    --card: #ffffff;
    --bar: rgba(255, 255, 255, 0.92);
    --line: rgba(60, 60, 67, 0.18);
    --pressed: rgba(60, 60, 67, 0.12);
    --key: #ffffff;
    --key-pressed: #e4e4e9;
}

body {
    /* Whatever the platform's own interface font is. */
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto,
                 "Helvetica Neue", Arial, sans-serif;
}

/* Top-level form for the game menu */
#gamemenu {
    margin-top: 0;
    margin-bottom: 0.375em;
    /* Add a little mild text formatting */
    font-weight: bold;
    font-size: 0.8em;
    text-align: center
}

main {
    text-align: center;
}

/* Inside that form, the main menu bar and every submenu inside it is a <ul> */
#gamemenu ul {
    list-style: none;  /* get rid of the normal unordered-list bullets */
    /* make top-level menu bar items appear side by side */
    display: flex;
    flex-wrap: wrap;
    justify-content: center;
    margin: 0;
    /* Compensate for the negative margins on menu items by adding a
     * little bit of padding so that the borders of the items don't protrude
     * beyond the menu. */
    padding: 0.5px;
}

/* Individual menu items are <li> elements within such a <ul> */
#gamemenu li {
    /* Suppress the text-selection I-beam pointer */
    cursor: default;
    /* Surround each menu item with a border. */
    border: 1px solid rgb(180,180,180);
    /* Arrange that the borders of each item overlap the ones next to it. */
    margin: -0.5px;
    /* Set position:relative, so that if this item has a submenu it can
     * position itself relative to the parent item. */
    position: relative;
}

#gamemenu li[role=separator] {
    width: 1.5em;
    border: 0;
}

/* The interactive contents of menu items are their child elements. */
#gamemenu li > * {
    /* Line height and padding appropriate to top-level menu items */
    padding: 0.2em 0.75em;
    margin: 0;
    display: block;
}

#gamemenu :disabled {
    /* Grey out disabled buttons */
    color: rgba(0,0,0,0.5);
}

#gamemenu li > :hover:not(:disabled),
#gamemenu li > .focus-within {
    /* When the mouse is over a menu item, highlight it */
    background: rgba(0,0,0,0.3);
}

\@media (max-width:18em) {
    /* Suppress some words in top-level menu items when viewport
     * is very small */
    .verbiage {
        display: none;
    }
}

#gamemenu ul ul {
    /* Second-level menus and below are not displayed by default */
    display: none;
    /* When they are displayed, they are positioned immediately below
     * their parent <li>, and with the left edge aligning */
    position: absolute;
    top: 100%;
    left: 0;
    /* Switch to vertical stacking for drop-down submenus */
    flex-direction: column;
    /* We must specify an explicit background colour for submenus, because
     * they must be opaque (don't want other page contents showing through
     * them). */
    background: white;
    /* And make sure they appear in front. */
    z-index: 50;
}

#gamemenu ul ul.left {
    /* A second-level menu with class "left" aligns its right edge with
     * its parent, rather than its left edge */
    left: inherit; right: 0;
}

/* Menu items in second-level menus and below */
#gamemenu li li {
    /* Inhibit wrapping, so the submenu will expand its width as needed. */
    white-space: nowrap;
    /* Override the text-align:center from above */
    text-align: left;
}

#gamemenu ul ul ul {
    /* Third-level submenus are drawn to the side of their parent menu
     * item, not below it */
    top: 0; left: 100%;
}

#gamemenu ul ul ul.left {
    /* A submenu with class "left" goes to the left of its parent,
     * not the right */
    left: inherit; right: 100%;
}

#gamemenu :hover > ul,
#gamemenu .focus-within > ul {
    /* Last but by no means least, the all-important line that makes
     * submenus be displayed! Any <ul> whose parent <li> is being
     * hovered over gets display:flex overriding the display:none
     * from above. */
    display: flex;
}

#gamemenu button {
    /* Menu items that trigger an action.  We put some effort into
     * removing the default button styling. */
    -moz-appearance: none;
    -webkit-appearance: none;
    appearance: none;
    font: inherit;
    color: inherit;
    background: initial;
    border: initial;
    text-align: inherit;
    width: 100%;
}

#gamemenu .tick {
    /* The tick at the start of a menu item, or its unselected equivalent.
     * This is represented by an <input type="radio">, so we put some
     * effort into overriding the default style. */
    -moz-appearance: none;
    -webkit-appearance: none;
    appearance: none;
    margin: initial;
    font: inherit;
}

#gamemenu .tick::before {
    content: "\\2713";
}

#gamemenu .tick:not(:checked) {
    /* Tick for an unselected menu entry. */
    color: transparent;
}

#gamemenu li > div:after {
    /* Downward arrow for submenu headings at the top level. */
    content: url("data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='10'%20height='10'%3E%3Cpolygon%20points='0,5,10,5,5,10'/%3E%3C/svg%3E");
    margin-left: 0.5em;
}

#gamemenu li li > div:after {
    /* Rightward arrow marker for submenus on lower-level menus. */
    content: url("data:image/svg+xml,%3Csvg%20xmlns='http://www.w3.org/2000/svg'%20width='10'%20height='10'%3E%3Cpolygon%20points='0,0,10,5,0,10'/%3E%3C/svg%3E");
    float: right;
}


#statusbar {
    overflow: hidden;
    text-align: left;
    white-space: nowrap;
    text-overflow: ellipsis;
    background: #d8d8d8;
    border-left: 2px solid #c8c8c8;
    border-top: 2px solid #c8c8c8;
    border-right: 2px solid #e8e8e8;
    border-bottom: 2px solid #e8e8e8;
    height: 1.2em;
}

#dlgdimmer {
    width: 100%;
    height: 100%;
    background: #000000;
    position: fixed;
    opacity: 0.3;
    left: 0;
    top: 0;
    z-index: 99;
}

#dlgform {
    width: 66.6667vw;
    opacity: 1;
    background: #ffffff;
    color: #000000;
    position: absolute;
    border: 2px solid black;
    padding: 20px;
    top: 10vh;
    left: 16.6667vw;
    z-index: 100;
}

#dlgform h2 {
    margin-top: 0px;
}

#dlgform .dlgtext {
    text-align: left;
    font-size: 16px;
    /* Leaves room for the OK button on a phone held sideways. */
    max-height: calc(80vh - 7em);
    overflow: auto;
    -webkit-overflow-scrolling: touch;
}

#dlgform .dlgtext pre {
    white-space: pre-wrap;
    overflow-wrap: anywhere;
    font-family: inherit;
    font-size: 13px;
}

#resizehandle {
    position: absolute;
    z-index: 1;
    bottom: 0;
    right: 0;
    cursor: se-resize;
}

#resizable {
    position: relative;
    margin: 0 auto;
}

#puzzlecanvas {
    display: block;
    width: 100%;
    /* This sets the font that will be used in the puzzle. */
    font-family: sans-serif;
    /* Take over touch gestures on the puzzle itself. Without this the
     * browser treats a finger drag as a scroll and a double tap as a
     * zoom, so puzzles that use dragging never see the drag. */
    touch-action: none;
}

/* The on-screen keypad. Hidden until the puzzle asks for keys, and
 * then only shown where there's likely to be no physical keyboard. */
#keypad {
    /* Five keys to a row, so ten keys make two even rows rather than
     * one row of six and a stub of four. */
    display: none;
    grid-template-columns: repeat(5, minmax(0, 1fr));
    justify-content: center;
    gap: 0.25em;
    max-width: 22em;
    margin: 0.5em auto 0;
}

.keypad-key {
    font: inherit;
    font-size: 1.25rem;
    /* Big enough to hit with a fingertip. */
    min-width: 2.4em;
    min-height: 2.4em;
    background: #f0f0f0;
    border: 1px solid rgb(150,150,150);
    border-radius: 0.25em;
    /* Suppress the double-tap-to-zoom delay on taps. */
    touch-action: manipulation;
}

.keypad-key:active {
    background: rgb(180,180,180);
}

\@media (pointer: coarse), (max-width: 45em) {
    #keypad.populated { display: grid; }
}

/* Layout for phones and other small or touch-first screens. The
 * puzzle is sized to fit the space rather than being resized by
 * dragging a corner handle, which no finger can do. */
body.touch-layout h1 { font-size: 1.2em; margin: 0.25em 0; }
body.touch-layout h2, body.touch-layout #resizehandle { display: none; }

body.touch-layout #puzzle {
    display: flex;
    flex-direction: column;
    /* Dynamic viewport units, so that a browser which shows and hides
     * its own toolbars while scrolling doesn't clip the puzzle. */
    height: 100dvh;
}

body.touch-layout #resizable {
    display: flex;
    flex-direction: column;
    flex: 1 1 auto;
    min-height: 0;
    width: 100%;
}

body.touch-layout #puzzlecanvascontain {
    display: flex;
    flex: 1 1 auto;
    /* A grid too big to be legible at screen size is laid out larger
     * than this box and panned, so the box has to scroll. 'safe'
     * centring keeps a too-large puzzle from having its top left
     * corner pushed out of reach. */
    overflow: auto;
    align-items: safe center;
    justify-content: safe center;
    overscroll-behavior: contain;
    /* Let the flex item shrink below the canvas's intrinsic size. */
    min-height: 0;
    min-width: 0;
}

body.touch-layout #puzzlecanvas {
    /* Sized in JS, either to fit the container or to whatever the
     * user has zoomed to, so don't let CSS shrink it: that would undo
     * the minimum tile size and hand back the unreadable grid. */
    width: auto;
    max-width: none;
    max-height: none;
    flex: 0 0 auto;
}

/* One slim bar: a menu button, and the two actions wanted mid-puzzle. */
body.touch-layout #menubar {
    flex: 0 0 auto;
    display: flex;
    align-items: center;
    justify-content: space-between;
    gap: 0.5em;
    padding: 0.125em 0.375em;
    border-bottom: 1px solid var(--line);
    background: var(--bar);
}

body.touch-layout #menubutton {
    font: inherit;
    font-size: 1.2rem;
    line-height: 1;
    width: 2.3em;
    height: 2.3em;
    color: var(--ink);
    background: transparent;
    border: 0;
    border-radius: 0.6em;
    touch-action: manipulation;
}

#daily-status {
    display: block;
    margin: 0.25em 0;
    font-size: 0.85rem;
    font-variant-numeric: tabular-nums;
    text-align: center;
}

body.touch-layout #daily-status {
    flex: 1 1 auto;
    min-width: 0;
    margin: 0;
    overflow: hidden;
    font-size: 0.8rem;
    font-variant-numeric: tabular-nums;
    text-align: center;
    text-overflow: ellipsis;
    white-space: nowrap;
}

#daily-status[hidden],
body.touch-layout #daily-status[hidden] { display: none; }
body.touch-layout #menubutton:active,
body.touch-layout .quick-action:active {
    background: var(--pressed);
}

body.touch-layout #quickactions {
    display: flex;
    gap: 0.375em;
}

body.touch-layout .quick-action {
    font: inherit;
    font-size: 1.2rem;
    line-height: 1;
    width: 2.3em;
    height: 2.3em;
    color: var(--ink);
    background: transparent;
    border: 0;
    border-radius: 0.6em;
    touch-action: manipulation;
}

body.touch-layout .quick-action:disabled { color: var(--ink-faint); }

/* The rest of the menu is a card that drops out of that bar. */
body.touch-layout #gamemenu {
    display: none;
    position: absolute;
    z-index: 60;
    left: 0.5em;
    top: 3.25em;
    max-height: 70dvh;
    overflow: auto;
    margin: 0;
    padding: 0.375em;
    font-size: 1rem;
    font-weight: normal;
    text-align: left;
    background: var(--card);
    border: 1px solid var(--line);
    border-radius: 0.85em;
    box-shadow: 0 0.75em 2em rgba(0, 0, 0, 0.18);
}

body.touch-layout.menu-open #gamemenu { display: block; }

body.touch-layout #gamemenu ul {
    display: block;
    padding: 0;
}

body.touch-layout #gamemenu li {
    display: block;
    border: 0;
    margin: 0;
    position: static;
}

body.touch-layout #gamemenu li[role=separator] {
    width: auto;
    height: 1px;
    margin: 0.375em 0.25em;
    background: var(--line);
}

body.touch-layout #gamemenu li > * {
    padding: 0.7em 0.9em;
    border-radius: 0.6em;
    white-space: nowrap;
}

body.touch-layout #gamemenu li > :hover:not(:disabled),
body.touch-layout #gamemenu li > .focus-within {
    background: var(--pressed);
}

/* Submenus stay open inside the card: on a touch screen, hovering to
 * reveal them isn't available, and there's room to just show them. */
body.touch-layout #gamemenu ul ul {
    display: block;
    position: static;
    background: transparent;
    box-shadow: none;
    /* The section heading style below is set on the <div> that wraps
     * each submenu, so undo the inherited parts here: without this the
     * items inside read as faded uppercase headings too. */
    font-size: 1rem;
    font-weight: normal;
    letter-spacing: normal;
    text-transform: none;
    color: var(--ink);
}

body.touch-layout #gamemenu ul ul li > * { padding-left: 1.75em; }

/* "Game" and "Type" head their sections rather than looking tappable. */
body.touch-layout #gamemenu > ul > li > div {
    font-size: 0.75rem;
    font-weight: 600;
    letter-spacing: 0.04em;
    text-transform: uppercase;
    color: var(--ink-faint);
    padding: 0.6em 0.9em 0.2em;
}

body.touch-layout #gamemenu > ul > li > div:hover,
body.touch-layout #gamemenu > ul > li > div.focus-within {
    background: transparent;
}

body.touch-layout #gamemenu li > div:after { content: none; }

body.touch-layout .verbiage {
    /* "New game" reads better than "New" here, so keep the words in
     * the menu card; it's the bar that's short of room. */
    display: inline;
}

body.touch-layout #keypad { flex: 0 0 auto; }

body.touch-layout {
    background: var(--bg);
    color: var(--ink);
}

body.touch-layout #puzzlecanvascontain {
    padding: 0.5em;
}

/* Lift the board off the background a little. */
body.touch-layout #puzzlecanvas {
    background: var(--card);
    border-radius: 0.5em;
    box-shadow: 0 0.125em 0.5em rgba(0, 0, 0, 0.10);
}

body.touch-layout #keypad {
    padding: 0 0.5em 0.5em;
    max-width: 26em;
}

body.touch-layout .keypad-key {
    background: var(--key);
    color: var(--ink);
    border: 0;
    border-radius: 0.7em;
    box-shadow: 0 0.0625em 0.125em rgba(0, 0, 0, 0.12);
    min-height: 2.6em;
    font-weight: 500;
}

body.touch-layout .keypad-key:active { background: var(--key-pressed); }

/* A phone held sideways. The bar, grid and keypad stay where they are
 * on the phone, so they sit side by side, and only the text turns. */
body.sideways #puzzle { flex-direction: row; }
body.side-left #puzzle { flex-direction: row-reverse; }

body.sideways #resizable { width: auto; min-width: 0; }

body.sideways #menubar {
    flex-direction: column-reverse;
    width: 3.75rem;
    box-sizing: border-box;
    padding: 0.375em 0.125em;
    border-bottom: 0;
    border-right: 1px solid var(--line);
}
body.side-left #menubar {
    flex-direction: column;
    border-right: 0;
    border-left: 1px solid var(--line);
}

body.sideways #quickactions { flex-direction: column-reverse; }
body.side-left #quickactions { flex-direction: column; }

body.sideways #daily-status {
    flex: 0 1 auto;
    width: 100%;
    font-size: 0.7rem;
    white-space: normal;
}

body.sideways #gamemenu {
    left: 4.25rem;
    top: 0.5em;
    max-height: calc(100dvh - 2em);
}
body.side-left #gamemenu { left: auto; right: 4.25rem; }

/* Two columns, so that the whole menu shows without scrolling. */
body.sideways #gamemenu > ul { columns: 2; column-gap: 0.5em; }
body.sideways #gamemenu > ul > li { break-inside: avoid; }
body.sideways #gamemenu li > button,
body.sideways #gamemenu li > label { padding-top: 0.5em; padding-bottom: 0.5em; }
body.sideways #gamemenu li[role=separator] { display: none; }

body.sideways #keypad {
    align-self: center;
    box-sizing: border-box;
    width: 7.5em;
    height: min(100%, 22em);
    margin: 0;
    padding: 0.5em;
    grid-template-columns: repeat(2, minmax(0, 1fr));
    grid-template-rows: repeat(5, minmax(0, 1fr));
}

body.sideways .keypad-key {
    min-width: 0;
    min-height: 0;
    padding: 0;
    font-size: 1.1rem;
    grid-column: var(--row);
    grid-row: calc(6 - var(--col));
}
body.side-left .keypad-key {
    grid-column: calc(3 - var(--row));
    grid-row: var(--col);
}

/* Dialogs as cards to match. */
body.touch-layout #dlgform {
    background: var(--card);
    border: 0;
    border-radius: 1em;
    box-shadow: 0 1em 3em rgba(0, 0, 0, 0.25);
}

body.touch-layout #dlgform input[type=text],
body.touch-layout #dlgform select {
    border: 1px solid var(--line);
    border-radius: 0.6em;
    padding: 0 0.6em;
    background: var(--card);
    color: var(--ink);
}

body.touch-layout #dlgform input[type=button] {
    border: 0;
    border-radius: 0.7em;
    background: var(--pressed);
    color: var(--ink);
    font-weight: 500;
}

body.touch-layout #busy {
    border: 0 !important;
    border-radius: 0.85em !important;
    box-shadow: 0 1em 3em rgba(0, 0, 0, 0.25) !important;
}

/* Dialogs on a phone: wide enough to use, and with controls big enough
 * to hit. The 16px font on the inputs is deliberate: below that, mobile
 * browsers zoom the page in when a field takes focus. */
\@media (pointer: coarse), (max-width: 45em) {
    #dlgform {
        width: auto;
        left: 1em;
        right: 1em;
        top: 1em;
        max-height: 80vh;
        overflow: auto;
        padding: 1em;
        box-sizing: border-box;
    }

    #dlgform label {
        display: block;
        margin: 0.75em 0;
    }

    #dlgform input[type=text], #dlgform select {
        font-size: 16px;
        min-height: 2.5em;
        width: 100%;
        box-sizing: border-box;
        margin-top: 0.25em;
    }

    #dlgform input[type=checkbox] {
        width: 1.5em;
        height: 1.5em;
        vertical-align: middle;
    }

    /* The dialog's OK and Cancel are input[type=button], not <button>. */
    #dlgform button, #dlgform input[type=button] {
        font-size: 16px;
        min-height: 2.75em;
        min-width: 6em;
        margin: 0.5em 0.5em 0 0;
    }
}

#apology {
    padding: 0 1em 0 1em;
    margin: 1em;
    border: 2px solid red;
}

.apology-title {
    text-align: center;
}

\@media print {
    /* Interactive controls should be hidden when printing. */
    #gamemenu, #resizehandle, #keypad { display: none; }
}
</style>
</head>
<body>
<h1 align=center>${puzzlename}</h1>
${unfinishedheading}
<h2 align=center>from Simon Tatham's Portable Puzzle Collection</h2>

${unfinishedpara}

<hr>
<main id="puzzle" style="display: none">
<form id="gamemenu"><ul>
  <li><div tabindex="0">Game<ul>
    <li><button type="button" id="specific">Enter game ID...</button></li>
    <li><button type="button" id="random">Enter random seed...</button></li>
    <li><button type="button" id="save">Download save file...</button></li>
    <li><button type="button" id="load">Upload save file...</button></li>
    <li><button type="button" id="prefs">Preferences...</button></li>
  </ul></div></li>
  <li><div tabindex="0">Type<ul role="menu" id="gametype"></ul></div></li>
  <li role="separator"></li>
  <li><button type="button" id="help">How to play</button></li>
  <li><button type="button" id="new">
    New<span class="verbiage"> game</span>
  </button></li>
  <li><button type="button" id="daily">Daily challenge</button></li>
  <li><button type="button" id="leaderboard">Daily leaderboard</button></li>
  <li><button type="button" id="restart">
    Restart<span class="verbiage"> game</span>
  </button></li>
  <li><button type="button" id="undo">
    Undo<span class="verbiage"> move</span>
  </button></li>
  <li><button type="button" id="redo">
    Redo<span class="verbiage"> move</span>
  </button></li>
  <li><button type="button" id="hint">Hint</button></li>
  <li><button type="button" id="solve">
    Solve<span class="verbiage"> game</span>
  </button></li>
  <li><button type="button" id="licence">Licence</button></li>
</ul></form>
  <div id="resizable">
  <div id="puzzlecanvascontain">
  <canvas id="puzzlecanvas" tabindex="0"></canvas>
  </div>
  <div id="statusbar"></div>
  <svg id="resizehandle" aria-label="resize" width='10' height='10'>
    <title>Drag to resize the puzzle. Right-click to restore the default size.</title>
    <path d='M8.5,1.5l-7,7m7,-4l-4,4m4,-1l-1,1'
          stroke='currentColor' stroke-linecap='round'></path>
  </svg>
  </div>
  <div id="keypad"></div>
  <p>
    Link to this puzzle:
    <a id="permalink-desc">by game ID</a>
    <a id="permalink-seed">by random seed</a>
  </p>
</main>
<div id="apology">
<p class="apology-title">If you've been reading this message for more
than a second or two, then <strong>this WebAssembly puzzle doesn't
seem to be working in your web browser</strong>. Sorry!</p>
<p>
<details>
<summary>More information</summary>
<p>Most modern browsers should support WASM. I've had reports of success from:
<ul>
<li>Firefox 87.0</li>
<li>Chrome 89.0.4389.114</li>
<li>Safari 14.0.3 (16610.4.3.1.7)</li>
<li>Edge 89.0.774.68</li>
<li>Opera 75.0.3969.149</li>
</ul></p>
<p>If this puzzle isn't working in one of those browsers (or a later
version), check to see whether you have any local configuration that
might have turned off WebAssembly completely, or some kind of blocking
software that might have prevented the WASM code from being downloaded
in the first place.</p>
<p>(For example, in Firefox, it's possible to turn off WASM completely
by setting <code>javascript.options.wasm</code> to <code>false</code>
in the <code>about:config</code> interface. If you've done that, or
something analogous in another browser, this puzzle won't run.)</p>
<p>In other browsers, the problem might be that WebAssembly isn't
supported at all (for example, Internet Explorer 11), or that a
browser update is needed.</p>
<p>If you think that your browser <em>should</em> support WebAssembly,
but this puzzle still isn't running, then please report the problem,
including <strong>as much diagnostic information as you can
find</strong>.</p>
<p>In particular, try opening your browser's Javascript error console
and then reloading this page, and tell me if it reports any error
messages.</p>
<p>Also, if your browser has a network diagnostic tab, try the same
experiment, to make sure it is successfully loading both of the
auxiliary files <code>${filename}.js</code> and
<code>${filename}.wasm</code>.</p>
</details>
</p>
</div>
<hr>

<div id="instructions">
${instructions}
</div>

${links}

${footer}
</body>
</html>
EOF

    close $outpage;
}
