---
name: verify-pdtbar
description: "Drive and prove the PDTBar macOS menu bar app (status item + pulse menu) from a fresh build without macOS permission prompts. Use when verifying a PDTBar launch, PDT connection or sign-in, first-fetch, pulse, menu, or settings change, or when collecting PR proof."
---

# Verify PDTBar

PDTBar is a menu-bar-only macOS app (`LSUIElement`, no Dock icon, no window at launch). The surface a user touches is the status item (`pdtbar.status`) and its menu. The Settings window is secondary. Engine logic lives in `PDTBarCore`; the app renders `MenuDescriptor`s. Every menu row carries a stable accessibility identifier: `pdtbar.section.<id>` for sections and `pdtbar.row.<id>` for rows (for example `pdtbar.row.summary.performance` or `pdtbar.row.actions.settings`).

Feature journeys live in [features/README.md](features/README.md).

## Hard rules

- Never launch `pdtbar` without `--fixture` or `--scripted-pdt <file>`. Otherwise the app reads its PDT credential from the Keychain, can open a browser for Sign in with PDT, and calls the live PDT API. `--scripted-pdt` requires `--app-support-dir`, so a script never touches real app state.
- Never point a run at the user's real app support dir or `UserDefaults`. Always set `PDTBAR_APP_SUPPORT_DIR`, `--snapshot-dir`, and `PDTBAR_USER_DEFAULTS_SUITE` to isolated values (`Scripts/verify_pdtbar.sh` does this).
- Live PDT (`pdtbar-dev pdt-*`, `--pdt-credential-file`), Peekaboo, and any screenshot-capturing smoke are opt-in only. Do not run them unless the user asks. PDT write tools are never called. For real menu pixels, use `Scripts/verify_pdtbar.sh capture` (see Visual capture). It is the sanctioned opt-in path.
- Never kill by process name. A user may run an installed `PDTBar.app`, and other checkouts may run their own build.
- Never call `AXIsProcessTrustedWithOptions` with the prompt option, `CGRequestScreenCaptureAccess`, or `osascript`/System Events UI scripting. Those can show TCC dialogs.

## Launch

```bash
swift build --product pdtbar
Scripts/verify_pdtbar.sh launch                                        # quiet-no-pressure fixture
Scripts/verify_pdtbar.sh launch docs/pdt/fixtures/concentration-pressure.json
```

This starts `.build/debug/pdtbar --fixture <f> --snapshot-dir <run>/snapshots` with an isolated `PDTBAR_APP_SUPPORT_DIR` and a throwaway `PDTBAR_USER_DEFAULTS_SUITE`. Each launch gets a fresh, empty run dir under `.build/verify-pdtbar/<stamp>-<pid>/`, holding `pid`, `app.log`, `fixture`, `binary`, `snapshots/`, `app-support/`, `evidence/`, and `defaults-suite`.

Ready means the script printed `ready: <run-dir>`. That requires the process to be alive and `snapshots/latest-portfolio-snapshot.json` to be written, which happens after `PressureRunner` produced the descriptor the status item renders. A live PID alone is not ready. A failed launch prints `app.log`, stops the process, and exits 1.

Fixture mode never checks the PDT connection. To exercise the product path (connection check, sign-in, pasted token, first fetch, background refresh), use the scripted smokes under Drive, or keep one scripted instance running:

```bash
Scripts/verify_pdtbar.sh launch-scripted docs/pdt/fixtures/scripted/sync-failure-optional-401.json <seed-snapshot.json>
```

`launch-scripted <script.json> [seed-snapshot.json]` starts `.build/debug/pdtbar --app-support-dir <run>/app-support --scripted-pdt <run>/scripted-pdt.json`, seeding `app-support/pdtbar/state/latest-portfolio-snapshot.json` when a seed is given. The run dir adds `scripted-pdt.json` and `events.log`. Ready means the process is alive and `events.log` holds a `check`. `docs/pdt/fixtures/scripted/` holds the shipped scripts.

The smokes launch the real app with `--app-support-dir <isolated> --scripted-pdt <file>`: an in-memory credential (or the real Keychain store over a fake `SecItem` API that answers a fixed status), a scripted sign-in outcome, and scripted PDT API replies, each naming the request it answers (`{"request": "GET /v1/portfolio/holdings", "status": 200, "body": "…"}`; an unnamed request fails as unscripted). The script's `eventLog` records each `check`, `sign-in`, `token`, `disconnect`, and `request <path>`.

Two runs can coexist. Each gets its own status item and run dir. Each `pdtbar-smoke` invocation also isolates its own state under `--artifacts` / `--app-support-dir`.

Teardown: `Scripts/verify_pdtbar.sh stop <run-dir>`. See Cleanup.

## Doctor

Run this first, and again whenever anything looks off:

```bash
Scripts/verify_pdtbar.sh doctor <run-dir>
```

It is read-only. It fails unless:
- the recorded PID is alive,
- its command line is exactly this checkout's `.build/debug/pdtbar` with this run's snapshot dir,
- the binary has not been rebuilt since launch (inode and mtime recorded in `<run>/binary`), and no Swift file in `PDTBarApp`, `PDTBarAppSupport`, or `PDTBarCore` is newer than it,
- the fixture snapshot exists (fixture run), or `events.log` holds a `check` (scripted run, whose events doctor prints).

It also lists other `pdtbar`/`PDTBar.app` processes so you know not to touch them. `doctor: ok` is the only green result. On a stale build, run `stop`, then `swift build --product pdtbar`, then `launch` again.

Doctor does not check the PDT connection, and it should not. Fixture and scripted runs never use a real one.

## Drive

PDTBar has no in-process automation port. The repo's driver is `swift run pdtbar-smoke <scenario>` (`Sources/PDTBarSmoke/main.swift`). It launches the real app binary with isolated state, scripts external boundaries only, and opens the real status menu through macOS Accessibility when the calling process is already trusted. It finds elements by the `pdtbar.*` identifiers above, never by coordinates. Each scenario prints a JSON report `{name,status,detail,artifacts}`. It exits 1 only on `failed`. `skipped` means a missing permission or setup, and the `detail` field names it.

Pass `--artifacts <run-dir>/evidence` (and `--app-support-dir <run-dir>/smoke-app-support` where accepted) so proof lands in the run dir. Each scenario's flags are in its `usage` in `Sources/PDTBarSmoke/main.swift`. Most scenarios that launch the app take `--app <path>` (default `.build/debug/pdtbar`) and `--timeout <seconds>` (default 2).

Prompt-free scenarios. None of these captures the screen. They open the menu through AX only if AX is already granted, and otherwise skip that part cleanly:
- No app launch: `scripted-api-client`, `scripted-api-snapshot`, `scripted-api-auth`, `auth-measure` (scores the sign-in and connection menus from descriptors), `scripted-pulse-mark-read`, `copy-holding-identifier-action`, `fixture-proof`, `menu-polish-proof`.
- Real app launch: `scripted-first-fetch`, `scripted-setup-retry`, `scripted-sign-in`, `ready-launch`, `logged-out-launch`. Each fails if the app stops early or writes the fixture sentinel.
- `scripted-first-fetch` and `scripted-returning-launch` take `--no-menu-checks`, which `make smoke-api` passes. With it they skip the AX menu check and report `menu: not checked (TCC unreachable by design)`. That makes `scripted-returning-launch` prompt-free, because its screenshot runs only inside the menu check. The other scenarios ignore the flag.
- `make smoke-api` (`Scripts/api_smoke_matrix.sh [artifacts-dir]`, driving `pdtbar-smoke scripted-api-matrix`) runs `scripted-api-client`, `scripted-api-snapshot`, `scripted-api-auth`, `scripted-first-fetch`, and `scripted-returning-launch` in one sandbox that kills any non-loopback connection, DNS lookup, Keychain lookup, or exec of `claude`, `codex`, or `mcporter`, and blocks `tccd`, so menu checks are off. See `docs/smoke-checks.md`.
- Packaging, not driven by this skill: `app-bundle-packaging` and `packaged-app` need `./Scripts/package_app.sh`. `sandbox-probe` is the matrix's own self-test.

These are opt-in. They capture the screen (`/usr/sbin/screencapture` or Peekaboo), which can show a Screen Recording prompt or a periodic re-confirmation: `real-user-pulse`, `portfolio-summary-proof`, `portfolio-values-settings-proof`, `peekaboo`, `packaged-onboarding` (a full-screen capture whenever AX is granted, with or without `--peekaboo`), and `scripted-returning-launch` without `--no-menu-checks`, which falls back to a full-screen capture when AX is granted. So are the `verify_pdtbar.sh` commands that take pixels: `capture`, `menu-walk`, `menu-smoke`, `menu-measure`, and `auth-states`.

A `pdtbar-smoke` scenario launches its own app. It does not attach to a `verify_pdtbar.sh` instance. Use the launched instance to inspect by hand, to hand to a user, or to prove fixture-mode launch side effects.

The rendered descriptor is not a user path. Use it to read the exact identifiers a fixture produces:

```bash
swift run pdtbar-dev descriptor --fixture docs/pdt/fixtures/quiet-no-pressure.json
```

## Evidence

- Run dir: `.build/verify-pdtbar/<run>/`. It is gitignored and survives `stop`. Smoke proof JSON goes to `--artifacts`. The default is `.build/pdtbar-smoke-artifacts/`.
- Capture the action and the resulting state together. Examples: the smoke report JSON plus its proof file (`pdtbar-scripted-*-proof.json`, `*-ax.json` with the identifiers seen in the open menu), or the fixture snapshot plus `doctor` output for a manual launch.
- Verify side effects, not just exit codes. Check that snapshots were written in isolated state, that fixture sentinel dirs stayed empty, that the app was still running, and that the event log's `check` and `request` counts match.
- Read the proof. `accessibilityChecked: false` means the menu was never opened. That proves launch and state, not what the menu showed. Say so in the PR.
- Mocks are allowed only where the repo already isolates a production boundary: the scripted PDT connection (`--scripted-pdt <file>`, a `ScriptedPDTConnection` JSON) for the credential store, browser sign-in, and PDT API transport. Never use internal setters or test-only code paths as proof.
- Redaction (`docs/smoke-checks.md`): proof may carry selectors, row text, counts, booleans, and fixture names. It must never carry live holdings, values, account IDs, endpoints, or raw PDT payloads.
- PR images must be PNG uploaded to the PR so GitHub serves a `user-attachments` URL (see `AGENTS.md`). Real menu pixels come from Visual capture. A permission-free visual: `swift run pdtbar-smoke fixture-proof --output <run>/evidence/fixture-proof.svg`, then `qlmanage -t -s 1200 -o <run>/evidence <run>/evidence/fixture-proof.svg`. It is descriptor-rendered, not real menu pixels. Label it that way.

## Visual capture

Use it whenever you collect PR proof for a change the menu shows. It is opt-in tooling. It takes real pixels of the status item and its open menu from a `verify_pdtbar.sh launch` run, cropped to those windows, so a PR can carry inline PNG proof. It needs an unlocked, awake, visible screen and Screen Recording already granted to the host. It never requests either permission. It opens the menu only when Accessibility is already granted. Nothing in the app or the gate (`./Scripts/check.sh`, which CI runs) calls it.

```bash
swift build --product pdtbar && swift build --product pdtbar-capture
RUN=$(Scripts/verify_pdtbar.sh launch docs/pdt/fixtures/concentration-pressure.json | sed -n 's/^ready: //p')
Scripts/verify_pdtbar.sh can-capture                          # exit 0: yes; exit 3: no, with the first failing check
Scripts/verify_pdtbar.sh capture screenshot "$RUN" menu-open    # $RUN/evidence/menu-open.png
Scripts/verify_pdtbar.sh capture record "$RUN" menu-clip 4      # $RUN/evidence/menu-clip.mov + menu-clip-poster.png
Scripts/verify_pdtbar.sh stop "$RUN"
```

- Run `can-capture` first. On exit 3 (`can-capture: no (<check>: <detail>)`, for example CI, a locked screen, a sleeping display, the screen saver, or Screen Recording not granted), skip visual proof and say why in the PR. Do not retry or work around it.
- `capture` runs `doctor` first and refuses a stale or foreign run. `<name>` must match `^[A-Za-z0-9._-]+$`. Seconds are 1 to 30. Use at least 3, because the menu opens about 1.2 seconds into the clip and closes 0.5 seconds before the end.
- Cohesive menu walk: `Scripts/verify_pdtbar.sh menu-smoke` (or `menu-walk <run-dir>` on a `concentration-pressure` launch) opens the menu, checks every `MenuWalkPlan.cohesiveUI` selector, opens the allocation overview submenu, and writes masked PNGs plus `menu-walk.json` to `<run>/evidence/menu-walk/`. It fails, never skips, when it cannot drive or capture the menu. `menu-walk: ok` is the only green result.
- Menu height: `Scripts/verify_pdtbar.sh menu-measure <fixture.json>` (or `menu-measure --scripted <script.json> <seed-snapshot.json>`) builds, launches, writes the root menu rows to `measure.json` plus `menu.png`, then stops. Use it for small-screen fit changes (#304); `docs/pdt/fixtures/worst-case-height.json` is the tallest menu. `menu-smoke` sets `PDTBAR_MENU_SCREEN_HEIGHT=100000` so nothing folds.
- Auth states: `Scripts/verify_pdtbar.sh auth-states [out-dir]` builds `pdtbar`, `pdtbar-capture`, and `pdtbar-dev`, then captures the root menu of eight sign-in and connection states over scripted connections (`fresh`, `unentitled-signin`, `unentitled-checkagain`, `unentitled-signin-pulse`, `reconnect-expired`, `reconnect-revoked`, `disconnected`, `fetch-failed`). It needs `can-capture: yes` and Accessibility already granted. It presses rows by `pdtbar.row.<id>` through `pdtbar-capture press`. It writes `<out>/<state>.png` plus `<state>.json` (presses, events, rows). Run it on the base and on the change, then compare state by state. A row a build lacks records `pressed: false`. Details: `docs/smoke-checks.md`.
- Read the output. `menu: open` (screenshot) or `menu: opened during clip` (record) means the menu is in frame. Without Accessibility, older macOS captures only the status item (`menu: closed (accessibility not granted)`). On macOS 26 the status item lives in a Control Center window, so capture fails with a clear reason instead.
- Not blank: `blank-check: ok (lumaRange=..)` must print, and a blank, black, uniform, or transparent image exits 1. Then open the PNG with your image viewer tool and confirm it shows the status item and the expected rows. A recording is proved by its poster PNG, a frame from the clip midpoint, checked the same way.
- Redaction: fixture data only. Never capture with live portfolio data. The menu is translucent, so content behind it shows faintly, and neighboring menu bar icons are in frame. Clear the screen area under the menu first.
- PR attachment: upload the PNG to the PR body or a comment so GitHub serves a `user-attachments` URL. Do it by hand, by drag-and-drop in the GitHub web editor or with an existing upload tool. Never link `raw.githubusercontent.com` or branch URLs. A `.mov` is optional extra. The poster PNG is the inline proof.

## Cleanup

```bash
Scripts/verify_pdtbar.sh stop <run-dir>
```

`stop` re-checks that the recorded PID is this run's app before it sends TERM, and refuses otherwise. It deletes the throwaway defaults suite and `app-support/`. It keeps `snapshots/`, `evidence/`, and `app.log`. Smokes terminate their own child processes. Their isolated dirs under `--artifacts` are evidence, so leave them. Run `stop` after every failed iteration too. Delete old run dirs only when the user asks. Never use `make stop` or `Scripts/stop.sh` for a verify run, because they target the packaged app and every raw build for this checkout.

## Helpers

- `Scripts/verify_pdtbar.sh launch [fixture] | launch-scripted <script.json> [seed-snapshot.json] | doctor <run-dir> | stop <run-dir> | can-capture | capture screenshot <run-dir> <name> | capture record <run-dir> <name> <seconds> | menu-walk <run-dir> | menu-smoke | menu-measure <fixture.json> | menu-measure --scripted <script.json> <seed-snapshot.json> | auth-states [out-dir]` is executable and syntax-checked by `./Scripts/check.sh scripts`. Capture runs `.build/debug/pdtbar-capture preflight | screenshot | record | walk | measure | press` (`Sources/PDTBarCapture`). `press`, `walk`, and `measure` need Accessibility already granted. Every subcommand but `preflight` and `press` takes pixels.
- `swift run pdtbar-smoke` with no arguments prints every scenario and its flags.

Keep this skill and `features/` honest as behavior changes with `/maintain-verification-skill`, if installed, or by hand. `pdtbar-checks` (`checkVerifySkillNamesEveryCommand`) fails when a `pdtbar-smoke` scenario or flag or a `verify_pdtbar.sh` command is missing here, or when this skill runs one that does not exist. When a journey fails because a precondition is missing, record why under that feature's Gotchas. Never weaken the journey to make it pass.
