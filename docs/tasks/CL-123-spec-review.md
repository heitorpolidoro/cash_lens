VERDICT: APPROVED

Review mode: full review (round 1, the dispatch listed no earlier blocking findings).

## What was checked

- **Completeness against the justification:** the spec covers all four requests: (1) scroll to the end on every new line, (2) open at the last line when the screen is opened or reconnects mid-run (the `Runner.snapshot` lines re-inserted by `assign_ml_run/2`, handled in `mounted`), (3) sticky-bottom while the user reads, and (4) pt-br UI text (`Ir para a última linha`). It also picks a hook approach and says why: a standalone module instead of a colocated hook, so `node:test` can run it. This matches `money_mask.js` / `money_mask.test.mjs` and the `test.js` alias in `mix.exs` (`node --test "assets/**/*.test.mjs"`).
- **Code reality:** `#ml-progress-log` in `mercado_livre_card.ex` is `phx-update="stream"` under `:if={@line_count > 0}`, as the spec says. `MoneyMask` is imported and registered in `assets/js/app.js`, and `SidebarToggle` re-asserts its state on `updated`, as the spec cites. The spec correctly notes that stream inserts need a `childList` observer and that the `hidden` attribute on the button must survive patches. The card re-renders on every line because `@line_count` changes, so this matters.
- **Ambiguity:** no blocking ambiguity. The at-end tolerance is "about 24px", and the mock uses 24. The "following" state is decided before content grows. Button visibility has two acceptable mechanisms, and both give the same observable result.
- **Behavior registry:** the `## Behavior changes` section is present and adds one line to "Imports and parsers". It contradicts none of the existing area lines (CL-92 line 14 only says the screen streams progress).
- **Mock:** `docs/tasks/CL-123-mock.html` shows following, reading with the button shown, the jump click, and the reopen-mid-run case. The script uses `document.getElementById` throughout, with no bare-id globals.
- **Criteria links:** AC-1 links to TC-1 and TC-2. AC-2 links to TC-3. AC-3 links to TC-4 and TC-5. Every TC links to exactly one existing AC, no id repeats, and every TC is mechanically verifiable.
- **Global rule check:** the hook is applied only to `#ml-progress-log`. No CSP, middleware or other global is changed.
- **expected_results:** 6 single-sentence, verifiable results, each produced by the spec's scope. The three browser results can be checked by hand with the `≈` tolerance the spec defines. `operator_expected_results` is empty.
- **Scope:** one small PR-sized deliverable (2 SP). English throughout.

## Blocking Findings

None.

## Suggestions

- Node has no `MutationObserver` and no DOM. The hook should take its observer through an injectable seam, or `stick_to_bottom.test.mjs` should install a minimal global stub, so TC-1/TC-4 can drive "content grows" without jsdom. Adding jsdom would be a new dependency, which the spec does not list.
- Existing test line 211 (`refute has_element?(view, "#ml-progress-log", "Erro")`) stays valid because the button is a sibling of the log, not a child. Keep it outside `#ml-progress-log`, as the spec already says, or the stream container would hold a non-stream child.
- Consider giving the jump button `phx-update="ignore"` or `JS.ignore_attributes(["hidden"])` explicitly in the implementation, so the "hidden after every patch" risk is closed declaratively rather than by re-asserting.
