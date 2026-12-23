package org.reliq.filling

import android.view.Surface
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Menu
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.key.*
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.*
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive

private val Ink = Color(0xFF1C1C1E)
private val Page = Color(0xFFF2F2F7)
private val palette = lightColorScheme(
    primary = Ink, onPrimary = Color.White, onSurface = Ink, onBackground = Ink,
    surface = Color.White, background = Page, surfaceContainerHigh = Color.White,
    surfaceContainerLow = Color.White, outlineVariant = Color.Black.copy(alpha = 0.18f),
)

@Composable
internal fun Filling(model: GameModel, rotation: Int) {
    MaterialTheme(colorScheme = palette) {
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr, LocalContentColor provides Ink) {
            BoxWithConstraints(Modifier.fillMaxSize().background(Page)) {
                val sideways = maxWidth > maxHeight && maxHeight < 600.dp
                val turn = when {
                    !sideways -> 0
                    rotation == Surface.ROTATION_270 -> 3
                    else -> 1
                }
                val window = LocalActivity.current!!.window
                LaunchedEffect(window, sideways) {
                    WindowCompat.getInsetsController(window, window.decorView).apply {
                        systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                        val bar = WindowInsetsCompat.Type.statusBars()
                        if (sideways) hide(bar) else show(bar)
                    }
                }
                Game(model, turn, margins(turn))
            }
        }
    }
}

// Sideways, keep the upright margins at the phone's own top and bottom, so nothing moves on the glass.
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun margins(turn: Int): PaddingValues {
    val cutout = WindowInsets.displayCutout.asPaddingValues()
    val insets = WindowInsets.systemBarsIgnoringVisibility.union(WindowInsets.displayCutout).asPaddingValues()
    var upright by rememberSaveable { mutableStateOf<Pair<Float, Float>?>(null) }
    if (turn == 0) {
        val now = insets.calculateTopPadding().value to insets.calculateBottomPadding().value
        SideEffect { upright = now }
        return insets
    }
    val ltr = LayoutDirection.Ltr
    val top = upright?.first?.dp
        ?: maxOf(insets.calculateTopPadding(), cutout.calculateLeftPadding(ltr), cutout.calculateRightPadding(ltr))
    val bottom = upright?.second?.dp ?: insets.calculateBottomPadding()
    return if (turn == 1) PaddingValues(start = top, end = bottom) else PaddingValues(start = bottom, end = top)
}

@Composable
private fun Game(model: GameModel, turn: Int, margins: PaddingValues) {
    var panel by rememberSaveable { mutableStateOf<Panel?>(null) }
    var size by remember { mutableStateOf(IntSize.Zero) }
    val inset = with(LocalDensity.current) { 16.dp.roundToPx() }
    val board = model.board
    var grid by remember(model.generation, size, inset, turn) {
        mutableStateOf(board?.params?.let {
            Grid(it.width.toInt(), it.height.toInt(), size.width, size.height, inset, turn)
        })
    }
    val focus = remember { FocusRequester() }
    LaunchedEffect(panel, model.notice) {
        if (panel == null && model.notice == null) focus.requestFocus()
    }
    val layout = Modifier.fillMaxSize().padding(margins)
        .onPreviewKeyEvent { event ->
            val layout = grid
            layout != null && !model.busy && event.handle(model, layout)
        }.focusRequester(focus).focusable()
    val bar = @Composable { Bar(model, turn) { panel = Panel.Menu } }
    val keypad = @Composable { Keypad(model, turn, if (turn == 0) size.width else size.height) }
    val middle = @Composable { modifier: Modifier ->
        Box(modifier.onSizeChanged { size = it }, contentAlignment = Alignment.Center) {
            val layout = grid
            if (layout != null && board != null) {
                Board(model, board, layout) { grid = it }
            }
            if (model.busy) Loading()
            val hint = if (layout == null || board == null) null else model.hinted?.let {
                "Hint: " + board.cells[it].description(layout.row(it), layout.column(it))
            }
            val message = listOfNotNull(hint, model.announcement.ifEmpty { null }).joinToString(". ")
            Box(Modifier.size(1.dp).semantics {
                liveRegion = LiveRegionMode.Polite
                if (message.isNotEmpty()) contentDescription = message
            })
        }
    }
    if (turn == 0) {
        Column(layout, horizontalAlignment = Alignment.CenterHorizontally) {
            bar()
            middle(Modifier.fillMaxWidth().weight(1f))
            keypad()
        }
    } else {
        Row(layout) {
            if (turn == 1) bar() else keypad()
            middle(Modifier.fillMaxHeight().weight(1f))
            if (turn == 1) keypad() else bar()
        }
    }
    GameMenu(model, panel, size, inset) { panel = it }
    model.notice?.let { notice ->
        Message(notice.title, notice.message, { model.notice = null }, notice.action, notice.run)
    }
}

@Composable
private fun Loading() {
    var visible by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) {
        delay(300)
        visible = true
    }
    if (visible) CircularProgressIndicator()
}

@Composable
private fun Bar(model: GameModel, turn: Int, open: () -> Unit) {
    val menu = @Composable {
        IconButton(enabled = !model.busy, onClick = open) { Icon(Icons.Default.Menu, "Menu") }
    }
    val undo = @Composable {
        IconButton(enabled = !model.busy && model.board?.canUndo == true, onClick = model::undo) {
            Icon(painterResource(R.drawable.undo), "Undo")
        }
    }
    val redo = @Composable {
        IconButton(enabled = !model.busy && model.board?.canRedo == true, onClick = model::redo) {
            Icon(painterResource(R.drawable.redo), "Redo")
        }
    }
    if (turn == 0) {
        Column {
            Row(Modifier.fillMaxWidth().height(56.dp).padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                menu()
                Status(model, false, Modifier.weight(1f))
                undo()
                redo()
            }
            HorizontalDivider()
        }
    } else {
        Row {
            if (turn == 3) VerticalDivider()
            Column(Modifier.fillMaxHeight().width(56.dp).padding(vertical = 4.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                if (turn == 1) { redo(); undo() } else menu()
                Status(model, true, Modifier.weight(1f))
                if (turn == 1) menu() else { undo(); redo() }
            }
            if (turn == 1) VerticalDivider()
        }
    }
}

@Composable
private fun Status(model: GameModel, strip: Boolean, modifier: Modifier) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val running = model.daily?.completed == false
    LaunchedEffect(lifecycle, running) {
        if (running) lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (isActive) {
                model.tick()
                delay(100)
            }
        }
    }
    Box(modifier, contentAlignment = Alignment.Center) {
        val label = model.daily?.label() ?: return@Box
        BasicText(
            if (strip) label.replace(" · ", "\n").replace(' ', '\n') else label,
            autoSize = TextAutoSize.StepBased(6.sp, if (strip) 11.sp else 14.sp),
            style = TextStyle(color = Ink, textAlign = TextAlign.Center),
            maxLines = if (strip) 3 else 2, softWrap = !strip,
            modifier = Modifier.clearAndSetSemantics { contentDescription = label },
        )
    }
}

@Composable
private fun Keypad(model: GameModel, turn: Int, length: Int) {
    val spacing = with(LocalDensity.current) { ((length.toDp() - 240.dp) / 6).coerceIn(0.dp, 8.dp) }
    val gap = Arrangement.spacedBy(8.dp)
    val key = @Composable { value: Int, modifier: Modifier ->
        val label = if (value == 10) "Clear" else value.toString()
        Box(
            modifier.clip(RoundedCornerShape(12.dp)).background(Color.White)
                .clickable(enabled = !model.busy, role = Role.Button) { model.enter(value % 10) },
            contentAlignment = Alignment.Center,
        ) {
            BasicText(label, style = TextStyle(color = Ink), maxLines = 1,
                autoSize = TextAutoSize.StepBased(8.sp, if (value == 10) 16.sp else 24.sp))
        }
    }
    if (turn == 0) {
        Column(Modifier.widthIn(max = 416.dp).fillMaxWidth().padding(spacing, 8.dp), verticalArrangement = gap) {
            repeat(2) { row ->
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(spacing)) {
                    for (i in 1..5) key(5 * row + i, Modifier.weight(1f).height(52.dp))
                }
            }
        }
    } else {
        Row(Modifier.fillMaxHeight().padding(8.dp, spacing), horizontalArrangement = gap) {
            repeat(2) { column ->
                Column(Modifier.fillMaxHeight(), verticalArrangement = Arrangement.spacedBy(spacing)) {
                    for (i in 1..5) {
                        val value = if (turn == 1) 5 * column + 6 - i else 5 * (1 - column) + i
                        key(value, Modifier.width(52.dp).weight(1f))
                    }
                }
            }
        }
    }
}

private fun KeyEvent.handle(model: GameModel, grid: Grid): Boolean {
    if (type != KeyEventType.KeyDown) return false
    val command = isCtrlPressed || isMetaPressed
    when {
        command && key == Key.Z -> if (isShiftPressed) model.redo() else model.undo()
        command && key == Key.N -> model.newGame()
        command || isAltPressed -> return false
        key == Key.DirectionUp -> model.arrow(grid, 0, -1)
        key == Key.DirectionDown -> model.arrow(grid, 0, 1)
        key == Key.DirectionLeft -> model.arrow(grid, -1, 0)
        key == Key.DirectionRight -> model.arrow(grid, 1, 0)
        key == Key.Spacebar -> model.toggleCursor()
        key == Key.Escape -> model.clearSelection()
        key == Key.H -> model.hint()
        key == Key.Delete || key == Key.Backspace -> model.enter(0)
        utf16CodePoint in '0'.code..'9'.code -> model.enter(utf16CodePoint - '0'.code)
        else -> return false
    }
    return true
}
