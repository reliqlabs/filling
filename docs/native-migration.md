# Filling Native Core and Client Migration Specification

## Scope and Compatibility Contract

This specification defines the migration from the C/Emscripten and Expo WebView architecture to a shared Rust core (`filling-core`). Target clients live in `apps/ios` (Swift) and `apps/android` (Kotlin), and use the core through UniFFI. Rankings use Game Center and Google Play Games. No client needs a server of ours.

The first native release covers iOS and Android only. The web client and `crates/filling-wasm` in Phases 3 and 4 are deferred.

### Status

Phases 1 and 2 are done, and so are the native parts of Phases 3 and 4. The Expo app stays in the repository until the native apps replace it in the stores. Still open: the leaderboards in App Store Connect and Play Console, store signing, and final artwork.

### Building

| Task | Command |
| --- | --- |
| Test the core against the C fixtures | `cargo test --release -p filling-core` |
| Record the fixtures again from the C engine | `tools/core-oracle.sh` |
| Build the Rust libraries and bindings for both apps | `crates/build-native.sh` |
| Create the Xcode project | `cd apps/ios && xcodegen generate` |
| Build and test the Android app | `cd apps/android && ./gradlew :app:assembleDebug :app:testDebugUnitTest` |
| Update the licence notices after a dependency change | `apps/licences.sh` |

Run `crates/build-native.sh` before either app, and again after any change under `crates/`. It needs the Rust targets for iOS and Android, `cargo-ndk` and an Android NDK. The Android leaderboard needs the Gradle properties `playGamesAppId` and `playGamesDailyLeaderboardId`. Without them the daily challenge works but does not submit times.

### Compatibility

All migration phases follow the established compatibility posture:

- Preserve free-play rules, existing presets, custom board parameters, and `params:description` or `params#seed` game IDs.
- Preserve the daily speed-run game ID format `13x9#filling-daily-v1-<date>` with a 13x9 grid and clueless regions disabled.
- Preserve bit-for-bit board generation parity with the modified `vendor/puzzles` implementation for all v1 seeds and daily dates.
- Preserve import and export compatibility with legacy length-prefixed `.sav` files from `midend_serialise`.
- Retain the bundle and package identifier `org.reliq.filling` and existing signing identities on iOS and Android.
- Retain the copyright and permission notice from `vendor/puzzles/LICENCE` in source distributions and each app's third-party notices.

## Daily Speed-Run Period and Message Contract

Daily speed runs use a fixed 07:00 UTC boundary across all platforms. Subtract seven hours (`25,200,000` ms) from the UTC epoch timestamp before taking the UTC calendar date:

```ts
export function dailyDate(nowMs: number): string {
  return new Date(nowMs - 25_200_000).toISOString().slice(0, 10);
}
```

A logical date `D` (`YYYY-MM-DD`) covers `[D at 07:00:00.000Z, D+1 at 07:00:00.000Z)`. The canonical daily game ID for date `D` concatenates `13x9#filling-daily-v1-` and `D`.

In the current WebView host bridge (`src/daily.ts` and `App.tsx`), the page and native host exchange these typed messages:

```ts
export type DailyIdentity = {
  attemptId: number;
  date: string;
  gameId: string;
};

export type PuzzleMessage =
  | ({ type: 'daily-started' } & DailyIdentity)
  | ({ type: 'daily-ended' } & DailyIdentity)
  | ({ type: 'daily-completed'; elapsedMs: number; assisted: boolean } & DailyIdentity)
  | { type: 'daily-error'; date: string }
  | { type: 'show-leaderboard' };
```

Validation rules for the host contract:

- Reject any payload that is not a plain JSON object with a known `type` discriminant.
- Require `attemptId` to be a positive safe integer (`>= 1`) incremented per page lifetime for each retry.
- Require `date` to match `^\d{4}-\d{2}-\d{2}$` and round-trip through UTC date parsing (`new Date(Date.parse(date + 'T00:00:00.000Z')).toISOString().slice(0, 10) === date`).
- Require `gameId === '13x9#filling-daily-v1-' + date`.
- Require completion `elapsedMs` to be a safe integer in `[1, 86_400_000)` divisible by `10`, and `assisted` to be a boolean.
- Track the active `DailyIdentity` in the host and compare all three fields with `matchesAttempt`.
- Clear the active identity before awaiting native submission, on `daily-ended`, and on WebView load start. This prevents duplicate or stale completions from submitting.
- Recheck `dailyDate` when completion arrives and immediately before calling the platform leaderboard SDK. If the logical date changed, show `Daily challenge expired. Start today's run.` and do not submit. The page sends `daily-completed` even after the date changes, so the host owns this check.
- The Expo app ships its 1.0 with leaderboards off (`LEADERBOARDS_ENABLED` in `App.tsx`). It then skips sign-in and submission and shows only the local completion time. The native apps have no such switch, because they replace the Expo app with Game Center and Play Games turned on.

## Timing, Assistance, and Retry Rules

1. End any active daily attempt before generating a daily board. Compute the logical date when generation starts inside the worker or delayed callback. If generation crosses 07:00 UTC, leave the board unranked, keep the timer stopped, and show `Daily challenge expired. Start today's run.`.
2. Start timing only after generation succeeds and the board becomes playable. Record both the monotonic clock and wall-clock epoch milliseconds (`ClockSample`). Compute elapsed time as `max(monotonicDelta, wallClockDelta, previousElapsed)`. This includes background or sleep duration while preventing wall-clock rollback from reducing elapsed time. Timers never pause for menus or backgrounding.
3. Quantize completion time upward to hundredths of a second (`ceil(rawMs / 10) * 10`). Format times as `M:SS.CC` (for example, `66,030` ms displays as `1:06.03`). If the quantized value reaches `86,400,000` ms, treat the attempt as expired.
4. Keep assistance sticky within an attempt across undo and redo. Using Hint (`h`, `H`, `Shift+H`, or the Hint button) or Solve (`Ctrl+S`, `0x13`, `UI_SOLVE`, or the Solve button) marks the attempt assisted. `Ctrl+H` (backspace) does not mark assistance.
5. In the native apps, rank only one run per daily date: the first time that date's board is shown, whether by Daily challenge, game ID or save file. Later runs for the date are timed practice and never submitted. `Game` keeps the dates in its autosave, so they survive new games and relaunches but not a reinstall. Daily challenge does nothing during a ranked run. Restart during a ranked run clears the board and leaves the clock running. Clients must confirm before a daily starts, and before a new game, opened ID, import, hint or solve gives up a ranked run. If a submission fails, they must offer to try again.

   The Expo app allows unlimited retries, because it has leaderboards off. Starting a retry (via Daily challenge or Restart during a daily run) constructs a fresh board for the current period. Each retry resets assistance, increments `attemptId`, and clears cross-game undo/redo history (`newgame_undo` and `newgame_redo`). Free-play Restart remains undoable.
6. Keyboard New Game (`n`, `N`, `Ctrl+N`, `UI_NEWGAME`), game-ID/seed entry, preset changes, and file loads end the active daily attempt. Loading a save file ends the daily attempt before deserializing so a completed save never triggers a daily submission.
7. Latch completion once per attempt so undoing and redoing the final move never emits a second completion.
8. Save the current game after every move and restore it when the page loads. A restored daily attempt keeps its original wall-clock start and assistance, and gets a new `attemptId`. If 24 hours have passed since the start, restore the board as an ordinary game.

## Platform Leaderboard Providers and Schedule

Rankings remain separate per platform on Apple Game Center and Google Play Games Services. Web builds run daily speed runs locally and state that platform leaderboards require the native iOS or Android app.

Both native modules expose the same asynchronous operations and error codes:

```ts
authenticate(): Promise<boolean>;
submitDailyTime(milliseconds: number, date: string): Promise<void>;
showLeaderboard(): Promise<void>;
```

Standard error codes across both native bridges:

- `ERR_DAILY_AUTH`: the player has not signed in or authentication failed.
- `ERR_DAILY_CONFIG`: leaderboard or project identifiers are missing, or the recurring schedule is invalid.
- `ERR_DAILY_SCORE`: score or date validation failed, or the provider rejected the score submission.
- `ERR_DAILY_EXPIRED`: the logical date does not match the current 07:00 UTC period before or after asynchronous prerequisites.
- `ERR_DAILY_UI`: no foreground view controller or Android `Activity` can present the provider UI.

Completion UI rules:

- Always display the formatted completion time.
- With leaderboards off (Expo only), display the time alone, plus `Assisted` for assisted runs.
- With leaderboards on, assisted runs display `Assisted. Not submitted.` (Expo) or `Assisted. Not ranked.` (native).
- Expired, signed-out, unconfigured, or network-error cases display `Score not submitted` (Expo) or `Not submitted` (native) with the specific reason. A native run that ends after the reset displays `Finished after the daily reset. Not ranked.`.
- Only a resolved provider submission callback displays `Score submitted`.
- Do not queue or replay failed submissions across app restarts.

### Apple Game Center (iOS)

- Leaderboard ID: `org.reliq.filling.daily.speed.v2` (`Daily speed run`). Leave the legacy `org.reliq.filling.daily.speed` board untouched.
- App Store Connect setup: Recurring leaderboard, Best Score, Low to High, `ELAPSED_TIME_CENTISECOND`, 24-hour duration, and 24-hour restart interval at 07:00 UTC. Anchor the first recurrence at 07:00 UTC on or before the first live period.
- Score unit conversion: validate that `milliseconds` is a finite multiple of `10` in `[10, 86_400_000)`. Submit `Int(milliseconds) / 10` centiseconds (`66,030` ms submits as `6,603`).
- Occurrence validation: load the board via `GKLeaderboard.loadLeaderboards(IDs:)` and require `board.type == .recurring`. Verify `startDate` and `startDate + duration` match `[D 07:00Z, D+1 07:00Z)` for `date`. Recheck the current clock before calling the instance method `board.submitScore(centiseconds, context: epochDay, player: player)`.
- Presentation: present `GKGameCenterViewController(leaderboardID: "org.reliq.filling.daily.speed.v2", playerScope: .global, timeScope: .allTime)`. This scopes a recurring leaderboard to its active occurrence.
- Authentication: install `GKLocalPlayer.local.authenticateHandler` once and present any sign-in controller on the main queue. Coalesce concurrent callers until the flow finishes and return `false` on cancellation. If the player remains signed out, display `Sign in to Game Center in Settings.`.

### Google Play Games Services (Android)

- SDK dependency: `com.google.android.gms:play-services-games-v2:22.1.0`.
- Initialization: call `PlayGamesSdk.initialize(application)` during `Application.onCreate` only when valid numeric `game_services_project_id` and nonempty `daily_speed_leaderboard_id` resources exist. Include `<meta-data android:name="com.google.android.gms.games.APP_ID" android:value="@string/game_services_project_id" />` in the manifest.
- Play Console setup: package `org.reliq.filling`, leaderboard `Daily speed run`, Smaller is better, Time formatting (milliseconds), and tamper protection enabled. Link OAuth Android credentials to debug and Play App Signing SHA-1 certificates.
- Score unit and submission: validate `milliseconds` as a finite multiple of `10` in `[10, 86_400_000)`. Recheck authentication and the 07:00 UTC period after asynchronous sign-in checks, then call `submitScoreImmediate(leaderboardId, milliseconds.toLong(), "filling-daily-v1-" + date)`.
- Presentation: request `getLeaderboardIntent(leaderboardId, TIME_SPAN_DAILY, COLLECTION_PUBLIC)` and launch it on the main thread with `activity.startActivityForResult`.
- Provider limitation: Google Play Games resets daily leaderboards at midnight PT (07:00 UTC during PDT / UTC-7). Google does not expose occurrence-addressed submissions or client-specified score timestamps. The score tag `filling-daily-v1-<date>` is diagnostic metadata only and does not select a daily bucket. Rechecking the clock before `submitScoreImmediate` narrows the race window, but the client cannot atomically cancel an in-flight request across reset.

## Migration Sequence

### Phase 1: Freeze Reference Behavior and Build the C Oracle

Use the modified `vendor/puzzles` C implementation as the behavioral reference for board generation, solver deductions, hints, move history, and save files.

1. Add the test-only driver `tools/core-oracle.c` and register `filling-core-oracle` in `vendor/puzzles/CMakeLists.txt` with the `cliprogram` helper. Link `filling.c` and `CORE_LIB` (which supplies `nullfe.c`). Reuse the no-op drawing callbacks, midend initialization, sizing, and serialization pattern from `vendor/puzzles/fuzzpuzz.c:68-92`.
2. Support three CLI subcommands in `filling-core-oracle`:
   - `generate <params> <seed>`: initialize the midend with `<params>#<seed>` and output the generated `params:description` game ID and initial board text.
   - `solve <params:desc>`: load the description, run `midend_solve`, and output the solved board text and status.
   - `trace <game-id> <trace-file>`: initialize the game with `midend_game_id` and `midend_new_game`. Execute one command per non-blank line: `key <integer>`, `pointer <x> <y> <button>`, `restart`, `new <id>`, `save <path>`, or `load <path>`. Reject malformed commands with a nonzero exit status. After each command, emit one JSON line with the game ID, `midend_text_format`, status, undo/redo availability, and serialized save text.
3. Capture the golden fixture corpus under `fixtures/core-v1/`:
   - All three default presets (`9x7`, `13x9`, `17x13`), `g` (clueless-region) variants, explicit description IDs, and malformed parameter/description inputs.
   - Hint target selection traces covering selected editable cells, cursor-targeted cells, and first-unresolved fallback cells.
   - Multi-step move, undo, redo, free-play restart, and legacy `.sav` import/export round-trips.
   - Daily challenge IDs for leap day and year boundaries (`2024-02-29`, `2026-12-31`, `2027-01-01`) plus 32 consecutive dates starting `2026-11-08`.
   - Raw RNG bit and `random_upto` sequences across SHA-1 state refill and rejection-sampling boundaries.

### Phase 2: Implement the Platform-Independent Rust Core

Create a Cargo workspace at the repository root with `crates/filling-core`, `crates/filling-native`, and `crates/filling-wasm`. Pin all dependencies in `Cargo.lock`. `filling-core` must compile with zero native UI, JavaScript, Expo, or C runtime dependencies.

Split `crates/filling-core/src/` by responsibility:

- `lib.rs`: public types, error definitions, and top-level functions.
- `rng.rs`: exact port of `vendor/puzzles/random.c:204-285` using the `sha1` crate for deterministic SHA-1 state initialization, big-endian byte layout, refill increment, `random_bits`, and `random_upto`.
- `generator.rs`: exact port of `make_board` and `minimize_clue_set` from `vendor/puzzles/filling.c`. Preserve loop order, DSF merges, and shuffle order so every seed produces identical description strings.
- `solver.rs`: exact port of `solver` and bitmap deduction passes from `vendor/puzzles/filling.c`.
- `game.rs`: parameter and description parsing, move validation and execution, region validity computation, hint target resolution, completion detection, and delta-based undo/redo history.
- `daily.rs`: 07:00 UTC date calculation, canonical daily game ID construction, `ClockSample` elapsed-time tracking, sticky assistance, and single-completion latching.
- `save.rs`: length-prefixed save serialization and deserialization compatible with `midend_serialise` and `midend_deserialise`. Include auxiliary solution obfuscation and atomic rejection of truncated or malformed saves.

`crates/filling-core/src/lib.rs` and `game.rs` define the current public API. They replace the outline below in three ways: `NewBoard` generates boards without holding the game, every call that can finish a daily run takes a `ClockSample`, and the core owns autosave.

The original outline of `crates/filling-core`:

```rust
pub struct Params {
    pub width: u32,
    pub height: u32,
    pub allow_clueless_regions: bool,
}

pub struct ClockSample {
    pub unix_ms: i64,
    pub monotonic_ms: u64,
}

pub fn daily_date(unix_ms: i64) -> Result<String, GameError>;
pub fn daily_game_id(unix_ms: i64) -> Result<String, GameError>;
pub fn generate_description(params: Params, seed: &[u8]) -> Result<String, GameError>;

impl Game {
    pub fn from_id(id: &str) -> Result<Self, GameError>;
    pub fn new_game(&mut self, id: &str) -> Result<(), GameError>;
    pub fn set_cells(&mut self, indices: &[u32], value: u32) -> Result<(), GameError>;
    pub fn hint(&mut self, selection: &[u32], cursor: Option<u32>) -> Result<(), GameError>;
    pub fn solve(&mut self) -> Result<(), GameError>;
    pub fn undo(&mut self) -> Result<(), GameError>;
    pub fn redo(&mut self) -> Result<(), GameError>;
    pub fn restart(&mut self) -> Result<(), GameError>;
    pub fn snapshot(&self) -> BoardSnapshot;
    pub fn import_save(bytes: &[u8]) -> Result<Self, GameError>;
    pub fn export_save(&self) -> Result<Vec<u8>, GameError>;
    pub fn begin_daily_attempt(&mut self, now: ClockSample) -> Result<(), GameError>;
    pub fn daily_progress(&mut self, now: ClockSample) -> Result<DailyProgress, GameError>;
}
```

Core invariants and data contracts:

- `BoardSnapshot` provides `width`, `height`, immutable `clues`, current cell `values`, per-cell region validity states, region border flags, `completed`, `can_undo`, and `can_redo`. Selection and cursor coordinates stay in the client UI layer.
- `hint` checks selected editable cells in row-major order, then the cursor cell, then the first unresolved editable cell in row-major order.
- `GameError` distinguishes invalid parameters, invalid game ID, invalid save data, invalid move index/value, no available hint, expired daily period, and allocation exhaustion.
- Check `width.checked_mul(height)` and use fallible collection reservations at untrusted ID and save boundaries. Validate all cell indices and immutable clues before mutating state so failed calls leave `Game` unchanged.
- Store compact move deltas rather than cloning full boards on no-op actions. Run the solver only when generating, solving, or computing a hint.
- `begin_daily_attempt` requires a pristine canonical daily game matching `daily_game_id(now.unix_ms)` and clears cross-game history. Importing any save via `import_save` produces an unranked free-play game.

### Phase 3: Bind the Core for Native Mobile and WebAssembly

1. In `crates/filling-native`, expose a UniFFI `Session` object wrapping `Mutex<Game>`. Convert core types into owned UniFFI records and flat error enums. Do not add handwritten JNI or a parallel C ABI alongside UniFFI.
2. Build `crates/filling-native` as `staticlib` and `cdylib`:
   - Package iOS device (`aarch64-apple-ios`) and simulator (`aarch64-apple-ios-sim`, `x86_64-apple-ios`) archives into an XCFramework alongside generated Swift bindings.
   - Build Android `arm64-v8a` and `x86_64` shared libraries with `cargo-ndk` alongside generated Kotlin bindings.
   - Regenerate bindings and native binaries together in the same build step so FFI checksums never drift.
3. In `crates/filling-wasm`, wrap `Game` with `wasm-bindgen` for execution inside a dedicated Web Worker. Expose typed JavaScript declarations and explicit `.free()` disposal methods. Do not compile UniFFI or platform leaderboard code into the WASM target. Discard worker responses belonging to superseded generation requests.

### Phase 4: Build Native and Standalone Web Clients, Then Cut Over

Create the new client targets under `apps/ios`, `apps/android`, and `apps/web`. Keep the root `ios/` and `android/` Expo projects intact until cutover acceptance passes.

- `apps/ios`: SwiftUI app rendering the board with SwiftUI `Canvas`, native toolbar, digit keypad, and settings sheets. Expose each cell's coordinates, clue/editable state, and value to VoiceOver via an accessibility representation. Run puzzle generation on background Swift tasks/actors. Supply `ClockSample` using `Date().timeIntervalSince1970` and `ContinuousClock`. Reuse the GameKit recurring-leaderboard logic from `modules/game-center/ios/GameCenterModule.swift` as a direct Swift service without Expo dependencies.
- `apps/android`: Kotlin and Jetpack Compose app rendering the board on a Compose `Canvas`, native toolbar, keypad, and settings dialogs. Expose per-cell semantics for TalkBack and run generation on background coroutine dispatchers. Supply `ClockSample` using `System.currentTimeMillis()` and `SystemClock.elapsedRealtime()`. Reuse the Play Games logic from `modules/game-center/android/src/main/java/expo/modules/gamecenter/` as a direct Kotlin service without Expo dependencies.
- `apps/web`: standalone TypeScript and Vite application in `apps/web` rendering on HTML5 `Canvas` with accessible controls and cell semantics. Communicate with the `filling-wasm` Web Worker and sample `Date.now()` and `performance.now()`. Keep daily speed runs and timing local on web.

Each client must fill the available space: turn the grid by 90 degrees when it fits better that way, and draw the digits upright. On a phone held sideways, keep the grid and the keypad where they are on the phone and turn only the text. On a tablet, keep the keypad at the bottom.

After a hint, each client must highlight the square it filled until the next move, and show the whole board if a zoomed view hides that square.

Each client must save the game after every move with `Game::autosave` and reopen it at launch with `Game::restore`.

Each client must support the three presets, custom dimensions, clueless-region toggle, drag selection, digit entry, clear/backspace, hint, solve, undo, redo, restart, and daily retry. Each client must also support game-ID and seed entry plus save file import/export (native document pickers on mobile, file download/upload on web). Render region border and validity feedback directly from `BoardSnapshot` rather than duplicating puzzle rules in UI code.

Cutover sequence:

1. Verify full differential parity between `filling-core-oracle` and `filling-core` across all `fixtures/core-v1/` vectors.
2. Verify all three clients (`apps/ios`, `apps/android`, `apps/web`) pass functional, accessibility, save round-trip, and provider leaderboard checks.
3. Point release build pipelines to `apps/ios`, `apps/android`, and `apps/web`, preserving `org.reliq.filling` and existing signing configurations.
4. Remove Expo, React Native, `react-native-webview`, and the Emscripten payload build scripts only after all consumers migrate. Retain `tools/core-oracle.c`, `vendor/puzzles`, and `vendor/puzzles/LICENCE` for reference verification and license compliance.

## Migration Verification Gates

Run these verification gates in order during the migration:

1. Build and run the C reference oracle:
   ```sh
   cmake -S vendor/puzzles -B .build/core-oracle
   cmake --build .build/core-oracle --target filling-core-oracle
   ```
   Execute `filling-core-oracle` across the generation, solve, and stateful trace fixtures in `fixtures/core-v1/`.
2. Run the Rust workspace test suite and C/Rust differential corpus:
   ```sh
   cargo test --workspace
   ```
   Confirm identical `params:description` output for every `(params, seed)` pair and identical hint targets. Verify bidirectional `.sav` compatibility between C exports and Rust imports across cells, history cursor, undo/redo availability, and completion status.
3. Build and test iOS bindings:
   ```sh
   cargo build -p filling-native --release --target aarch64-apple-ios
   cargo build -p filling-native --release --target aarch64-apple-ios-sim
   cargo build -p filling-native --release --target x86_64-apple-ios
   ```
   Assemble the XCFramework and run Swift integration tests against `Session`.
4. Build and test Android bindings:
   ```sh
   cargo ndk -t arm64-v8a -t x86_64 -o apps/android/app/src/main/jniLibs build -p filling-native --release
   apps/android/gradlew -p apps/android assembleDebug
   ```
   Run instrumented binding and UI checks on an Android device or emulator.
5. Build and test WebAssembly bindings and the web client:
   ```sh
   wasm-pack build crates/filling-wasm --target web
   wasm-pack test --headless --chrome crates/filling-wasm
   ```
   Build and serve `apps/web` via Vite and verify worker generation, gameplay, and local daily runs.
6. Replay a shared multi-step fixture trace across Swift, Kotlin, and web. Confirm identical `BoardSnapshot` states, assistance flags, save exports, daily completion results, atomic error handling, and rejection of calls on closed FFI handles.
7. Verify phone and tablet layouts, large scrollable grids, touch drag selection, keyboard navigation, VoiceOver, TalkBack, backgrounding/resuming, file import/export, and live provider submissions.

## Contingencies

- If `filling-core` fails bit-for-bit generator parity on any v1 seed or daily date, keep the C engine in shipping builds until fixed. Never ship altered boards under `filling-daily-v1-`.
- If store console access, leaderboard IDs, or signing credentials are unavailable, fail closed with `ERR_DAILY_CONFIG` and truthful UI messaging while keeping offline play available. Never embed mock leaderboard services or fabricated IDs in release builds.
- Client-side monotonic and wall clocks plus platform sign-in do not prove an unassisted human solve. Enforcing tamper-proof deadlines or cross-platform rankings requires a server-authoritative backend outside this migration scope.
