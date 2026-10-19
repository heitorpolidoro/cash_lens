# CL-66 — Group linked accounts with a summed balance on the dashboard and Saldos

## Scope
Display-only grouping. A cash account can be linked to a "main" account; the dashboard account list and the `/balances` "Contas" block then show one group row (sum) with the member accounts indented below.

Not covered: forecast, import, stored balances/balance chain (no data in `balances` changes), credit-card grouping, multi-level groups, filtering internal transfers out of the group row.

## Approach
**Data.** New nullable self-referencing FK on `accounts` (`linked_to_account_id`) and nullable `group_name` (meaningful on the main account only). Migration in `priv/repo/migrations`. Changeset rules: the target must belong to the same user, must itself have no link (one level only), must not be the account itself, must not be a credit card; the account itself must not be a credit card; an account that other accounts point to cannot itself be given a link. Deleting/unlinking the main must not delete members (`on_delete: :nilify_all`).

**Form.** `AccountLive.FormComponent` gets a "Vincular à conta" select (candidates: same user's non-card, unlinked accounts other than itself, plus "Nenhuma") and a "Nome do grupo" text input, shown only when the account is a main (not linked itself). Candidate-list logic lives in `CashLens.Accounts`.

**Grouping.** One pure helper (in `CashLens.Accounts`, e.g. `group_rows/1`) turns a list of accounts-with-values into display entries: standalone, or group (name = `group_name` if present and non-blank, else main account's name; members; main first). A group with fewer than two *visible* members renders as a plain account row. Members whose main is not in the visible set are shown as standalone.

**Dashboard** (`PageController.home` + `page_html/home.html.heex`): visible = non-card, non-closed. Group row shows the sum of `display_balance`; member rows indented beneath, each still linking to its transactions. `total_balance` and `monthly_balance` are computed from the flat account list exactly as today, so nothing is counted twice.

**Saldos** (`BalanceLive.Index`): in "Contas", for each month, a group row with the column-wise sum (Saldo Inicial, Receitas, Despesas, Transf. Entrada, Transf. Saída, Saldo Final as-is) followed by indented individual rows. Group row has no adjust (pencil) button; it is not itself an account; clicking it toggles nothing and navigates nowhere (individual rows keep statement/adjust behavior). `TOTAL EM CONTAS` and its count still derive from the flat balances. Card block unchanged. Account filter: filtering to one account shows it as a plain row.

**Files touched**
- `priv/repo/migrations/<ts>_add_account_links.exs` — new columns + FK index.
- `lib/cash_lens/accounts/account.ex` — fields, cast, validations.
- `lib/cash_lens/accounts.ex` — link validation helpers, candidate list, grouping helper.
- `lib/cash_lens_web/live/account_live/form_component.ex` — link select + group name input.
- `lib/cash_lens_web/controllers/page_controller.ex`, `page_html/home.html.heex` — grouped list, totals unchanged.
- `lib/cash_lens_web/live/balance_live/index.ex` — grouped rows in `balance_group` for the cash block.
- Tests: `test/cash_lens/accounts_test.exs`, `test/cash_lens_web/controllers/page_controller_test.exs`, `test/cash_lens_web/live/balance_live_test.exs`, account form live test.

**Test criteria.** Changeset rejects cross-user, self, chained, card links. Grouping helper: name fallback, single-visible-member fallback, closed member excluded. Dashboard and Saldos render group row with correct sums and indented members; totals equal the ungrouped totals.

## Behavior changes
none (no behavior registry)

## Expected Results
- [ ] Account changeset rejects a link to another user's account, to itself, to an already-linked account, and any link involving a credit card; a valid link is accepted.
- [ ] The account form lets the user pick a main account and set an optional group name; saving persists both.
- [ ] Dashboard shows one group row whose balance is the sum of its visible members, with each member indented beneath it.
- [ ] A group's name is `group_name` when set, otherwise the main account's name.
- [ ] A group with only one visible (non-closed) account renders as a normal account row on the dashboard and in Saldos.
- [ ] In `/balances` "Contas", each month shows a group row summing each column (as-is, internal transfers included) with individual rows beneath, and no adjust button on the group row.
- [ ] "Saldo Atual" and "TOTAL EM CONTAS" equal their pre-change values for the same data (no double counting).
- [ ] Tests covering the above pass with `mix test`.

## Out of Scope
Forecast, import, stored balances, card grouping, excluding internal transfers from group rows.
