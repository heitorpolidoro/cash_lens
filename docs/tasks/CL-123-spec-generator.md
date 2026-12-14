# CL-123 — spec-generator report

## Output
- Spec: `docs/tasks/CL-123-spec.md`
- Mock: `docs/tasks/CL-123-mock.html` (interactive: "Simular execução" streams lines; "Reabrir no meio" simulates a mid-run snapshot; scrolling up shows the jump button)
- Verdict: SPEC_READY, 2 story points. No operator questions open; none asked.

## Evidence
- `mercado_livre_card.ex:168-174`: `#ml-progress-log` is a `phx-update="stream"` container, `max-h-56 overflow-y-auto`, no hook — nothing scrolls it.
- `import_live/index.ex:725-734, 962-984`: the snapshot is applied only on the connected mount via `assign_ml_run/2` (stream reset + re-insert); the log sits behind `:if={@line_count > 0}`, so the hook's `mounted` runs once lines exist — scrolling to the end in `mounted` covers AC-2.
- `assets/js/app.js`: colocated hooks are imported but none exist in `lib/`; all hooks live in app.js; `MoneyMask` is a standalone module tested by `assets/js/money_mask.test.mjs` through `mix test.js` (`node --test "assets/**/*.test.mjs"`, mix.exs:117). The spec picks the same standalone-module pattern over a colocated hook for testability (the justification only suggested colocated; "o spec decide").
- `AssistantPanel.scrollToBottom` is an existing unconditional scroll-to-bottom; this task adds the sticky behaviour the operator asked for as "desejável".
- phoenix_live_view 1.1.24 → `JS.ignore_attributes/1` is available to keep the hook-owned `hidden` attribute of the jump button across patches.

## Decisions
- Sticky-bottom included (operator marked it desirable), with a pt-br "Ir para a última linha" button so a reader who scrolled up sees the log is still running instead of thinking it froze. Decided without asking: small, reversible, and consistent with the request.
- Child-insertion detection via MutationObserver is called out because stream inserts are the only DOM change; relying on `updated` alone is risky.
- Following state computed before growth (from the last scroll event) so bursts of lines never unpin.

## Behavior registry
Area read: "Imports and parsers". Line 14 (CL-92) describes streaming progress; not contradicted. One line added (see spec).

## Note
The dispatch prompt named no report path; this file follows the repository's `docs/tasks/<id>-spec-generator.md` convention (e.g. CL-106).
