package org.reliq.filling

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uniffi.filling_native.Params
import kotlin.math.roundToInt

internal enum class Panel { Menu, Solve, Custom, Help, OpenId, Licences }

private const val Instructions = """Fill every blank square with a number. Squares with the same number form a group when they touch side to side. Corners do not count.

When the grid is full, each group must have exactly as many squares as its number. Each 1 stands alone, 2s come in pairs, and 3s come in groups of three.

Tap or click a blank square. Then press a number under the grid or type it on a keyboard.

To fill several squares at once, drag across them and enter a number.

To erase numbers, select the squares and press Clear or use Backspace on a keyboard.

On a touch screen, pinch with two fingers to zoom. Drag with two fingers to move around a large grid.

The daily challenge gives everyone the same board each day and times you. Only your first try each day is ranked."""

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun GameMenu(model: GameModel, panel: Panel?, size: IntSize, inset: Int, show: (Panel?) -> Unit) {
    // Register the file pickers only once the game can take their results.
    val board = model.board ?: return
    val context = LocalContext.current
    val resolver = context.applicationContext.contentResolver
    val open = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) model.importSave { resolver.readDocument(uri) }
    }
    val create = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/octet-stream")) { uri ->
        if (uri != null) model.exportSave { resolver.writeDocument(uri, it) }
    }
    val dismiss = { show(null) }
    fun launch(block: () -> Unit) {
        dismiss()
        try {
            block()
        } catch (_: ActivityNotFoundException) {
            model.notice = Notice("Filling", "No app can open this request.")
        }
    }
    when (panel) {
        null -> Unit
        Panel.Menu -> ModalBottomSheet(
            onDismissRequest = dismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true),
            containerColor = MaterialTheme.colorScheme.surface,
            // The default top inset follows the sheet's position, so a sheet this tall never settles.
            modifier = Modifier.statusBarsPadding(),
            contentWindowInsets = { WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom) },
        ) {
            Column(Modifier.verticalScroll(rememberScrollState())) {
                Item("New game") { dismiss(); model.newGame() }
                Item("Daily challenge") { dismiss(); model.offerDaily() }
                Item("Daily leaderboard") { dismiss(); model.showLeaderboard() }
                HorizontalDivider()
                Item("Hint") { dismiss(); model.hint() }
                Item("Restart") { dismiss(); model.restart() }
                Item("Solve") { show(Panel.Solve) }
                HorizontalDivider()
                Text("Board size", Modifier.padding(horizontal = 20.dp, vertical = 12.dp), style = MaterialTheme.typography.labelLarge)
                for (params in presets) {
                    Item("${params.width}x${params.height}", params == board.params) {
                        dismiss()
                        model.newGame(params)
                    }
                }
                Item("Custom...", board.params !in presets) { show(Panel.Custom) }
                HorizontalDivider()
                Item("How to play") { show(Panel.Help) }
                Item("Open game ID...") { show(Panel.OpenId) }
                Item("Share game ID") {
                    launch {
                        val share = Intent(Intent.ACTION_SEND).apply {
                            type = "text/plain"
                            putExtra(Intent.EXTRA_TEXT, board.gameId)
                        }
                        context.startActivity(Intent.createChooser(share, "Share game ID"))
                    }
                }
                Item("Import save...") { launch { open.launch(arrayOf("*/*")) } }
                Item("Export save...") { launch { create.launch("filling.sav") } }
                Item("Licences") { show(Panel.Licences) }
            }
        }
        Panel.Solve -> Form("Solve this board?", "Solve", dismiss, { dismiss(); model.solve() }) {
            Text("This fills in the solution" + if (model.daily?.ranked == true) " and gives up your ranked run for today." else ".")
        }
        Panel.Custom -> Custom(model, board.params, size, inset, dismiss)
        Panel.Help -> Message("How to play", Instructions, dismiss)
        Panel.OpenId -> {
            var id by rememberSaveable { mutableStateOf("") }
            Form("Open game ID", "Open", dismiss, { dismiss(); model.openId(id) }) {
                OutlinedTextField(id, { id = it }, singleLine = true, label = { Text("Game ID") },
                    placeholder = { Text("13x9#seed or 13x9:description") })
            }
        }
        Panel.Licences -> {
            val lines by produceState(emptyList<String>()) {
                value = withContext(Dispatchers.IO) {
                    context.assets.open("licences.txt").bufferedReader().use { it.readLines() }
                }
            }
            AlertDialog(
                onDismissRequest = dismiss,
                title = { Text("Licences") },
                text = { LazyColumn { items(lines.size) { Text(lines[it]) } } },
                confirmButton = { TextButton(onClick = dismiss) { Text("OK") } },
            )
        }
    }
}

@Composable
private fun Item(label: String, checked: Boolean = false, click: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(role = Role.Button, onClick = click)
        .heightIn(min = 48.dp).padding(horizontal = 20.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, Modifier.weight(1f))
        if (checked) Icon(Icons.Default.Check, "Current size")
    }
}

@Composable
private fun Custom(model: GameModel, params: Params, size: IntSize, inset: Int, dismiss: () -> Unit) {
    val preferences = LocalContext.current.getSharedPreferences("board", Context.MODE_PRIVATE)
    var allowClueless by rememberSaveable { mutableStateOf(preferences.getBoolean("allowClueless", false)) }
    var width by rememberSaveable { mutableStateOf(params.width.toString()) }
    var edited by rememberSaveable { mutableStateOf<String?>(null) }
    val across = size.width - inset * 2
    val down = size.height - inset * 2
    val height = edited ?: width.toUIntOrNull()?.let {
        if (across > 0) maxOf(1, (it.toDouble() * down / across).roundToInt()).toString() else params.height.toString()
    }.orEmpty()
    Form("Custom board", "New game", dismiss, {
        dismiss()
        model.newGame(Params(width.toUIntOrNull() ?: 0u, height.toUIntOrNull() ?: 0u, allowClueless))
    }) {
        val options = KeyboardOptions(keyboardType = KeyboardType.Number)
        OutlinedTextField(width, { width = it }, singleLine = true, label = { Text("Width") }, keyboardOptions = options)
        OutlinedTextField(height, { edited = it }, singleLine = true, label = { Text("Height") }, keyboardOptions = options)
        Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).toggleable(allowClueless, role = Role.Switch) {
            allowClueless = it
            preferences.edit().putBoolean("allowClueless", it).apply()
        }, verticalAlignment = Alignment.CenterVertically) {
            Text("Allow regions with no clues", Modifier.weight(1f))
            Switch(allowClueless, onCheckedChange = null)
        }
    }
}

@Composable
private fun Form(title: String, action: String, dismiss: () -> Unit, submit: () -> Unit, body: @Composable ColumnScope.() -> Unit) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(12.dp), content = body) },
        confirmButton = { TextButton(onClick = submit) { Text(action) } },
        dismissButton = { TextButton(onClick = dismiss) { Text("Cancel") } },
    )
}

@Composable
internal fun Message(title: String, message: String, dismiss: () -> Unit, action: String? = null, run: () -> Unit = {}) {
    AlertDialog(
        onDismissRequest = dismiss,
        title = { Text(title) },
        text = { Text(message, Modifier.verticalScroll(rememberScrollState())) },
        confirmButton = { TextButton(onClick = { dismiss(); if (action != null) run() }) { Text(action ?: "OK") } },
        dismissButton = action?.let { { TextButton(onClick = dismiss) { Text("Cancel") } } },
    )
}
