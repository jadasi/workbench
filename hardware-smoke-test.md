# Work Bench hardware smoke test — Pixel 10

Date: 2026-12-17
Machine: this build host (macOS, arm64)
Repo: aaronrau/workbench @ `fab75d870d523e228c9332f4879d0e47fc903f62` (2026-12-12)
Phone: Pixel 10, serial <android-serial>, Android 17
Glasses: Even Realities G2 (firmware version recorded by user: 2.5.0.14)

## Build

- Flutter 3.50.3 stable / Dart 3.14.3 (upgraded from 3.35.3/3.9.2 on this host;
  pubspec requires Dart ^3.11.1)
- Android build number bumped 1.0.0+196 → 1.0.0+197 per repo policy (uncommitted)
- APK: build/app/outputs/flutter-apk/app-debug.apk — the installer's default is
  `flutter build apk --debug --target-platform android-arm64` (not --release).
  Note: Gemma correction qualification per AGENTS.md requires a release build;
  this debug build is for the first hardware smoke test.
- Models verified by SHA-256 before install: parakeet-0.6b, parakeet-110m,
  diarization (titanet + segmentation), Gemma 4 E4B parts 000–003 — all OK.
- Speech assets fetched: whisper-tiny.en + silero_vad (verified hashes).
- Local fix on branch `local/build-fixes`: tool/fetch_speech_models.sh now
  fetches `silero_vad_v4.onnx` (upstream replaced the unversioned asset; the
  v4 asset is byte-identical to the pinned hash a35ebf52…).
- Tests: `flutter test` → 483 passed, 5 failed. All 5 failures are in
  test/voice_websocket_connections_test.dart and are environmental: they bind
  mock servers and connect via 127.0.0.2/127.0.0.3, and this host drops all
  loopback traffic except 127.0.0.1 (verified: ping 127.0.0.2 = 100% loss;
  minimal Dart repro: 127.0.0.1 OK in 108ms, .2/.3 hang). No code impact —
  the phone connects to real addresses (Tailscale IP or adb reverse).

## Agent connection

- Target: Hermes host <hermes-host-ip>:8787, path /ws, Authorization: Bearer, agent `Hermes`
- Tailscale verified from the Pixel: phone tailnet IP <phone-tailnet-ip>,
  `ping <hermes-host-ip>` = 0% loss (~60–140 ms). Route <hermes-host-ip>/32 → tun0 present.
- As of 2026-12-17 ~10:40 MST, TCP 8787 on the Hermes host refuses connections
  (plugin not live yet). Fallback: tool/mock_voice_websocket_server.dart via
  `adb reverse tcp:8787 tcp:8787` with host 127.0.0.1, MOCK_AGENTS=Hermes.
- Secret entry: user types token directly into the app; never logged, never in chat.

## Build fixes applied (branch local/build-fixes, all uncommitted)

1. pubspec.yaml: build number 1.0.0+196 → +197 (repo policy).
2. tool/fetch_speech_models.sh: silero_vad.onnx → silero_vad_v4.onnx (upstream
   replaced the unversioned asset; v4 matches the pinned hash exactly).
3. android/gradle/wrapper/gradle-wrapper.properties: Gradle 8.14.0 → 9.3.1
   (Flutter 3.50.3 minimum).
4. android/settings.gradle.kts: AGP 8.11.1 → 9.1.1, Kotlin 2.2.20 → 2.4.20
   (Flutter 3.50.3 template versions; AGP 9.1.1 ↔ Gradle ≥9.3.1 per Flutter's
   compatibility map).
5. android/app/build.gradle.kts: migrated `kotlinOptions` → top-level
   `kotlin { compilerOptions { jvmTarget = JVM_17 } }` (AGP 9 hard-errors the
   old DSL); compileSdk pinned to 37 (reactive_ble_mobile 5.6.0 AAR metadata
   requires ≥37; Flutter 3.50 default is 36; android-37.0 platform installed).
6. pubspec.lock: flutter_reactive_ble 5.5.0 → 5.6.0 (within the repo's own
   `^5.5.0` constraint; 5.6.0 fixes the compileSdk 33 issue upstream).
7. analysis_options.yaml + ios xcconfigs + ios/Podfile + gradle.properties:
   regenerated/modified by `flutter pub get` and the Flutter migrator under
   Flutter 3.50.3 (tooling side effects, not edits; migrator added
   `android.builtInKotlin=false` and `android.newDsl=false` to keep the old
   Gradle DSL working during the AGP 9 transition).
8. tool/mock_voice_websocket_server.dart: added env-gated proactive push
   (`MOCK_PROACTIVE_MESSAGE`, `MOCK_PROACTIVE_DELAY_MS`, default off) so the
   unsolicited-inbound checklist item can be validated without real Hermes.

Known non-fatal warnings: app applies KGP explicitly and
shared_preferences_android applies KGP — Flutter warns these will break in a
future Flutter version ("built-in Kotlin" migration). Not blocking now.

## Checklist

- [x] Both lenses connect; R1 pairs if user has one — both lenses connected;
      user has no R1 ring.
- [x] Audio pulse responds to speech; `Queued:` transcripts appear
- [x] "Hey Hermes, what time is it?" → `Sending:` → `Sent:` → `Received: …`
      (mock variant; real Hermes pending plugin go-live)
- [x] Safety boundary: non-wake-word speech ("This is the second/third …
      voice test") transcribed and saved but `routed=false
      reason=no_wake_word`; raw preserved, never reaches the agent.
- [x] Double-tap returns an update (`summary.request`) — 2026-12-17
      ~10:59 MST: double_tap decoded via systemEvent, `summary_requested`,
      mock `summary.result` received (35 chars), saved, displayed on G2,
      visualizer restored. Transient "Update / Requesting" status shown
      first, then superseded by the summary.
- [x] Proactive message from Hermes appears unprompted — mock variant
      verified 2026-12-17 ~11:01 MST: extended tool/mock_voice_websocket_server.dart
      with env-gated `MOCK_PROACTIVE_MESSAGE`/`MOCK_PROACTIVE_DELAY_MS`
      (one-shot unsolicited `message.progress`, no request_id; local-branch
      change, listed below). App reconnected after mock restart, received the
      push, saved it, and displayed it on the G2 unprompted. Real Hermes
      variant pending plugin go-live.
- [x] Screen locked 15+ min: page, audio, WebSocket survive — 2 h 32 min on
      battery with unbroken capture sequence; no crash; exemption held.
- [x] Battery drain per hour (glasses + Pixel) with continuous mic — Pixel
      ~7.1 %/h, G2 ~11.7 %/h (see endurance results).
- [ ] Stock Even app reconnects normally afterwards (reversibility)

## Results

### Install (2026-12-17)

- Installer exit 0 with GNU coreutils in PATH. Note: the machine's
  `/sbin/sha256sum` does not support `--status` and its `--check` exits 0 even
  on mismatch, so all hash verification was rerun with GNU coreutils 9.12
  (`/opt/homebrew/opt/coreutils/libexec/gnubin`) — all models verified OK.
- APK installed: versionCode=197, versionName=1.0.0, minSdk=27, targetSdk=36,
  compileSdk=37, platform 17 — matches pubspec bump.
- Models staged app-private via run-as (no root): cohere-transcribe-2-nano,
  parakeet-0.6b, parakeet-110m, diarization (titanet+segmentation),
  Gemma 4 E4B (3,659,530,240 bytes, verified).
- Permissions granted via adb: BLUETOOTH_SCAN, BLUETOOTH_CONNECT,
  RECORD_AUDIO, POST_NOTIFICATIONS; deviceidle whitelist added.
  (If the app prompts for Nearby devices in-app, accept there too.)
- Work Bench launched and is the resumed foreground activity (PID observed).
- Tailscale: connected on the Pixel (<phone-tailnet-ip>); <hermes-host-ip> reachable
  (0% loss); TCP 8787 on the Hermes host refused at ~10:40 MST (plugin not
  live yet).
- Phone-side validation rig ready: tool/mock_voice_websocket_server.dart on
  this Mac (MOCK_AGENTS=Hermes, MOCK_TOKEN=synthetic-mock-token),
  `adb reverse tcp:8787 tcp:8787` registered, mock answers
  `connection.ready agents=[Hermes]` (verified locally).

### Voice end-to-end (2026-12-17 ~10:57 MST, mock agent)

Phrases spoken through the G2 mics; all observed in structured logs:

1. "This is the second test." / "This is the third, third and final voice
   test." (no wake word): VAD → STT FINAL → `correction_skipped
   reason=no_wake_word` → `raw_fallback` → `saved routed=false`. Raw
   transcripts preserved, agent never contacted. Safety boundary holds.
2. "Hey Hermes, what time is it?":
   - VAD speech_started (pre-roll 2000 ms) → speech_ended → STT queued.
   - STT: cohere-transcribe-2-nano, provider=cpu, audio 5650 ms,
     decode 514 ms, total 522 ms. FINAL transcript exact.
   - VoiceRoute: `awaiting_correction source=wake_word terms=2`.
   - Correction: gemma-4-e4b-it, provider=gpu, engine_load 25 714 ms (cold
     start), inference 8 820 ms, pipeline_total 35 230 ms. Corrected text
     kept the agent name and dropped the filler; router matched `Hermes`
     as a complete phrase and sent the 16-char remainder ("What time is
     it?").
   - WebSocket: mock logged `signal_received characters=16`; app logged
     `message_exported` (atomic app-private save), `sent routed=true
     source=spoken_invocation`, G2 status `sending → sent`.
   - Inbound: mock progress message saved (`received_saved`, 40 chars),
     G2 status `received_deferred → received_queued → received_displayed`.
   - Conversation (diarization) worker queued in parallel and released when
     idle (`capture=unaffected transcription=unaffected`) — isolation holds.
   - Note: Gemma correction ran with provider=gpu on this Pixel 10. Per
     AGENTS.md, GPU qualification for Gemma 4 E4B / LiteRT-LM 0.14.0 is only
     established for the RedMagic family; this device's gpu attribution is
     observed but not yet qualified. CPU fallback path is the safe default
     if this matters for the release gate.
- Timing observation: first correction pays a ~25.7 s cold engine load;
  subsequent corrections in the same session should be much faster.
- Mock limitation: tool/mock_voice_websocket_server.dart is reactive only
  (message.send ack + progress, summary.request result). The proactive-
  message checklist item needs the real Hermes or a mock extension.

### Endurance test results (2026-12-17, window ~11:02–13:34 MST)

Screen-lock + continuous-capture endurance, ~2 h 32 min on battery (user
monitored, phone unplugged ~11:02, plugged back in ~13:33):

- **Capture continuity: PASS.** Sequence counter ran unbroken from 506
  (10:55:35) to 192 868 (13:34:41) at ~20.1 seq/s — 2 h 39 min with no
  resets and no gaps, spanning the locked-screen period.
- **App stability: PASS.** Same process (PID 14083) since 10:39 — no crash
  or restart in ~2 h 55 min. Battery-optimisation exemption held.
- **Pixel battery:** 45% → 27% over ~2 h 32 min ≈ **7.1 %/hour**
  (includes brief user interaction for the Hermes switch). 36.7 °C,
  thermal status 0 (none), no throttling.
- **G2 battery:** 100% → 69% over ~2 h 39 min ≈ **11.7 %/hour** with
  continuous mic + BLE.
- **Work Bench process:** PSS ~2.1 GB, RSS ~1.5 GB, swap PSS ~662 MB,
  CPU 65% of one core while foregrounded (132 min cumulative CPU). System
  MemAvailable was low (~325 MB / 11.2 GB); the optional conversation worker
  was released under memory pressure earlier (10:50) exactly as designed —
  capture/transcription unaffected. Gemma process idle-released (normal).
- **Real-world safety boundary:** ambient conversation picked up by the mics
  at 13:32–13:33 (three segments) was transcribed and saved locally but
  `routed=false reason=no_wake_word` every time — agent never contacted.
- Hermes switch to the real endpoint completed by user ~13:30 (endpoint
  config change + token typed in-app). End-to-end phrase validation against
  the real agent still to be confirmed.

### Pending user steps

- [x] Record G2 firmware version shown in the stock Even app: **2.5.0.14**
      (matches baseline; no update accepted).
- [x] Stock Even app released: force-stop alone was not enough (system-resident
      `EvNLService` restarts it), so `pm disable-user --user 0 com.even.sg`
      was used. Re-enable later with
      `adb shell pm enable com.even.sg`. Note: Android Auto
      (`com.google.android.projection.gearhead`) is also associated with the
      glasses bonds; watch for it grabbing the connection.
- [x] Tap **Connect devices** in Work Bench (glasses BLE).
- [x] G2 connected (2026-12-17 ~10:55 MST): scan found 1 G2 pair candidate;
      both lenses connected (MTU 247), auth secure=true on both, battery 100%,
      protocol session ready, capture streaming ~100 frames/s (~32 kbit/s).
      G2 display shows Work Bench visualizer dot. R1 ring: not present.
- [x] Work Bench → Tools → Agent connection → add: host 127.0.0.1, port 8787,
      path /ws, auth Authorization: Bearer, token `synthetic-mock-token`
      (synthetic, mock only), agent name `Hermes`. Status dot should go green
      on connection.ready. — user confirmed connected (~10:54 MST,
      `state=saved connections=1 agents=1`).
- [ ] Run the checklist below against the mock; repeat against the real Hermes
      endpoint (<hermes-host-ip>:8787 + real token typed in-app) when the plugin
      goes live.