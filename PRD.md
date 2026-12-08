# Product Requirements Document (PRD) — agy-go

## 1. Overview & Goal
**agy-go** is a standalone Android client (Flutter + Kotlin native runner) for **Google Antigravity CLI (`agy`)**, inspired by **dsh-go** (`ccch1mneyyy/dsh-Go`).

- **Core requirement**: Run `agy` directly on Android using the user's **Google AI Pro** OAuth subscription — **no Termux required at runtime** and **no Google AI Studio API key**.
- **UI/UX**: Dark glassmorphic design modeled after `dsh-go` (floating top pills, model/effort selector on top, 2×2 quick-action grid, floating pill composer, **without** voice/call features).
- **Repo**: `https://github.com/Rizkygamers/agy-go` (private, branch `main`).
- **Workspace path**: `/data/data/com.termux/files/home/agy-go`

---

## 2. Environment & Build Pipeline
- **Local Termux limitations**: `flutter`, `dart`, `java`, and `gradle` are **not** installed locally in Termux. All APK builds run on **GitHub Actions** (`.github/workflows/build.yml`).
- **CI workflow (`.github/workflows/build.yml`)**:
  - Uses `actions/setup-java@v4` (Temurin 17) and `subosito/flutter-action@v2` (Flutter `3.24.5` stable).
  - Generates `gradlew` & `gradle/wrapper/*` from a temp `flutter create` if missing, and bumps Gradle wrapper to `8.7-all.zip` (minimum for AGP `8.6.0`, which is the minimum for `compileSdk 35`).
  - Runs `flutter analyze --no-fatal-infos --no-fatal-warnings` and `flutter test` before building.
  - Builds `flutter build apk --debug --target-platform android-arm64` and uploads artifact `agy-go-debug-apk`.
  - Artifact download note: `gh run download` frequently hits TLS/IPv6 stalls on mobile networks; fetching the signed artifact URL via `gh api` + `curl -4` (forcing IPv4) is reliable.

---

## 3. Technical Architecture & Critical Constraints

### 3.1 How `agy` Runs Without Termux
- The `agy` binary (`/data/data/com.termux/files/usr/bin/agy.va39`, ~252 MB) is a **GNU/Linux ARM64 glibc executable** (`PT_INTERP: /lib/ld-linux-aarch64.so.1`), **not** an Android NDK binary. (The 21 KB `/usr/bin/agy` is just a Termux NDK launcher.)
- **Target SDK 28**: `android/app/build.gradle` sets `targetSdk = 28` (`compileSdk = 35`, `minSdk = 26`, `abiFilters "arm64-v8a"`) so Android allows `execve()` on binaries stored in `filesDir`.
- **Bundled glibc (`android/app/src/main/assets/glibc/`)**:
  - Contains 9 files (~4.1 MB): `ld-linux-aarch64.so.1`, `libc.so.6`, `libm.so.6`, `libpthread.so.0`, `libdl.so.2`, `librt.so.1`, `libresolv.so.2`, `libnss_files.so.2`, `libnss_dns.so.2`.
  - **Binary-patched paths**: Termux's glibc originally hardcoded `/data/data/com.termux/files/usr/glibc/etc` (41 bytes), which is inaccessible from `com.agygo.agy_go`'s sandbox and caused `lookup localhost: Temporary failure in name resolution`. `ld-linux-aarch64.so.1`, `libc.so.6`, and `libresolv.so.2` in `assets/glibc/` were patched in-place to `/data/data/com.agygo.agy_go/files/glibc_e` (exact 41-byte length).
  - `MainActivity.kt` (`ensureGlibc()`, versioned via marker `.v2`) extracts `assets/glibc/*` to `filesDir/glibc/`, sets `+x` on `ld-linux-aarch64.so.1`, and writes `filesDir/glibc_e/{hosts,resolv.conf,nsswitch.conf}`.
- **Bundled TLS Certs (`android/app/src/main/assets/tls/cert.pem`)**: Extracted to `filesDir/tls/cert.pem` (`SSL_CERT_FILE`).
- **Required Env Vars** (`MainActivity.kt` `buildEnv`):
  - `HOME = filesDir`
  - `TMPDIR = cacheDir`
  - `ANTIGRAVITY_APP_DATA_DIR = filesDir/.gemini/antigravity-cli`
  - `LD_LIBRARY_PATH = filesDir/glibc`
  - `GODEBUG = netdns=cgo` (critical: Go's pure-Go DNS resolver fails on Android with `[::1]:53 connection refused`)
  - `SSL_CERT_FILE = filesDir/tls/cert.pem`
  - `SSL_CERT_DIR = /system/etc/security/cacerts`
  - `PATH = filesDir/bin:/system/bin:/system/xbin`
- **Invocation**: `ld-linux-aarch64.so.1 --library-path <glibcDir> <filesDir>/bin/agy <args...>`
- **Important**: Always call `proc.outputStream.close()` in `runOnce` and `startTurn` so `agy` does not block waiting on stdin.

### 3.2 `agy` CLI Protocols & Flags
- **Streaming turn**: `agy -p <prompt> --output-format stream-json --mode <mode> --add-dir <cacheDir>` (plus optional `--model`, `--effort`, `--conversation`, `--dangerously-skip-permissions`).
- **NDJSON `stream-json` schema** (parsed in `lib/agy_bridge.dart` `parseStreamLine`):
  - `{"event":"init","conversation_id":"..."}`
  - `{"event":"step_update","step_update":{"conversation_id":"...","state":"ACTIVE|DONE","step_type":"agent_response|...","text_delta":"..."}}`
  - `{"event":"result","result":{"conversation_id":"...","status":"SUCCESS|ERROR","response":"...","error":"..."}}`
- **Model & Effort rules**:
  - `agy models` returns 10 models (`gemini-4-hydrogen-{high,xhigh,medium,low}`, `gemini-3.8-flash-{high,medium,low}`, `claude-sonnet-4-6`, `claude-opus-4-6-thinking`, `gpt-oss-120b-medium`).
  - Models ending in `-(low|medium|high|xhigh)` **reject** `--effort` (`--effort is not supported for model ...`), so `lib/main.dart` forces `effort: 'auto'` (omits `--effort`) for those models.
- **In-app Google OAuth (`lib/google_oauth.dart`, used by `_startGoogleLogin`)**:
  - **`agy -p "hi"` does NOT start a login** — it prints `Error: authentication required. Run 'agy.va39' to log in, then retry.` Login lives only in the interactive TUI (bubbletea, needs a PTY Android can't provide).
  - So the app replicates agy's exact OAuth flow in-app: PKCE + hosted redirect `https://antigravity.google/oauth-callback` (out-of-band code paste), same client/secret/scope as agy.
  - `_bridge.startLogin`/`submitAuthCode` are now unused (kept in native for reference).
  - After a successful exchange, the token is imported to `filesDir/.gemini/antigravity-cli/antigravity-oauth-token` via `importToken`.

---

## 4. Implemented Features & File Map
- **`android/app/src/main/kotlin/com/agygo/agy_go/MainActivity.kt`**:
  - `MethodChannel("com.agygo.agy_go/methods")`: `checkStatus`, `importBinary`, `importToken`, `downloadBinary` (supports redirects + `.gz` via `GZIPInputStream`), `runOnce`, `startTurn`, `stopTurn`, `startLogin`, `submitAuthCode`.
  - `EventChannel("com.agygo.agy_go/events")`: `stdout`, `stderr`, `done`, `error`, `dl_progress`, `dl_done`, `auth_url`, `auth_log`, `auth_done`.
- **`android/app/src/main/kotlin/com/agygo/agy_go/AgyForegroundService.kt`**: Keeps `agy` alive in background during turns.
- **`android/app/src/main/res/drawable/ic_launcher_{foreground,background}.xml` & `mipmap-anydpi-v26/ic_launcher*.xml`**: Official Antigravity silhouette vector adaptive icon with 4-color Google radial gradients on `#0D1117`.
- **`lib/agy_bridge.dart`**: `AgyBridge`, `AgyStatus`, `AgyModel`, `AgyConversation`, `AgyPlugin`, `parseStreamLine`, `parseModelsOutput`, `parseConversationsOutput`, `parsePluginsOutput`.
- **`lib/google_oauth.dart`**: in-app Google OAuth (PKCE + hosted `antigravity.google/oauth-callback` code paste) — writes the agy `antigravity-oauth-token` file.
- **`lib/main.dart`**:
  - **Setup Screen** (glass cards): Binary download/import, Google OAuth login/import, Android storage permission status (`_hasStoragePerm`).
  - **Main Chat Screen** (`dsh-go` style): Floating top bar (drawer, session/workspace pill, model+effort pill, new chat), 2×2 quick-action grid, collapsible tool-step logs, `stderr` fallback on empty output, local chat history persistence (`filesDir/chat_history/<id>.json`), multi-file attachment (`+`), `/` slash-command picker.
  - **Drawer**: Searchable session list (resume + delete via `agy conversations clean --yes <id>`), workspace picker, **Skills & Plugins** manager (create/import `SKILL.md` + `agy plugin install/enable/disable/uninstall`), **Export Chat (.md)** to `/sdcard/Download/`.
- **`test/stream_parser_test.dart`**: Unit tests for `parseStreamLine`, `parseModelsOutput`, and `parseConversationsOutput`.
- **`test/google_oauth_test.dart`**: Unit test for the OAuth auth-URL / PKCE construction.

---

## 5. Known Pitfalls & Current State
- **Markdown `builders: {'pre': ...}` crash**: Removed from `MarkdownBody` because overriding `'pre'` in `flutter_markdown: ^0.7.3` triggers `_inlines.isEmpty` assertion failure. If per-code-block Copy is re-added later, avoid `'pre'` in `builders` (or test thoroughly with `flutter test` / widget tests).
- **Build/robustness fixes applied (uncommitted)**:
  - `android/settings.gradle`: AGP `8.3.2` → `8.6.0` (minimum for `compileSdk 35`); CI bumps Gradle wrapper to `8.7`.
  - `.github/workflows/build.yml`: runs `flutter analyze` + `flutter test` before building.
  - `MainActivity.kt` `ensureGlibc()` creates `filesDir/bin/bash` (prefers a ROM bash, else `/system/bin/sh`) so `agy`'s `run_command` finds `bash`.
  - `MainActivity.kt` `downloadBinary` detects gzip by magic bytes (`0x1f 0x8b`) instead of the URL extension, so redirects/query strings still extract.
  - Dart: guarded `_isRunning` when `startTurn` throws, sequential init loads (one `agy` at a time), reset `_authInProgress` after the login dialog, and set a title for new chats.
  - **Login fixed**: `agy -p` never triggers auth (it errors `authentication required`); login is TUI-only. Replaced the broken native `startLogin`/`submitAuthCode` flow with `lib/google_oauth.dart` (replicates agy's PKCE + hosted-callback OAuth and writes the token file).
- **Immediate next steps**:
  1. Commit & push, then trigger GitHub Actions; verify `flutter analyze`/`flutter test` pass and the APK builds.
  2. Test in-app Google login on device (browser → paste code) and confirm agy authenticates.
  3. Test `run_command` inside `agy-go` on device (e.g. `cek isi /storage/emulated/0/backups`).
  4. If bash-only shell features still fail, bundle a real ARM64 `bash` in assets and point the shim at it.

---

## 6. GitHub, Git Config & Artifact Download
- **Repository**: `https://github.com/Rizkygamers/agy-go` (private, default branch `main`).
- **GitHub CLI (`gh`)**: Authenticated in Termux as `Rizkygamers` (with `repo` and `workflow` scopes).
- **Local git identity** (already set in `.git/config`): `user.name = "Rizkygamers"`, `user.email = "Rizkygamers@users.noreply.github.com"`.
- **Reliable APK download from Termux**: Avoid `gh run watch` / `gh run download` if mobile network drops IPv6/TLS connections. Instead, poll with a timer, then fetch the artifact redirect URL via `gh api` / `curl -4` and extract `app-debug.apk` to `/sdcard/Download/agy-go-debug.apk`.

