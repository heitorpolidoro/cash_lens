# CL-102 — Keep the possible-duplicates warning until every duplicate is resolved

Mock: `docs/tasks/CL-102-mock.html`.

## Scope

The Import Center (`/imports`) warns about possible duplicates (CL-65) through the
`#pending-summary` banner. The rows themselves are persisted
(`pending_import_rows`, `CashLens.Transactions.PendingImportRow`) and the
"Possible duplicates" section keeps listing them, but the banner's counter
(`@import_pending_count`) comes only from the summary of the **last** import
(`note_import/2`) and starts at `0` on mount. A second import with no duplicates,
a page reload or a server restart therefore hides the banner while rows are
still waiting.

This task:

1. Makes the banner show the user's **total** pending rows as stored in the
   database — on mount, after a folder import, after a drop import and after
   each `resolve_pending` — and hide only when none are left.
2. Adds a count badge to the "Central de Importação" sidebar entry, visible on
   every screen that uses the app layout (LiveViews and the controller-rendered
   dashboard and `/account`), so pending duplicates are noticed after a restart
   without opening `/imports`.

Not included: any change to duplicate detection or to the resolution actions
(Duplicado / Real / Cobrança separada) from CL-65/CL-84; the banner's wording;
real-time push of the badge to other open tabs (it reflects the count at page
load, and on `/imports` it also follows imports and resolutions live).

## Approach

**One number, from the database.** The count shown is the number of the user's
pending rows that the review list displays. `Transactions.count_pending_rows/1`
(already present, unused by the UI) is narrowed to exclude rows whose
`matched_transaction_id` is `nil` — those are auto-resolved as separate charges
by `list_pending_rows/1` and never appear in the list — so the badge and the
list cannot disagree.

**`/imports`.** The banner reads a single assign, `:pending_import_count`,
which is always `length(@pending_rows)`: `assign_pending/1` sets both. The
`:import_pending_count` assign, its zeroing on mount, the per-summary value in
`note_import/2` and the `min/2` clamp in `resolve_pending` are removed. Because
the sidebar badge reads the same assign, on `/imports` it updates together with
the banner. The confirmation flash after an import (which already reports what
that import parked) is unchanged.

**Sidebar badge.** `:pending_import_count` reaches the layout from two places:

- a new `on_mount` hook in the `:default` `live_session` (next to
  `CashLensWeb.ActivePath`) assigns it from `count_pending_rows/1` when a
  `current_user` is present;
- a new plug in the `:browser` pipeline, after `:fetch_current_user`, does the
  same on `conn.assigns` for controller renders (dashboard, `/account`).

The sidebar renders a badge on the "Central de Importação" entry only when the
count is greater than zero: an amber pill with the number (`99+` above 99), id
`nav-pending-imports`, inside the link and with an `aria-label`/`title` such as
"3 possíveis duplicatas para revisar". In the collapsed (icons-only) sidebar the
`.menu-label` text hides, so the badge must stay visible as a small dot/count
over the icon corner (see mock). A nav item needs a way to carry a badge
(e.g. an optional `:badge` key on the `nav_item` map, filled for `/imports`);
`nav_groups/1` stays a pure function — the count is passed in, not queried.

```mermaid
flowchart LR
  DB[("pending_import_rows")] --> C["count_pending_rows/1"]
  C --> H["on_mount hook (LiveViews)"]
  C --> P["browser plug (controller pages)"]
  H --> A["assign pending_import_count"]
  P --> A
  L["list_pending_rows/1 on /imports"] --> A
  A --> B["Sidebar badge"]
  A --> BN["#pending-summary banner (/imports)"]
```

**Files touched**

- `lib/cash_lens/transactions.ex` — `count_pending_rows/1` excludes rows with no matched transaction; doc updated.
- `lib/cash_lens_web/live/import_live/index.ex` — banner reads `@pending_import_count`; `assign_pending/1` sets it from `@pending_rows`; drop the old counter in mount, `note_import/2` and `resolve_pending`.
- `lib/cash_lens_web/live/hooks/pending_import_count.ex` — new `on_mount` hook assigning `:pending_import_count`.
- `lib/cash_lens_web/plugs/pending_import_count.ex` — new plug assigning `:pending_import_count` on the conn.
- `lib/cash_lens_web/router.ex` — register the hook in `live_session :default` and the plug in `:browser`.
- `lib/cash_lens_web/components/layouts.ex` — nav item supports an optional badge; helper to read the count from assigns (default `0`).
- `lib/cash_lens_web/components/layouts/app.html.heex` — render the badge on the imports entry, expanded and collapsed.
- `test/cash_lens_web/live/import_live_pending_test.exs`, `test/cash_lens_web/components/layouts_test.exs`, `test/cash_lens/transactions_pending_rows_test.exs` — tests below.
- `docs/behavior.md` — registry lines below.

**Test criteria** — LiveView/conn tests seeding `pending_import_rows` directly:
banner present on a fresh mount; banner kept (with the DB total) after a
confirmed import that parks nothing; banner gone after the last row is resolved
while other rows decrement it; badge present with the count on another screen
(e.g. `/transactions`) and on the dashboard; badge absent with zero rows; badge
never counts another user's rows; `count_pending_rows/1` ignores orphaned rows.

## Behavior changes

- changed: Imports and parsers — The import screen uploads files and reviews pending duplicate rows; its warning banner shows the user's total pending rows from the database and stays until the last one is resolved. (`lib/cash_lens_web/live/import_live/index.ex`) (CL-102)
- added: Imports and parsers — The sidebar's "Central de Importação" entry shows a badge with the user's pending duplicate-row count on every app-layout screen, hidden when there are none. (`lib/cash_lens_web/components/layouts/app.html.heex`) (CL-102)

## Acceptance Criteria

- [ ] **AC-1** — On `/imports`, the possible-duplicates warning shows how many duplicates are still waiting, and it is there whenever at least one is, including after reloading the page or restarting the server.
- [ ] **AC-2** — Importing another statement that has no duplicates does not hide or reset the warning for duplicates still waiting.
- [ ] **AC-3** — Resolving duplicates lowers the warning's count, and resolving the last one makes the warning disappear.
- [ ] **AC-4** — From any screen, the "Central de Importação" menu entry shows how many duplicates are waiting, and shows nothing when there are none.

## Technical Criteria

- [ ] **TC-1** → AC-1 — A test in `import_live_pending_test.exs` mounting `/imports` with 2 pending rows seeded in the DB (no import in the session) finds `#pending-summary` containing `2`.
- [ ] **TC-2** → AC-2 — A test with 1 seeded pending row confirms a folder import that parks nothing and still finds `#pending-summary` containing `1`.
- [ ] **TC-3** → AC-3 — A test with 2 seeded rows resolves one (count shows `1`) and then the other, after which `#pending-summary` is absent and `#pending-empty` is shown.
- [ ] **TC-4** → AC-4 — A test with 3 seeded rows finds `#nav-pending-imports` containing `3` on a LiveView other than `/imports` and on the controller-rendered dashboard `/`.
- [ ] **TC-5** → AC-4 — A test finds no `#nav-pending-imports` when the user has no pending rows, including when another user has some.
- [ ] **TC-6** → AC-1 — `transactions_pending_rows_test.exs` asserts `count_pending_rows/1` does not count a row whose `matched_transaction_id` is `nil`.
- [ ] **TC-7** → AC-4 — `mix test`, `mix format --check-formatted` and `mix credo --strict` pass.

## Expected Results

- [ ] Mounting `/imports` with pending rows already in the database shows `#pending-summary` with their total.
- [ ] After a confirmed import that parks no rows, `#pending-summary` still shows the database total.
- [ ] Resolving the last pending row removes `#pending-summary`; resolving one of several decrements it.
- [ ] `#nav-pending-imports` shows the pending count on any LiveView and on the dashboard, and is absent when the count is zero.
- [ ] Another user's pending rows never appear in either count.
- [ ] `mix test`, `mix format --check-formatted` and `mix credo --strict` pass.

## Out of Scope

- Duplicate detection and resolution logic (CL-65, CL-84).
- Live push of the badge to other open tabs/screens (PubSub).
- Rewording the banner text.
