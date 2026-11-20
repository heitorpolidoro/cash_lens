# CL-108 — Transações: tirar a lista de categorias de cada linha (HTML de 2,2 MB)

## Scope

Reduce the `/transactions` initial dead-render HTML payload from ~2.2 MB to under 400 KB for 50 rows, and eliminate the ~44 KB per-row stream bloat during infinite scroll.

Today each `<tr>` in `tbody#transactions` (`lib/cash_lens_web/live/transaction_live/index.html.heex`, ~lines 575-660) embeds:
- a container `id="cat-select-<tx id>"` with `phx-hook="CategoryAutocomplete"`;
- an HTML-escaped JSON `data-categories` attribute with the user's full category list (~70 items);
- its own `.dropdown-content` panel with `<ul id="cat-options-<tx id>" phx-update="ignore">`, a `.new-option` item and option buttons.

This task replaces that per-row combobox with a lightweight trigger button per row and a single shared category picker rendered once on the page.

**Out of scope:**
- `CategoryAutocomplete` as used inside `QuickCategoryComponent` (`quick_category_component.ex`); the hook stays in `app.js` for it.
- The per-row installment-group menu (`<ul class="dropdown-content ...">`, ~line 795) and the header menu (~line 88) — they are not category markup and stay as they are.
- Server-side categorization logic, `handle_event` handlers, auto-categorization rules, schemas.
- Filters, sorting, pagination.

## Approach

### Behavior

1. **Row trigger.** In each stream row, the `cat-select-*` container and its dropdown are replaced by:
   - `button[type="button"][data-category-trigger][data-transaction-id=<tx id>]`, styled like the current input (`input input-bordered input-xs w-full font-bold uppercase text-[9px] text-left truncate cursor-pointer`);
   - label: `Category.full_name(transaction.category)` when `category_id` is set, otherwise `Pendente` with `bg-warning text-warning-content border-warning/50`;
   - the clear button (`phx-click="update_category"`, `phx-value-category_id=""`), the suggestion button (`data-role="category-suggestion"`) and the transfer link icon stay unchanged.
   - Inside `tbody#transactions` there is no `data-categories` attribute, no `phx-hook="CategoryAutocomplete"`, and no element whose id starts with `cat-options-` or `cat-select-`.

2. **Shared picker — placement.** One element `<div id="shared-category-picker" phx-hook="SharedCategoryPicker" data-categories={json} class="hidden fixed z-[100] ...">` is rendered **outside** `<form id="transaction-filters" phx-change="apply_filters">` (i.e. after its closing `</form>`, ~line 856, and not inside the other form at ~line 1097), and therefore also outside the stream. Because it is outside the filter form, its search input cannot bubble `input`/`change` to `apply_filters`; no `stopPropagation` is needed for that. It uses `position: fixed` with coordinates from the trigger's `getBoundingClientRect()`, so it does not need to be inside the table.
   - `data-categories` holds the same JSON the rows use today (id + full name), rendered exactly once.
   - Children: a search input `#category-search-input`, and a list `<ul id="category-options-list" phx-update="ignore">` containing a server-rendered `li.new-option` with the "+ Nova Categoria" button. Category option buttons (`button[data-cat-id]`) are created by the hook inside this list. `phx-update="ignore"` is required so a LiveView patch of the picker (e.g. when `@categories` changes) does not wipe the JS-rendered options; the hook re-renders them in `updated()`.

3. **Hook `SharedCategoryPicker`** (new, in `assets/js/app.js`):
   - `mounted()` parses `data-categories` and attaches a delegated `click` listener on `document` for `[data-category-trigger]` (delegation, because stream rows are inserted/replaced after mount).
   - Trigger click: stores `data-transaction-id` as the active id, positions the picker under the trigger, clears the search, renders all options, shows the picker and focuses the search input.
   - Typing filters options case/accent-insensitively as today, and relabels the new option to `+ Criar "<search>"` (back to `+ Nova Categoria` when empty).
   - Option click: `pushEvent("update_category", {transaction_id: <active id>, category_id: <data-cat-id>})`, then hide and clear the active id.
   - New-option click: `pushEvent("open_quick_category", {id: <active id>, name: <search value>})`, then hide.
   - Escape, or a click outside both the picker and the active trigger: hide.
   - `updated()`: re-parses `data-categories` and re-renders options; `destroyed()`: removes the document listeners.
   - Payloads are exactly those `CategoryAutocomplete` pushes today (`app.js` ~lines 407 and 508), so server handlers are unchanged.

```mermaid
stateDiagram-v2
    [*] --> Hidden
    Hidden --> Open: "click [data-category-trigger]"
    Open --> Open: "type in search (filter)"
    Open --> Hidden: "pick option / push update_category"
    Open --> Hidden: "new option / push open_quick_category"
    Open --> Hidden: "Escape or outside click"
    Open --> Open: "click another trigger (retarget)"
```

### Files touched

- `lib/cash_lens_web/live/transaction_live/index.html.heex` — per-row combobox replaced by the trigger button; `#shared-category-picker` added after the filter form's `</form>`.
- `assets/js/app.js` — new `SharedCategoryPicker` hook registered in `Hooks`; `CategoryAutocomplete` kept for the quick-category modal.
- `test/cash_lens_web/live/transaction_live/payload_size_test.exs` — new: payload size and markup checks below.

### Test criteria

- ExUnit (new file): with 50 transactions (all categorized against ~70 categories), `byte_size(html_response(get(conn, ~p"/transactions"), 200)) < 400_000`.
- ExUnit: parsing the dead render (Floki/LazyHTML), `tbody#transactions` contains no `[data-categories]`, no `[phx-hook="CategoryAutocomplete"]`, no `[id^="cat-options-"]`, no `[id^="cat-select-"]`; it contains 50 `button[data-category-trigger][data-transaction-id]`, each `data-transaction-id` matching a fixture id.
- ExUnit: the document has exactly one `[data-categories]` element, it is `#shared-category-picker`, carries `phx-hook="SharedCategoryPicker"`, is not a descendant of `form#transaction-filters`, contains `ul#category-options-list[phx-update="ignore"]` with one `.new-option`, and its JSON decodes to the user's category ids.
- QA browser step (no JS test runner covers `app.js`): with the LiveSocket's pushed events observed (devtools WebSocket frames or `liveSocket.enableDebug()` console), clicking a row trigger opens the picker under it; typing filters options; clicking an option sends `update_category` with `{transaction_id: <that row's id>, category_id: <option id>}` and the row label updates; clicking the new option after typing `Foo` sends `open_quick_category` with `{id: <row id>, name: "Foo"}` and the quick-category modal opens; typing in the search does not trigger `apply_filters`.
- `mix test test/cash_lens_web/live/transaction_live/` passes.

## Behavior changes
none

## Acceptance Criteria
- [ ] **AC-1** — The transactions page with 50 rows loads as under 400 KB of HTML.
- [ ] **AC-2** — Rows carry no category list or category JSON; the category options exist once on the page.
- [ ] **AC-3** — Categorizing from the list (open, search, pick, create new) works as before, and existing TransactionLive tests pass.

## Technical Criteria
- [ ] **TC-1** → AC-1 — `payload_size_test.exs` asserts the 50-row dead render of `GET /transactions` is under 400,000 bytes, and passes.
- [ ] **TC-2** → AC-2 — `payload_size_test.exs` asserts `tbody#transactions` has no `[data-categories]`, `[phx-hook="CategoryAutocomplete"]`, `[id^="cat-options-"]` or `[id^="cat-select-"]`, and has 50 `button[data-category-trigger][data-transaction-id]`.
- [ ] **TC-3** → AC-2 — `payload_size_test.exs` asserts exactly one `[data-categories]` element, `#shared-category-picker[phx-hook="SharedCategoryPicker"]`, outside `form#transaction-filters`, holding `ul#category-options-list[phx-update="ignore"]` with one `.new-option`.
- [ ] **TC-4** → AC-3 — QA browser step: picking an option pushes `update_category` with `{transaction_id, category_id}` for the clicked row and the row label updates.
- [ ] **TC-5** → AC-3 — QA browser step: the new option after typing `Foo` pushes `open_quick_category` with `{id: <row id>, name: "Foo"}` and the modal opens; typing in the search sends no `apply_filters`.
- [ ] **TC-6** → AC-3 — `mix test test/cash_lens_web/live/transaction_live/` passes.

## Operator Results Coverage

- "The dead render of /transactions with 50 rows is under 400 KB of HTML." → Test criteria §1; Expected Result 1.
- "Each transaction row contains no category option list or category JSON; the options appear once on the page." → Behavior §1–2; Expected Results 2 and 3.
- "Categorizing a transaction from the list (search, pick, create-new flow if any) works as before; existing TransactionLive tests pass." → Behavior §3; Expected Results 4, 5 and 6.

## Expected Results

- [ ] The dead render of `GET /transactions` with 50 rows is under 400 KB of HTML (`payload_size_test.exs` passes).
- [ ] Inside `tbody#transactions` there is no `data-categories`, no `phx-hook="CategoryAutocomplete"` and no `cat-options-*`/`cat-select-*` id, and each row has one `button[data-category-trigger][data-transaction-id]`.
- [ ] The page has exactly one `data-categories` element, `#shared-category-picker[phx-hook="SharedCategoryPicker"]`, outside `form#transaction-filters`, containing `ul#category-options-list[phx-update="ignore"]` with one `.new-option`.
- [ ] In a browser, picking a category from a row's picker pushes `update_category` with that row's `transaction_id` and the chosen `category_id`, and the row label updates.
- [ ] In a browser, typing `Foo` and clicking the new option pushes `open_quick_category` with `{id: <row id>, name: "Foo"}` and opens the quick-category modal, with no `apply_filters` sent while typing.
- [ ] `mix test test/cash_lens_web/live/transaction_live/` passes.
