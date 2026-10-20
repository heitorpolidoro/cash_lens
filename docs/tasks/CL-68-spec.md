# CL-68 — Create the behavior registry from current behavior

## Scope
Add `docs/behavior.md` (the behavior registry) and `scripts/behavior.js` (its reader), so the Meridian pipeline can read, list and check behavior for this project. The registry describes what the system does **today**; it proposes no change and touches no application code.

Not covered: any change to Elixir code, tests, routes or UI; backfilling behaviors that cannot be traced to code or tests; CI wiring of the script.

## Approach
**Behavior.** `docs/behavior.md` has one `## <area>` section per functional area. Areas follow the contexts and LiveView groups in the code: accounts, transactions, categories, imports/parsers, credit-card statements, installments, transfers, reimbursements, recurring items/forecast, balances/accounting, Pluggy sync, auth/users/ownership (RLS), settings/privacy, JSON API. The developer confirms the final list from `lib/cash_lens/*`, `lib/cash_lens_web/live/*`, `lib/cash_lens_web/router.ex` and `AGENTS.md`.

Each section holds one short bullet per observable behavior, written in present tense. Each bullet ends with a traceable reference in the same line: a code path (`lib/...`) or a test file/name (`test/...`). Every reference must resolve to an existing file. No bullet may describe desired or future behavior (`BACKLOG.md` items are excluded).

The format follows Meridian's own `docs/behavior.md` and `scripts/behavior.js` in `/Users/heitor/workspace/meridian/`. The developer reads both first and mirrors the heading level, bullet shape and CLI output exactly.

`scripts/behavior.js` is a dependency-free Node script:
- `node scripts/behavior.js area` prints the area names, one per line.
- `node scripts/behavior.js area <name>` prints that section's lines. The name match is case-insensitive.
- An unknown area exits non-zero with a message that lists the valid names.
- It reads only `docs/behavior.md` and resolves it relative to the script, not to the current directory.

**Files touched.**
- `docs/behavior.md` — new: the registry.
- `scripts/behavior.js` — new: the area lister and reader.

**Test criteria.** Run the script for the area list and for every area, and check that each referenced path exists. No Elixir test changes. `mix test` is unaffected.

## Behavior changes
none

## Expected Results
- [ ] `docs/behavior.md` exists with one `## ` section per functional area, and at least 10 areas.
- [ ] Every area section has at least one bullet, and each bullet is one short line.
- [ ] Every bullet cites a `lib/` or `test/` path, and every cited path exists in the repository.
- [ ] `node scripts/behavior.js area` exits 0 and prints exactly the `## ` names from `docs/behavior.md`, one per line.
- [ ] `node scripts/behavior.js area <name>` prints only that section's lines for every listed area, from any working directory.
- [ ] `node scripts/behavior.js area nonexistent` exits non-zero and lists the valid area names.
- [ ] `git diff --stat` against main shows only `docs/behavior.md`, `scripts/behavior.js` and the task's own `docs/tasks/CL-68-*` files.

## Out of Scope
Changing behavior, adding tests for the registry, pipeline or CI integration.
