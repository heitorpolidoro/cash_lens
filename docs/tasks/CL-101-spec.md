# CL-101 — Mercado Livre scraper: stop at a cutoff date (SINCE)

## Scope

Covers `assets/scrapers/mercado_livre_orders.js` (run as
`npm --prefix assets run scrape:mercado-livre`) and the pure helpers it uses in
`assets/scrapers/mercado_livre_parser.js`:

- A **cutoff date**: `SINCE=YYYY-MM-DD` from the environment, else 1 January of
  `MIN_YEAR` (environment, default `2025`). This was asked by CL-84
  (`docs/tasks/CL-84-spec.md:43`) and never implemented: the scraper reads no
  environment variable today.
- **Stopping the list walk** once the list shows an order dated before the cutoff, and
  never collecting, repricing or opening the detail page of such an order.
- **Explicit years** on every written date, deduced from the list order.
- **Merging** the run's batch into the existing `statements/mercado_livre_compras.json`
  instead of erasing it, so orders older than the cutoff survive (decision below).

Does **not** cover: the importer (`mix cash_lens.import_mercado_livre`, `--clean`), list
or detail selectors, scroll pacing (`MAX_SCROLLS`, delays), a CLI flag form of the cutoff
(environment variables only), invoice/NF downloads (the scraper downloads none today; the
cutoff applies to anything per-order it does).

## Approach

**Why merge, not overwrite.** CL-84 made the scraper write-only and the file "only that
run's batch", relying on the database for history. That stopped being safe with CL-93:
`mix cash_lens.import_mercado_livre --clean` deletes every unlinked order and re-imports
only what the file holds, so a `SINCE` batch followed by `--clean` would silently drop
every unlinked order older than the cutoff. The scraper therefore now reads the existing
file and keeps its older orders. This reverses CL-84's "never reads the file" rule, on
purpose; CL-84's grep check for `readFileSync` no longer applies.

**Cutoff.** Resolved once at start-up, before the browser launches. `SINCE` wins over
`MIN_YEAR`. A `SINCE` that is not a real `YYYY-MM-DD` date, or a `MIN_YEAR` that is not a
four-digit year, prints an error naming the variable and exits non-zero without opening
the browser or touching the file. The first log line states the cutoff in use. An order
dated **on** the cutoff is kept; only orders strictly before it are excluded.

**Years.** List dates are mostly year-less (`"31 de out."`). The list is newest first, so
walking it in order from the run date: a date with an explicit year sets the current year;
a year-less date whose day/month falls after the previous resolved date's day/month (or
after the run date, for the first entry) belongs to the previous year. An entry whose date
does not parse (`"Data não encontrada"`) is left unresolved, does not change the running
year, never triggers the stop, and is kept in the batch. Every written entry with a
resolved date carries it as `"<day> de <month as listed> de <yyyy>"`
(`"31 de out. de 2025"`; a date that already has its year is written unchanged, never
with a second year), which the importer already parses with its year; this replaces the
importer's reference-date guess for these entries. Entries left unresolved are written
with their `dateStr` exactly as collected — they are the only entries without a year.

**Date of repriced items.** Repricing today replaces `dateStr` with the detail page's
subtitle date, which may or may not carry a year, and a multi-item group yields items whose
ids are not in the list (`<id>-<n>`, `<id>-pN`). The **list-resolved date wins**: every
item written from a pack group — repriced from the detail page, kept from the list, or kept
after a detail-page error, new ids included — gets the resolved date of the group's first
list entry, formatted as above. The detail page's date is used only when that list entry
is unresolved: if it carries an explicit year it is written as is, otherwise it is written
unchanged and counts as unresolved. This stamping is a pure helper applied after repricing,
so no written item can bypass it.

**Walk.** After each scroll the collected entries' dates are resolved; as soon as any entry
is dated before the cutoff, scrolling stops ("Corte atingido" log line with the cutoff).
Entries dated before the cutoff are dropped from the batch before repricing, so their
detail pages are never opened. A page that yields **no entries at all** still fails loudly
as today; a batch left empty by the cutoff (no orders since `SINCE`) is valid and is
written.

**Merge and write.** At start-up, before the browser launches, an existing
`mercado_livre_compras.json` is read; if it is not a JSON array the run exits non-zero
without launching the browser. Its entries' dates are resolved the same way, anchored at
the file's modification date (the importer's own reference date). At the end, the file is
overwritten in one write with: the batch (list order), then every existing entry that is
not in the batch — matched by `orderId` with any `-pN` suffix removed — and is dated before
the cutoff or has an unresolved date, in its original order. Preserved entries are
written with their **resolved year made explicit** (same format as above), resolved against
the modification date read at start-up — before this run's own write changes it — so their
year is fixed from then on; preserved entries with an unresolved date are copied verbatim.
Their other fields are copied unchanged. Existing entries dated on or
after the cutoff and absent from the batch are dropped: the batch is authoritative for that
window. A crash before the write leaves the file untouched. The final log line reports the
batch count and the preserved count.

```mermaid
flowchart TD
  A["Start"] --> B{"SINCE / MIN_YEAR valid?"}
  B -- no --> X["Exit non-zero, browser never opened"]
  B -- yes --> C{"Existing file is a JSON array (or absent)?"}
  C -- no --> X
  C -- yes --> D["Login, scroll list"]
  D --> E{"Entry dated before cutoff seen?"}
  E -- no --> F{"Scroll limit / no new rows?"}
  F -- no --> D
  E -- yes --> G["Drop pre-cutoff entries"]
  F -- yes --> G
  G --> H["Reprice batch via detail pages"]
  H --> I["Batch + preserved older entries, one write"]
```

### Files touched

- `assets/scrapers/mercado_livre_parser.js` — pure helpers: cutoff resolution from an env
  object, year deduction over a newest-first list, before-cutoff test, date formatting with
  the year, stamping a pack group's items with its list-resolved date, merge of batch and
  existing entries; exported like the existing helpers.
- `assets/scrapers/mercado_livre_orders.js` — reads the env and the existing file (and its
  modification date) at start-up, stops the walk at the cutoff, filters before repricing,
  stamps each group's items with the group's date, writes the merged list.
- `assets/scrapers/mercado_livre_orders.test.mjs` — the tests below.
- `AGENTS.md` — the refresh step documents `SINCE=YYYY-MM-DD` / `MIN_YEAR` and the merge.
- `docs/behavior.md` — the line under Behavior changes.

### Test criteria

`mix test.js` (`node --test "assets/**/*.test.mjs"`) runs these named tests, plus the
existing ones, green:

- "cutoff uses SINCE over MIN_YEAR" — `{SINCE: "2026-10-01", MIN_YEAR: "2024"}` → 2026-10-01;
  `{MIN_YEAR: "2024"}` → 2024-01-01; `{}` → 2025-01-01.
- "invalid cutoff is rejected" — `SINCE` `"2026-13-01"`, `"01/10/2026"` and `MIN_YEAR`
  `"25"` each raise an error naming the variable.
- "years are deduced from list order" — with run date 2026-02-10, `["5 de fev.",
  "20 de dez.", "3 de jan.", "15 de nov. de 2024", "2 de out."]` resolve to 2026-02-05,
  2025-12-20, 2025-01-03, 2024-11-15, 2024-10-02; `"Data não encontrada"` stays unresolved.
- "entries before the cutoff are excluded" — cutoff 2025-12-20: the 2025-12-20 entry is kept,
  2025-12-19 is not; an unresolved entry is kept.
- "merge keeps older orders" — existing file (modification date 2026-01-15)
  `[A "1 de nov.", B "1 de jun.", C-p2 "1 de mai.", U "Data não encontrada"]`, batch
  `[N, C]`, cutoff 2025-10-01 → output `[N, C, B, U]`; A (2025-11-01, after the cutoff,
  absent from the batch) is dropped, `C-p2` is replaced by the batch's `C`, B is written as
  `"1 de jun. de 2025"`, U is copied verbatim.
- "written dates carry the year" — a resolved `"31 de out."` is written as
  `"31 de out. de 2025"`; `"15 de nov. de 2024"` is written unchanged.
- "repriced items take the group's list date" — a group whose first list entry `X`
  (`"31 de out."`) resolved to 2025-10-31, with detail items
  `[X-1 "31 de out.", X-p2 "10 de maio de 2026"]`, writes both as `"31 de out. de 2025"`;
  with the list entry unresolved, the detail's `"10 de maio de 2026"` is written as is.
- `node --check assets/scrapers/mercado_livre_orders.js` exits 0.

The live run cannot be checked by an agent: it is an `[operator]` result.

## Behavior changes

- added: Imports and parsers — The Mercado Livre scraper stops at a cutoff date (`SINCE=YYYY-MM-DD`, else 1 January of `MIN_YEAR`, default 2025), never repricing older orders, writes every readable date with its year (repriced items take their list date), and merges its batch into the existing purchase file, keeping orders older than the cutoff. (`assets/scrapers/mercado_livre_orders.js`) (CL-101)

## Acceptance Criteria

- [ ] **AC-1** — Running the scraper with `SINCE=YYYY-MM-DD` (or `MIN_YEAR`, default 2025) stops at the first order older than that date and never reprices older orders.
- [ ] **AC-2** — A run with a cutoff keeps the orders older than the cutoff already in `statements/mercado_livre_compras.json`, so `--clean` imports after it lose nothing.
- [ ] **AC-3** — Every order written to the file whose date could be read — new, repriced or preserved — carries its year, so its year no longer depends on when the file was imported; only orders whose date could not be read at all are written without one.
- [ ] **AC-4** — A mistyped `SINCE`/`MIN_YEAR` or a corrupt existing file stops the run before the browser opens, leaving the file untouched.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `mercado_livre_orders.test.mjs` "cutoff uses SINCE over MIN_YEAR" and "entries before the cutoff are excluded" pass.
- [ ] **TC-2** → AC-1 — `[operator]` `SINCE=<a date ~1 month ago> npm --prefix assets run scrape:mercado-livre` logs "Corte atingido" after a few scrolls and opens no detail page for an older order.
- [ ] **TC-3** → AC-2 — "merge keeps older orders" passes.
- [ ] **TC-4** → AC-3 — "years are deduced from list order" and "written dates carry the year" pass.
- [ ] **TC-7** → AC-3 — "repriced items take the group's list date" passes, and "merge keeps older orders" writes the preserved `B` as `"1 de jun. de 2025"`.
- [ ] **TC-5** → AC-4 — "invalid cutoff is rejected" passes, and `SINCE=2026-13-01 node assets/scrapers/mercado_livre_orders.js` exits non-zero without launching a browser.
- [ ] **TC-6** → AC-4 — `node --check assets/scrapers/mercado_livre_orders.js` exits 0 and `mix test.js` passes.

## Expected Results

- [ ] `mix test.js` passes, including the seven new named tests in `assets/scrapers/mercado_livre_orders.test.mjs`.
- [ ] "cutoff uses SINCE over MIN_YEAR" and "entries before the cutoff are excluded" prove the cutoff resolution and that an order on the cutoff date is kept and one a day earlier is not.
- [ ] "merge keeps older orders" proves pre-cutoff orders from the existing file survive a run with their year written out, and same-id batch entries replace them.
- [ ] "written dates carry the year" proves every resolved date is written as `"<day> de <month> de <yyyy>"`.
- [ ] "repriced items take the group's list date" proves detail-derived items, new ids included, are written with the group's list-resolved year.
- [ ] `SINCE=2026-13-01 node assets/scrapers/mercado_livre_orders.js` exits non-zero before a browser launches.
- [ ] [operator] A live run with `SINCE` set to about a month ago stops scrolling early, logs the preserved count, and `statements/mercado_livre_compras.json` still holds the older orders afterwards.

## Out of Scope

Importer changes (including `--clean`), selector fixes, scroll pacing, NF downloads, and a
command-line flag form of the cutoff.
