VERDICT: APPROVED

## Technical Criteria Checked
- [x] **TC-1** — verified via `mix test.js` (72/72 passing) and inspection of `assets/js/stick_to_bottom.test.mjs`: `content growing while following scrolls to scrollHeight - clientHeight` passes (`scrollHeight: 950`, `clientHeight: 200` → `scrollTop: 750`).
- [x] **TC-2** — verified via `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs` (11/11 passing): `streams progress lines while active` asserts `#ml-progress-log[phx-hook="StickToBottom"][data-scroll-button="ml-scroll-to-end"]` while streaming.
- [x] **TC-3** — verified via `mix test.js`: `mounted on an already-filled element scrolls to the end and hides the button` passes (`scrollHeight: 800`, `clientHeight: 224` → `scrollTop: 576`, `button.hidden === true`).
- [x] **TC-4** — verified via `mix test.js`: `scrolling up stops following, keeps scrollTop on new lines, and shows the jump button`, `scrolling back to the end hides the button and resumes following`, and `clicking the jump button scrolls to the end, hides it, and resumes following` all pass.
- [x] **TC-5** — verified via `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs`: `streams progress lines while active` asserts `button#ml-scroll-to-end[hidden][aria-label="Ir para a última linha"]` with text `"Ir para a última linha"` when lines exist, and `renders the card with the server-machine note` refutes `#ml-scroll-to-end` when idle.

## Product Acceptance Criteria
- **AC-1** — PASS (TC-1, TC-2)
- **AC-2** — PASS (TC-3)
- **AC-3** — PASS (TC-4, TC-5)

## Expected Results Checked
- [x] `mix test.js` passes, including the new `assets/js/stick_to_bottom.test.mjs` — verified via `mix test.js`: 72 tests, 72 passed, 0 failed (including all 12 tests in `stick_to_bottom.test.mjs`).
- [x] `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs` passes, asserting `#ml-progress-log` carries `phx-hook="StickToBottom"` — verified via `mix test`: 11 tests, 0 failures.
- [x] The same test file asserts a hidden `#ml-scroll-to-end` button labelled `Ir para a última linha` renders next to the log — verified via `mix test` and reading `test/cash_lens_web/live/import_live_mercado_livre_test.exs`.
- [x] In the browser, during a run, each new line leaves `#ml-progress-log` scrolled to its end (`scrollTop + clientHeight ≈ scrollHeight`) — verified in headless Chrome via Playwright against a throwaway Phoenix server (`http://127.0.0.1:4099/imports`) with a multi-phase stub runner:
  - After 30 initial lines: `scrollTop=352, clientHeight=224, scrollHeight=576` (`gapToBottom=0`), `#ml-scroll-to-end` hidden (`hidden=true`, `display="none"`).
  - After 10 more lines (40 total): `scrollTop=512, clientHeight=224, scrollHeight=736` (`gapToBottom=0`), button still hidden.
- [x] Reloading `/imports` mid-run shows `#ml-progress-log` already at its end — verified via `page.reload()` at 40 lines: `scrollTop=512, clientHeight=224, scrollHeight=736` (`gapToBottom=0`), button hidden (`display="none"`).
- [x] After scrolling up, new lines keep the scroll position and show `#ml-scroll-to-end`; clicking it returns to the end and hides it — verified in headless Chrome:
  - Scrolled up to `scrollTop=40`: `gapToBottom=472`, `#ml-scroll-to-end` visible (`hidden=false`, `display="flex"`).
  - 10 new lines arrived (50 total): `scrollTop` stayed at `40`, `scrollHeight=896`, button stayed visible (`display="flex"`).
  - Clicked `#ml-scroll-to-end`: jumped to `scrollTop=672` (`gapToBottom=0`), button hidden (`hidden=true`, `display="none"`).
  - 10 more lines arrived (60 total): auto-scrolled to `scrollTop=832` (`scrollHeight=1056`, `gapToBottom=0`), button stayed hidden.
  - Also verified manual scroll back to bottom from `scrollTop=60` → `scrollTop=832` hides the button (`display="none"`). Zero page errors.

### Browser E2E Path Exercised

```mermaid
stateDiagram-v2
    [*] --> Following30: "Start run (30 lines): pass"
    Following30 --> Following40: "10 new lines, gap=0: pass"
    Following40 --> Reloaded40: "Reload mid-run, gap=0: pass"
    Reloaded40 --> ScrolledUp: "Scroll to 40px, button visible: pass"
    ScrolledUp --> ScrolledUp50: "10 new lines, scrollTop=40 kept: pass"
    ScrolledUp50 --> ResumedClick: "Click button, gap=0, hidden: pass"
    ResumedClick --> Following60: "10 new lines, gap=0: pass"
    Following60 --> ManualScroll: "Scroll up then back to end, hidden: pass"
    ManualScroll --> [*]: "Run finishes, 0 console errors: pass"
```

## Registry lines checked (`Imports and parsers`)
Checked `docs/behavior.md` area `Imports and parsers` via `node scripts/behavior.js area "Imports and parsers"`:
- Mercado Livre card scraper log auto-scroll + sticky-bottom + jump button (CL-123, added by this task) — verified via `mix test.js`, `import_live_mercado_livre_test.exs`, and headless Chrome Playwright E2E.
- Mercado Livre card runner, login wait, single run per user, import summary/failure (CL-92) — verified via `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs` (11/11 passed).
- Import screen upload, pending duplicate rows, closed importable account reactivation prompt, statement format detection & ingestion (CL-102, CL-104, CL-105, CL-122) — verified via `mix test test/cash_lens_web/live/import_live_pending_test.exs test/cash_lens_web/live/import_live_test.exs test/cash_lens_web/live/import_live_upload_test.exs` (93/93 passed).
- Mercado Livre scraper order/cutoff/login/invoice behavior (CL-91, CL-103) — verified via `mix test.js` (72/72 passed).

## Registry file check
No root `package.json` with a `test:registry` script exists in this repository; skipped.

## Additional Checks
- `mix assets.build` (Tailwind v4.1.12 + esbuild) — succeeded cleanly.
- `mix format --check-formatted` — passed.
- `mix credo --strict` — 4074 mods/funs, 0 issues.

## Blocking Findings
None.

## Suggestions
None.
