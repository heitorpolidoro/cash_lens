# CL-123 — Mercado Livre extraction terminal auto-scrolls to the last line

![Mockup](CL-123-mock.html)

## Scope

The scraper output log in the Mercado Livre card on `/imports`
(`#ml-progress-log`, rendered by `CashLensWeb.ImportLive.MercadoLivreCard.card/1`,
fed by the `@streams.ml_lines` stream) follows its output:

- when the log first appears, and when the screen is opened or reconnects in the
  middle of a run (the `Runner.snapshot/1` lines re-inserted by `assign_ml_run/2`),
  it shows the last line;
- every new line scrolls the log to the end **while the user is at the end**
  ("sticky bottom");
- when the user scrolls up to read, new lines do not pull them back down; a small
  `Ir para a última linha` button appears over the bottom-right corner of the log,
  and both clicking it and scrolling back to the end resume following.

Not included: any change to the Runner, to the lines streamed or their count, to
the log's size or colours, a line limit, copying/clearing the log, or applying the
behaviour to any other screen (the hook is generic, but only this log uses it).

## Approach

**Hook.** A new standalone hook module `assets/js/stick_to_bottom.js` exports
`StickToBottom` (and a pure helper deciding whether a scroll container is at its
end, within a small tolerance of about 24px so sub-pixel rounding and the last
partly visible line still count as "at the end"). It is registered in
`assets/js/app.js` next to `MoneyMask`. It is a standalone module rather than a
colocated hook so it can be unit-tested with the project's existing `node:test`
runner (`mix test.js`, the pattern `money_mask.js` already follows); colocated
hooks are extracted at compile time and cannot be imported by that runner.

Behaviour of the hook, attached with `phx-hook="StickToBottom"` to `#ml-progress-log`:

- `mounted`: scroll to the end and mark the log as following.
- On a user scroll: following = the helper says the log is at its end.
- When lines are added (the stream inserts children into the container — the hook
  must react to child insertions themselves, not only to `updated`, since stream
  inserts are the only change; a `MutationObserver` on `childList` is the expected
  mechanism) and on `updated`: if following, scroll to the end; otherwise leave
  `scrollTop` untouched.
- The "following" state is decided **before** new content grows `scrollHeight`
  (i.e. from the last scroll position), so a burst of lines never unpins a user
  who was at the end.
- The jump button (found by the id in the log's `data-scroll-button` attribute) is
  shown only while not following; clicking it scrolls to the end and resumes
  following. Its visibility must survive server patches of the card (e.g. with
  `phx-mounted={JS.ignore_attributes(["hidden"])}` on the button, or by
  re-asserting it after every patch, as `SidebarToggle` does).
- `destroyed`: remove every listener and disconnect the observer.

```mermaid
stateDiagram-v2
    [*] --> Following: mounted (scroll to end)
    Following --> Following: new line (scroll to end)
    Following --> Reading: user scrolls up
    Reading --> Reading: new line (position kept, button shown)
    Reading --> Following: user scrolls back to end
    Reading --> Following: clicks the jump button
```

**Markup.** In `mercado_livre_card.ex`, the log is wrapped in a `relative`
container; `#ml-progress-log` gains `phx-hook="StickToBottom"` and
`data-scroll-button="ml-scroll-to-end"`; a sibling `<button id="ml-scroll-to-end"
type="button">` with the pt-br label `Ir para a última linha` (with a down-arrow
icon, `aria-label` equal to the label) is absolutely positioned at the log's
bottom-right and rendered with the `hidden` attribute. No server event and no new
assign: the whole behaviour is client-side.

**Files touched**

- `assets/js/stick_to_bottom.js` — new: the `StickToBottom` hook and the at-end helper.
- `assets/js/stick_to_bottom.test.mjs` — new: `node:test` unit tests for the helper and the hook, driven with a stub element.
- `assets/js/app.js` — import and register `StickToBottom`.
- `lib/cash_lens_web/live/import_live/mercado_livre_card.ex` — hook attribute, wrapper and the jump button.
- `test/cash_lens_web/live/import_live_mercado_livre_test.exs` — assert the hook and the button are rendered.
- `docs/behavior.md` — the added registry line below.

**Test criteria.** `mix test.js` covers the scroll logic (at-end tolerance,
follow on new content, keep position while reading, re-pin on scroll-to-end and on
button click, button visibility). `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs`
covers the markup. Manual check in the browser with a real or simulated run.

## Behavior changes

- added: Imports and parsers — The Mercado Livre card's scraper log on `/imports` scrolls to its last line when it appears and with every new line while the user is at its end; once the user scrolls up it keeps their position and offers an "Ir para a última linha" button that resumes following. (`assets/js/stick_to_bottom.js`) (CL-123)

## Acceptance Criteria

- [ ] **AC-1** — During a Mercado Livre extraction, the log always shows the newest line without the user scrolling.
- [ ] **AC-2** — Opening or reloading `/imports` in the middle of a run shows the log already at its last line.
- [ ] **AC-3** — A user who scrolls up to read earlier lines is not pulled back down by new lines, and can resume following by scrolling to the end or with the "Ir para a última linha" button.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `assets/js/stick_to_bottom.test.mjs` passes under `mix test.js`, including a case where content grows while following and `scrollTop` ends equal to `scrollHeight - clientHeight`.
- [ ] **TC-2** → AC-1 — `import_live_mercado_livre_test.exs` asserts `#ml-progress-log[phx-hook="StickToBottom"]` is rendered while the run streams lines.
- [ ] **TC-3** → AC-2 — `stick_to_bottom.test.mjs` has a case where `mounted` on an already-filled stub element leaves it scrolled to the end.
- [ ] **TC-4** → AC-3 — `stick_to_bottom.test.mjs` has cases where, after a user scroll away from the end, growing content leaves `scrollTop` unchanged and the jump button visible; and where scrolling back to the end, or clicking the button, scrolls to the end and hides the button again.
- [ ] **TC-5** → AC-3 — `import_live_mercado_livre_test.exs` asserts `#ml-scroll-to-end` is rendered with the `hidden` attribute and the text `Ir para a última linha` while the log has lines.

## Expected Results

- [ ] `mix test.js` passes, including the new `assets/js/stick_to_bottom.test.mjs`.
- [ ] `mix test test/cash_lens_web/live/import_live_mercado_livre_test.exs` passes, asserting `#ml-progress-log` carries `phx-hook="StickToBottom"`.
- [ ] The same test file asserts a hidden `#ml-scroll-to-end` button labelled `Ir para a última linha` renders next to the log.
- [ ] In the browser, during a run, each new line leaves `#ml-progress-log` scrolled to its end (`scrollTop + clientHeight ≈ scrollHeight`).
- [ ] Reloading `/imports` mid-run shows `#ml-progress-log` already at its end.
- [ ] After scrolling up, new lines keep the scroll position and show `#ml-scroll-to-end`; clicking it returns to the end and hides it.

## Out of Scope

- Any change to `CashLens.MercadoLivre.Runner`, the lines it emits, or the stream's size.
- A cap on the number of log lines, copy/clear actions, or resizing the log.
- Using the hook on other screens.
