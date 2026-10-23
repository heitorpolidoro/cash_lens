# CL-76 — Add read-only assistant tools over context functions

Part of CL-71 (financial assistant core). Siblings: CL-74 (API client), CL-75
(persistence), CL-77 (conversation loop and `ask/4`, blocked by this task),
CL-72 (panel UI).

## Scope

A single module, `CashLens.Assistant.Tools`, that holds the assistant's tool
catalogue and runs a tool call for a user. CL-77 sends `definitions/0` to the
Messages API and calls `execute/3` (or `/4`) for every `tool_use` block, turning
the result into a `tool_result`.

Covered:

1. **`definitions/0`** — a list of seven maps, each with string keys `"name"`,
   `"description"` (English, one or two sentences saying what it returns and
   when to use it) and `"input_schema"` (a JSON Schema object with
   `"type": "object"`, `"properties"`, `"required"` and
   `"additionalProperties": false`). The list is static and deterministic (same
   order every call), so CL-77 can put `cache_control` on it.

   | Tool | Input | Backed by | Output |
   |---|---|---|---|
   | `search_transactions` | optional `date_from`, `date_to` (ISO dates), `search` (description text), `category` (category name), `account` (account name), `type` (`income`/`expense`), `limit` (1–100, default 50) | `Transactions.list_transactions/4` (page 1, `limit`), `count_transactions/2`, `get_filtered_summary/2` with the same filters | `transactions` (date, description, amount, account name, category name), `total_count`, and `summary` with the `cash` and `cards` income/expenses/count groups |
   | `category_history` | optional `months` (1–24, default 6) | `Transactions.get_historical_category_summary(user, limit: months)` | per month: year, month and each category's name and expense total |
   | `month_breakdown` | required `year`, `month` (1–12) | `Transactions.get_month_category_breakdown/3` | rows of category name, type and total, in the function's order — card bill payments already opened into purchase categories, with the residual "Cartão de Crédito (não detalhado)" row (CL-69) |
   | `recurring_items` | none | `Forecast.list_recurring_items_with_category/1` | label, day of month, amount, active, is_salary, category name |
   | `installments` | none | `Installments.list_installment_groups/1` plus `parcel_value/1`, `remaining_parcels/1`, `remaining_debt/1`, `last_installment_date/1` | description pattern, commitment type, number of installments, total amount, parcel value, remaining parcels, remaining debt, `interest_rate` (null when not recorded), start date, last installment date |
   | `forecast` | optional `horizon_days` (1–120, default the forecast's own default) | `Forecast.project/4`, `Forecast.shortfall_until_salary/1` | starting balance, `zero_date` (null when the balance never reaches zero), `shortfall_until_salary` (`amount`, `salary_date`, `low_date`, or null), and the occurrences (date, label, amount, balance after), at most 100 |
   | `list_accounts` | none | `Accounts.list_accounts/1` (open accounts only) and `Accounting.list_latest_balances/2` | per account: `name` and `balance` (the latest balance row's `final_balance`, null when the account has none) — nothing else |

2. **`execute(user, name, input, opts \\ [])`** — `name` is the tool name
   string, `input` the decoded JSON map (string keys) from the `tool_use`
   block. Returns `{:ok, map}` with a JSON-encodable map (amounts as decimal
   strings, dates as ISO-8601 strings), or `{:error, %{"error" => message}}`
   with a short English message the model can read. It never raises: an
   unknown tool name, a non-map input, a missing required key, an unknown key,
   a wrong type or out-of-range value, an unparsable date, an unknown
   `category`/`account` name, and any exception raised by a context function
   (rescued, logged by tool name and exception module only) all yield the error
   tuple. `opts` accepts `today:` (a `Date`) so the forecast is testable;
   production callers omit it.
3. **User scoping** — every executor receives the `%User{}` and calls only the
   user-first context functions above, which go through `Ownership.scope/2`.
   `category` and `account` names are resolved to ids against that user's own
   `Categories.list_categories/1` / `Accounts.list_accounts/1`, so another
   user's names never match. Input never carries ids, user ids or SQL.
4. **Read-only** — no executor calls an insert, update, delete or a function
   that writes. In particular `Accounting.list_latest_balances/2` heals missing
   current-month balance rows by default (it rebuilds them); both
   `list_accounts` and `forecast` pass `heal: false` (the forecast receives the
   un-healed list through its `:latest_balances` option), so a user with a
   missing balance row still sees no row written. No tool accepts raw SQL or a
   query fragment; `sort_order` and other free-form filter keys are not
   exposed (the transaction list calls `String.to_existing_atom` on
   `sort_order`, so it is fixed to `desc`).
5. **Data minimisation** — no output carries the account's `bank`, an
   installment group's `institution`, internal ids (`id`, `user_id`,
   `account_id`, `category_id`), colours, icons or parser types. Accounts are
   named by `name` only, in every tool.

Not covered (other tasks):

- Sending definitions to the API, `cache_control`, the tool-use loop,
  iteration limit and `tool_result` encoding — CL-77.
- The system prompt, persistence, API client, UI — CL-77, CL-75, CL-74, CL-72.
- Any tool that writes, and any tool beyond the seven above.

## Approach

Files touched:

- `lib/cash_lens/assistant/tools.ex` — new: `definitions/0`, `execute/4`,
  input validation, one private executor and serializer per tool.
- `test/cash_lens/assistant/tools_test.exs` — new, see below.
- `AGENTS.md` — file-map line for `assistant/tools.ex`.

No context module changes: if a needed read is missing, the developer composes
it from existing public functions rather than adding a query in `tools.ex`
(`user_scoping_audit_test.exs` must pass without touching its allow list).

Test criteria (`CashLens.Assistant.ToolsTest`, `async: true`, fixtures for two
users A and B):

- `"definitions/0 lists the seven tools with a name, description and object input schema"`
  — names exactly the seven above; each schema has `"type" => "object"` and
  `"additionalProperties" => false`; `Jason.encode!/1` succeeds.
- One test per tool, `"<tool> returns ..."`, seeding A's data and asserting the
  output fields in the table; every result passes `Jason.encode!/1`.
- `"search_transactions filters by date range, description, category and account name"`.
- `"month_breakdown opens a reconciled card bill into purchase categories"` —
  a bill payment linked (via `CreditCards.link_payment/3`) to card purchases in
  two categories yields those two category rows with the purchase amounts, and
  the unexplained part in "Cartão de Crédito (não detalhado)".
- `"forecast reports zero_date and shortfall_until_salary"` — with `today:`
  fixed, recurring expenses that drive the balance to zero before a salary
  item give a non-null `zero_date` and a `shortfall_until_salary` amount.
- `"every tool scopes to the calling user"` — B has transactions, categories,
  accounts, recurring items and installment groups with distinctive names;
  running every tool as A shows none of B's names or amounts, and
  `search_transactions` with B's account or category name returns an error.
- `"list_accounts returns only name and balance"` — the account has a `bank`
  set; each output entry's keys are exactly `name` and `balance`, and the bank
  string appears in no tool's encoded output.
- `"invalid tool calls return an error map instead of raising"` — unknown
  name, non-map input, missing `year`, unknown key, `month: 13`,
  `date_from: "yesterday"`, `limit: 0` each return `{:error, %{"error" => _}}`.
- `"running every tool writes nothing"` — with an open account that has no
  current-month balance row, the row count of every table in
  `CashLens.Ownership.domain_schemas/0` is the same before and after running
  all seven tools with valid input.
- `mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Behavior changes

none — the tools are internal until CL-77 wires them into `ask/4` and CL-72
shows the assistant; those tasks add the assistant's registry lines. The
existing lines "Every domain table is owned by a user and queries are filtered
through `Ownership.scope/2`" and "The month screen's Despesas show card-bill
payments opened into their purchase categories …" are relied on, not changed.

## Expected Results

- [ ] `CashLens.Assistant.Tools.definitions/0` returns the seven tools (search_transactions, category_history, month_breakdown, recurring_items, installments, forecast, list_accounts), each with a name, description and object input schema, per a named test.
- [ ] Each tool returns the fields in the Scope table from the context functions listed there, in one named passing test per tool.
- [ ] Running every tool as user A never returns user B's data, in the named test `"every tool scopes to the calling user"`.
- [ ] Unknown tool names and invalid input return `{:error, %{"error" => _}}` without raising, in the named test `"invalid tool calls return an error map instead of raising"`.
- [ ] Domain-table row counts are unchanged after running all seven tools, even for an account missing its current-month balance, and no tool input accepts SQL, in the named test `"running every tool writes nothing"`.
- [ ] `list_accounts` entries have exactly the keys `name` and `balance`, and no tool output contains a bank name, in the named test `"list_accounts returns only name and balance"`.
- [ ] `month_breakdown` splits a reconciled card bill into its purchase categories, in the named test `"month_breakdown opens a reconciled card bill into purchase categories"`.
- [ ] `mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Operator Results Coverage

The task arrived with six results from the CL-71 split (none from the
operator directly); each is kept in meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| Tool definitions exist for the seven areas | Scope 1 | 1, 2 |
| Executors call context functions scoped to the user; A never sees B | Scope 2–3 | 2, 3 |
| Invalid/unknown name or input returns an error map; named test | Scope 2 | 4 |
| No writes, no raw SQL; row counts unchanged | Scope 4 | 5 |
| Account output is name and balance only, no bank or number | Scope 1, 5 | 6 |
| Month breakdown splits card spending by category (CL-69) | Scope 1 | 7 |

## Out of Scope

See "Not covered" above. No UI, so no mock.
