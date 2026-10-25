# CL-80 — Screen context for detail and list screens

Part 3 of CL-73 (split). **Blocked by CL-78**, which builds
`CashLens.Assistant.ScreenContext`: route resolution by router pattern, the
`Tela: <name> (<path>)` first line, the unmapped output
(`Tela: <Module short name> (<path>)`), the 60-line / 4000-byte caps with the
cut marker, and the rescue to the unmapped output. This task adds six route
summaries to that module, the same way CL-79 adds `/transactions`. CL-79 and
CL-80 are independent; whichever merges second rebases its one dispatch edit in
`screen_context.ex` and its Financial assistant registry line on the other's.

CL-72's panel sends the path (no query string) and the decoded query params
(string keys). Every summary below reads only the whitelisted params it names.

## Scope

1. **One rule for ids.** On a route whose id names the thing shown
   (`/categories/:id`, `/accounts/:id`, `/recurring_items/:id/edit`,
   `/statements?id=`), an id that is not a UUID, is unknown, or belongs to
   another user yields CL-78's unmapped single line. That is exactly the case
   where the screen itself flashes "não encontrada" and navigates away. The id
   is cast with `Ecto.UUID.cast/1` before any read, so no cast error is raised
   and nothing is logged.

2. **`/categories/:id` — "Categoria".** From `Categories.get_category!/2`:
   the full name (`Category.full_name/1`), the parent name or `Principal`, and
   the keywords cut to 200 characters (`nenhuma` when blank). Then
   `Histórico mensal (últimos 12 meses, inclui subcategorias):` with one line
   per calendar month, newest first, from the current month back 11 months.
   Each month comes from `Transactions.get_filtered_summary/2` with
   `category_id` and that month's `date_from`/`date_to`, the same filter the
   statement uses, so subcategories count and transfers are left out. A line
   reads `<Mês> <ano>: contas saídas R$ X, entradas R$ Y; cartões gastos R$ X,
   créditos R$ Y`, and a group with `count == 0` is left out. A month with
   neither group is omitted. With no month left, the section reads
   `Sem lançamentos nos últimos 12 meses`.

3. **`/accounts/:id` — "Detalhes da Conta".** From `Accounts.get_account!/2`:
   the name; the kind (`cartão de crédito`, or `conta`, plus `investimento`
   when flagged); `encerrada` when closed; the registered opening balance
   (`account.balance`, the "Saldo" the screen shows, labelled `Saldo inicial
   cadastrado`); and `Saldo mais recente: R$ X (<Mês> <ano>)`, the
   `final_balance` of this account's row from
   `Accounting.list_latest_balances(user, accounts: [account], heal: false)`,
   or `Saldo mais recente: nenhum saldo registrado`. The bank, colour, icon,
   parser type and ids never appear (same rule as CL-76's tools).

4. **`/recurring_items`, `/recurring_items/new`, `/recurring_items/:id/edit`
   — "Contas Recorrentes".**
   - `Comprometido por mês: R$ X`. The screen's private `monthly_total/1`
     moves to a public `Forecast.monthly_committed_total/1`, which both the
     screen and the summary call.
   - `Contas (N):`, then one line per item from
     `Forecast.list_recurring_items_with_category/1`, in screen order:
     label, category name or `—`, `dia D`, amount, `salário` when marked,
     `desativada` when inactive, and `manual` or `detectada`. It shows the
     first 25, then `… mais N contas recorrentes`.
   - `Parcelados (N):`, then one line per row of
     `Forecast.list_commitment_rows/1`: label, type, `dia D`, amount,
     `parcela P de T`, `termina MM/AAAA`. It shows the first 10, then
     `… mais N parcelados`.
   - On `/new`, a `Formulário de nova conta recorrente aberto` line right
     after `Tela:`. On `/:id/edit`, an `Editando:` line in the item format,
     from `Forecast.fetch_recurring_item/2`. A foreign or unknown id falls
     under item 1.

5. **`/installments` — "Compromissos a Prazo & Dívidas".**
   - The screen's filter parsing, loading, decoration, filtering, sorting and
     progress count (`filter_value`, `load_data`, `decorate`,
     `filter_commitments`, `progress_count`) move from
     `InstallmentLive.Index` (private) to a new public
     `CashLensWeb.InstallmentLive.InstallmentData`. Two functions own them:
     - `filters_from_params(params)` reads only `type` (a known type or `all`,
       default `all`), `status` (`active`/`completed`/`all`, default `active`)
       and `q` (a binary cut to 200 characters, default `""`). Any other key,
       a non-binary value or an invalid value falls back to its default. It
       never raises.
     - `load(user, filters)` returns the assigns `load_data` sets today.
   - `Index.handle_params/3` calls both. What the screen shows for valid
     params does not change. A list or map `q` (for example `q[]=x`), which
     crashes `String.downcase/1` today, now reads as no search.
   - The summary is built from the same two calls, in this order:
     - `Filtros: tipo <rótulo|todos>, status <ativos|concluídos|todos>`, plus
       `, busca "<q>"` when there is a search;
     - `Compromisso do mês (<Mês> <ano>): R$ X` with the non-zero per-type
       amounts;
     - `Saldo devedor consolidado: R$ X`;
     - `Alívio no próximo mês: R$ X`;
     - `Projeção:`, one line of the 10 months as `<mês>/<aa> R$ X`;
     - `Compromissos listados (N):`, then one line per filtered commitment, in
       screen order: description pattern, type, parcel value
       (`Installments.parcel_value/1`), progress `<count>/<installments>`,
       remaining debt and `termina <Mês> <ano>`. It shows the first 20, then
       `… mais N compromissos`.

     The institution never appears, though `q` also matches it on screen.

6. **`/statements` — "Faturas de Cartão de Crédito".** Built from
   `CreditCards.list_statements/1`, `pending_cycles/2`, `group_by_card/1` and
   `hub_metrics/1`, the calls the screen's `load_statements` makes:
   - `Resumo:` with the month's total due, the number of statements awaiting
     payment, and the next due date with its amount (or `sem vencimento
     próximo`);
   - `Ciclos sem fatura:`, one line per pending cycle: card name, cycle month,
     and `Ainda não fechou` or `Aguardando fatura`. It is omitted when none
     are pending;
   - one `Cartão <name>:` block per card group, sorted by name. The block has
     the current cycle and then up to 5 history cycles, each as
     `<Mês> <ano> — venc. DD/MM/AAAA — R$ <amount> — <lifecycle>`, with
     `(incorporada em <Mês> <ano>)` when absorbed. A card with more history
     ends in `… mais N faturas`. Lifecycle words follow the screen's badges:
     `Aberta`, `Aguardando pagamento`, `Paga e conciliada`, `Incorporada`.
   - When `params["id"]` names one of the user's statements
     (`CreditCards.get_statement_detail/2`), a `Fatura aberta:` section comes
     right after `Tela:`, so the caps keep it. It holds:
     - card, cycle, due date, amount, line total, lifecycle;
     - the linked payment's date, description and amount, or
       `sem pagamento vinculado`;
     - `Incorpora N ciclos` when it absorbed any;
     - `Lançamentos:`, the first 15 lines (date, description cut to 80
       characters, amount), then `… mais N lançamentos`.

     Other params (`search`, `card`, `status`, `account_id`) are ignored. The
     screen keeps its statement filters in memory and this task does not move
     them into the URL. The bank never appears.

7. **`/balances` — "Histórico de Saldos", filters moved into the URL.**
   Decided here (the task left it to the spec): the screen's year, month and
   account filters move into the query string, as CL-79 does for
   transactions. Then the summary describes what the screen shows; without
   the move it could only describe the default view.
   - A new public `CashLensWeb.BalanceLive.BalanceData` owns:
     - `filters_from_params(params, today)` reads `year`, `month` and
       `account_id`. An **absent** `year`/`month` means today's year/month,
       which is the screen's default today. A **present empty** value means
       "all" (`Todos os anos`/`Todos os meses`). `year` must be four digits,
       `month` an integer 1–12 stored without a leading zero, and
       `account_id` a UUID or empty. Anything else falls back to its default.
       It never raises.
     - `to_query(filters, today)` emits only the keys that differ from the
       default, in alphabetical order, keeping empty values. So
       `clear_filters` gives `/balances?month=&year=`, and defaults give
       `/balances`. `filters_from_params(to_query(f, t), t) == f` holds.
     - `load(user, filters)` returns the cash/card split and the totals, from
       `Accounting.list_balances/2` and the private `calculate_totals` moved
       here.
   - `BalanceLive.Index` builds filters and loads in `handle_params/3`.
     `filter` and `clear_filters` do `push_patch(to: "/balances?…",
     replace: true)` instead of assigning. The adjust modal's reload keeps
     reading `socket.assigns.filters`. Row grouping and rendering stay in
     `Index`. Nothing the screen shows changes.
   - The summary, from those same calls:
     - `Filtros: <Mês> <ano>|todos os períodos, conta <nome>|todas as
       contas`. An `account_id` not among the user's own reads `desconhecida`
       and lists nothing.
     - For each non-empty group (`Contas`, `Cartões de Crédito`): a totals
       line with count, initial, income, expenses, transfers in/out and final.
       Then one line per balance row (account name or `Conta excluída`,
       `<mês>/<ano>`, initial, income, expenses, final): the first 20, then
       `… mais N saldos`.
     - When both groups are empty: `Nenhum saldo encontrado para os filtros
       selecionados.`

8. **Caps and scope.** CL-78's caps, rescue and first line apply unchanged to
   every summary, and amounts use `Formatters.format_currency/1`. Every read
   is one of the user-taking context functions named above, all filtered
   through `Ownership.scope/2`. The formatters issue no query of their own and
   compute no total. The only arithmetic is counting the rows they leave out.

Not covered:
- `/categories`, `/accounts`, `/accounts/:id/edit`, `/categories/:id/edit`
  and the other unmapped screens, which keep CL-78's single line;
- statement filters in the URL;
- `/transactions` (CL-79);
- the panel and `ask/4` (CL-72, CL-77);
- any visible change to a screen.

## Approach

Files touched:

- `lib/cash_lens/assistant/screen_context.ex`: the new route patterns
  dispatch to the formatters below.
- `lib/cash_lens/assistant/screen_context/{category,account,recurring_items,installments,statements,balances}.ex`:
  new, one formatter per screen.
- `lib/cash_lens/forecast.ex`: adds `monthly_committed_total/1`.
- `lib/cash_lens_web/live/recurring_item_live/index.ex`: calls it, and its
  private `monthly_total/1` is removed.
- `lib/cash_lens_web/live/installment_live/installment_data.ex`: new (item 5).
- `lib/cash_lens_web/live/installment_live/index.ex`: calls
  `InstallmentData`, and the moved private helpers are removed.
- `lib/cash_lens_web/live/balance_live/balance_data.ex`: new (item 7).
- `lib/cash_lens_web/live/balance_live/index.ex`: filters come from
  `handle_params`, and the filter events patch the URL.
- `test/cash_lens/assistant/screen_context_screens_test.exs`: new (below).
- `test/cash_lens/assistant/screen_context_test.exs`: CL-78's "an unmapped
  path returns only the screen name and path" uses `/reimbursements`
  (`ReimbursementLive.Index`) in place of `/categories/<id>`, which is now
  mapped. `/nope` stays.
- `test/cash_lens_web/live/balance_live/balance_data_test.exs` and
  `test/cash_lens_web/live/installment_live/installment_data_test.exs`: new.
- `test/cash_lens_web/live/balance_live_test.exs`: new
  `describe "CL-80 filters in the URL"`.
- `docs/behavior.md`: the lines under Behavior changes.
- `AGENTS.md`: file-map lines for the new modules.

Test criteria for `screen_context_screens_test.exs` (`DataCase`, fixtures
dated from `Date.utc_today()`):

- `"category summary carries the name and its monthly history"`: a parent with
  a subcategory and expenses in this month and two months ago. Both months
  appear with the amounts `get_filtered_summary/2` returns for them, and the
  empty month between them does not.
- `"account summary carries the name and latest balance without the bank"`:
  the latest `final_balance` and its month appear, and a distinctive bank name
  does not.
- `"recurring items summary lists capped items and the monthly total"`: 30
  items give 25 item lines plus `… mais 5 contas recorrentes`, and the total
  equals `Forecast.monthly_committed_total/1`. The `/new` and `/:id/edit`
  lines appear.
- `"installments summary honours whitelisted URL filters"`: `type=financing`
  lists only financing commitments. `%{"type" => "bogus", "status" => "x",
  "q" => ["a"], "foo" => "1"}` returns the same text as `%{}`, without error.
  25 commitments give 20 lines plus `… mais 5 compromissos`.
- `"statements summary lists statements per card with lifecycle"`: two cards
  with open, closed and paid cycles show their blocks and lifecycle words. A
  pending cycle shows under `Ciclos sem fatura:`. With `%{"id" => id}`, the
  `Fatura aberta:` section follows the first line.
- `"balances summary reflects the URL filters"`: `%{}` lists only this
  month's rows, and `%{"year" => "", "month" => ""}` lists every month. An
  `account_id` narrows to that account. The totals equal
  `BalanceData.load/2`'s.
- `"every detail and list summary stays within the caps"`: with oversized
  fixtures (80 recurring items, 80 commitments, 3 cards × 30 statements,
  80 accounts' balances, 70-character accented names), each of the six routes
  returns at most 60 lines and at most 4000 bytes, valid UTF-8.
- `"another user's data never appears in the detail and list summaries"`:
  user B's distinctive category, account, recurring item, commitment and
  card names are absent from user A's six summaries. B's category, account,
  recurring-item and statement ids in A's paths/params each return exactly
  CL-78's one unmapped line.

`balance_data_test.exs`: `"filters_from_params whitelists keys and values"`
and `"to_query round-trips through filters_from_params"`.
`installment_data_test.exs`: `"filters_from_params whitelists keys and
values"`.

`balance_live_test.exs`, describe "CL-80 filters in the URL":
- `"a filter change patches the URL"`: a year/month change
  `assert_patch`es `/balances?…`, and `clear_filters` patches to
  `/balances?month=&year=`.
- `"loading a filtered URL restores the filters"`: `/balances?month=&year=`
  renders every month with both selects on "Todos". `?month=13&account_id=x`
  renders like `/balances`.

Every other existing test stays unchanged and green, in particular
`balance_live_test.exs`, `installment_live_test.exs`, the recurring-items,
statements, category and account LiveView suites,
`user_scoping_audit_test.exs`, CL-78's `screen_context_test.exs` (except the
one line above) and CL-79's tests. `mix test`, `mix credo --strict` and
`mix format --check-formatted` pass.

No mock. No screen changes look or layout: `/balances` changes only its
address bar and what a reload keeps, and the summaries go to the model, never
to a screen.

## Behavior changes

- changed: Balances and accounting — The balances screen lists the balance history, with its year, month and account filters kept in the URL query string (reloading or sharing the URL keeps them). (`lib/cash_lens_web/live/balance_live/index.ex`) (CL-80)
- changed: Financial assistant — A message sent from `/`, `/months/:year/:month`, `/forecast`, `/categories/:id`, `/accounts/:id`, `/recurring_items`, `/installments`, `/statements` or `/balances` (and `/transactions` once CL-79 is merged) carries a text summary of that screen (at most 60 lines and 4000 bytes) built from the screen's own data for the logged-in user; other routes, and an id the screen would turn away, send only the screen name and path. (`lib/cash_lens/assistant/screen_context.ex`) (CL-80)

## Expected Results

- [ ] The `/categories/:id` summary carries the category name and 12 months of history from `get_filtered_summary/2`, in the passing test "category summary carries the name and its monthly history".
- [ ] The `/accounts/:id` summary carries the name and latest balance and never the bank, in the passing test "account summary carries the name and latest balance without the bank".
- [ ] The `/recurring_items` and `/installments` summaries are capped lists, and `/installments` drops non-whitelisted params, in the passing tests "recurring items summary lists capped items and the monthly total" and "installments summary honours whitelisted URL filters".
- [ ] The `/statements` summary lists statements per card with lifecycle and adds the open statement for an `id` param, in the passing test "statements summary lists statements per card with lifecycle".
- [ ] `/balances` keeps its filters in the URL and its summary reflects them, in the passing tests "a filter change patches the URL", "loading a filtered URL restores the filters" and "balances summary reflects the URL filters".
- [ ] All six summaries stay within 60 lines and 4000 bytes, in the passing test "every detail and list summary stays within the caps".
- [ ] Another user's data never appears and their ids yield one line, in the passing test "another user's data never appears in the detail and list summaries".
- [ ] `mix test`, `mix credo --strict` and `mix format --check-formatted` pass, with existing tests unchanged except CL-78's unmapped-path example.

## Operator Results Coverage

The task arrived with six results from the CL-73 split (none from the operator
directly). Each keeps its meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| `/categories/:id` name and monthly history, user-scoped | Scope 2, 1 | 1, 7 |
| `/accounts/:id` name and latest balance, no bank | Scope 3 | 2 |
| `/recurring_items`, `/installments` capped lists; installments URL whitelist | Scope 4, 5 | 3 |
| `/statements` per card with lifecycle; open statement from URL id | Scope 6 | 4 |
| `/balances` history; reflects filters if moved into the URL (decided: moved) | Scope 7 | 5 |
| Caps and two-user scoping; foreign id gives name and path only | Scope 1, 8 | 6, 7 |

Result 8 is new: it guards the extractions (`InstallmentData`, `BalanceData`,
`monthly_committed_total/1`) against regressions on the screens.

## Out of Scope

See "Not covered" under Scope.
