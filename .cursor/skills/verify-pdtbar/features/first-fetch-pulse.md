# First fetch and pulse

The user is connected to PDT (browser sign-in or pasted token) and launches PDTBar. The app checks the connection, shows `Fetching portfolio`, reads holdings from the PDT REST API, writes a local snapshot, renders the pulse menu, and then fills details in the background.

Proof that it works: `<app-support>/pdtbar/state/latest-portfolio-snapshot.json` is written in isolated state with open holdings and as-of `2026-06-22`. The app stays running and the fixture sentinel stays empty. With AX granted, the opened menu contains the pulse identifiers (`pdtbar.section.pulse` and its first attention or `All quiet` row). A scenario whose required holdings request fails writes no snapshot and shows `Could not fetch portfolio` with `Try again`.

## Sub-features

- Cold first fetch, with the snapshot published only after a complete fetch.
- A failed required holdings request (503 after every retry), which blocks publication.
- Returning launch, where the cached pulse stays visible during refresh and is replaced only on success.
- Progressive background detail fill (`Filling details`, `Step 1/6: Base holdings`), plus `Details fill failed` / `Fill details again`, and `Details partially filled` when only optional details failed. The last step reads `/v1/portfolio/performance`, then `/v1/portfolio/gains` when PDT returns portfolio bounds (#330). The summary card's `CAGR` and `Total gain` come only from that step and are never carried from the prior snapshot.

## How to get to it (user POV)

Launch PDTBar, wait for the status icon to stop showing fetch progress, then click the menu bar icon. The pulse sits right under the portfolio summary row at the top of the menu.

## Driving it with pdtbar-smoke

```bash
swift build --product pdtbar
OUT=.build/verify-pdtbar/first-fetch-$(date +%Y%m%d-%H%M%S)
swift run pdtbar-smoke scripted-first-fetch --artifacts "$OUT/evidence" --app-support-dir "$OUT/smoke-app-support"
```

Read `$OUT/evidence/pdtbar-scripted-first-fetch-proof.json`. Pass requires `successHoldingsRequests: 2` (the first fetch and the background detail refresh), `successSnapshotWritten: true`, `successSnapshotAsOf: 2026-06-22`, `successOpenHoldingCount > 0`, `failureHoldingsRequests: 3` (every retry), `failureSnapshotWritten: false`, `failureReported: true`, empty `successEvidence.violations` and `failureEvidence.violations`, and `processStillRunning: true` and `fixtureSentinelEmpty: true` under both `success` and `failure`. When `accessibilityChecked: true`, `successPulseMenu.visible` and `failureMenu.visible` must be true, with the identifiers in `pdtbar-scripted-first-fetch-{success,failure}-ax.json`. The pulse check needs every row of the summary, pulse, allocation, income, Big movers, and Data sections, not just the pulse. With `--no-menu-checks` the menu is never opened. The report then passes with `accessibilityChecked: false`, which proves the fetch and snapshot but not the menu.

Related scenarios: `ready-launch` (a connected browser session straight to the pulse, prompt-free) and `scripted-returning-launch` (a seeded snapshot stays visible during the background refresh and survives a failed one; its `refreshEvidence.events` are `check` plus ten requests, ending with `/v1/portfolio/performance` and `/v1/portfolio/gains`). The second is prompt-free only with `--no-menu-checks`.

## Visual proof

For PR proof, run `Scripts/verify_pdtbar.sh can-capture` first and skip on exit 3. The smokes launch their own app, so capture a fixture run that shows the end state of a first fetch. Take a screenshot. The pulse is static.

```bash
RUN=$(Scripts/verify_pdtbar.sh launch docs/pdt/fixtures/concentration-pressure.json | sed -n 's/^ready: //p')
Scripts/verify_pdtbar.sh capture screenshot "$RUN" pulse-menu
Scripts/verify_pdtbar.sh stop "$RUN"
```

The image must show the status item and the open menu with the portfolio summary row on top, then `Pulse` and its attention rows. It shows the fixture pulse, not a scripted first fetch. Label it that way.

## Sync failure states (#191)

`docs/pdt/fixtures/scripted/sync-failure-*.json` script each failure state for `Scripts/verify_pdtbar.sh launch-scripted <script> [seed]`: `first-fetch-429` and `first-fetch-503` (no seed) show `Could not fetch portfolio` with the failure and its next action; `optional-401` and `optional-paused` (seed with any fixture launch's `snapshots/latest-portfolio-snapshot.json`) commit fresh holdings, then show `Reconnect to PDT` or `PDT access paused` over the pulse; `base-401` (seeded) shows the reconnect screen with Data health > Diagnostics still present. Prove that last one with `.build/debug/pdtbar-capture walk --pid <pid> --plan sync-failure-reconnect --fixture "$(cat $RUN/fixture)" --out-dir $RUN/evidence/menu-walk`. The walk needs Accessibility and takes screenshots, so it is opt-in. Give each launch about 3 seconds after `ready` for the scripted replies to finish. Without pixels, `Scripts/verify_pdtbar.sh doctor <run>` prints the event log. `first-fetch-429` makes one holdings request, `first-fetch-503` makes three, `optional-*` add `request /v1/portfolio/distributions`, and `app.log` names the failure. No script answers performance or gains: `optional-*` end the sync first, so their saved snapshot has no performance and the card drops the seed's `CAGR` and `Total gain`; `base-401` keeps the seed. `refresh-failure-503.json` (seeded) scripts a failed background refresh over a cached pulse.

## Gotchas

- The smoke scripts PDT at the app's connection boundary (`--scripted-pdt`). It does not prove live PDT reachability, and live PDT is never driven without the user.
- `scripted-returning-launch` falls back to a full-screen `screencapture` when AX is granted. Treat it as opt-in.
- After a successful first fetch the app starts a background detail refresh, which also requests holdings. The success launch scripts only one reply, so the second request fails as unscripted and logs `background refresh failed`. The pulse stays, with `Details fill failed` above it. The refresh stops before performance, so the summary card shows only `Total portfolio value`.
- With AX granted, the smoke visibly opens and closes the real menu on the current display.
