# CL-98 — Stop "Nova fatura" from silently overwriting an existing statement

Mock: [`docs/tasks/CL-98-mock.html`](CL-98-mock.html) — the "Nova fatura" modal refusing an existing cycle, and the unchanged success path.

## Scope

**The bug.** The "Nova fatura" modal on `/statements` saves through
`CreditCards.create_manual_statement/3`, which goes through `create_statement/2`. That
function is an upsert: when the card already has a statement for the cycle, it updates that
statement instead of inserting a new one. A cycle matches by account + `competencia`, or by
account + `due_date` among statements with no `competencia`. So a manual submission for a
cycle that already exists:

- overwrites the existing row's `due_date` and `total_a_pagar`, and sets its `source_file`
  to `"manual"`. A blank "Total da fatura" is parsed to `nil`, so the existing total is
  cleared.
- inserts the typed lines into the existing statement (`import_batch_id` = its id).
- shows the flash "Fatura criada." although no row was created.

**This task covers:**

1. Manual creation refuses a cycle that already has a statement. It uses the same lookup key
   `create_statement/2` uses today, and nothing is written: no statement field changes and no
   line is inserted.
2. The modal shows an error that names the existing statement (card, competência, and the
   due date when it has one). It also offers a link that opens that statement's detail. The
   typed header and lines stay in the form, so the user can change the cycle and submit
   again.
3. "Fatura criada." is shown only on the path where a new `credit_card_statements` row was
   inserted.

**This task does not cover:**

- Imports and the backfill (`Ingestor`, `credit_cards.ex` around line 231,
  `mix cash_lens.backfill_statements`). They keep the upsert: re-importing a corrected file
  for the same cycle must still update that cycle's statement. `create_statement/2` itself
  is unchanged.
- A "confirm and merge into the existing statement" flow. The operator's first result allows
  either "error naming the existing statement" or "asked to confirm editing it". This spec
  picks the error plus a link to the existing statement's detail screen. That screen already
  edits the total (`save_total`) and adopts loose lines ("Incluir lançamentos na fatura").
- A database unique index on `(account_id, competencia)`. There is none today, and existing
  data may violate it.
- Changing what "already exists" means. For example, a statement with a different
  `competencia` but the same `due_date` still does not block a new one, as today.

## Approach

**Behavior**

- `create_manual_statement/3` checks for an existing statement first, using the
  `find_existing_statement/4` lookup that `create_statement/2` uses (user-scoped). If one
  exists, it returns `{:error, {:already_exists, %Statement{}}}` carrying that statement,
  and it writes nothing. If none exists, it inserts directly (not through the upsert),
  inserts the lines and runs `Matcher.auto_link/3`, as today. The check and the insert run
  inside the existing `Multi`. Both refusal and failure leave no partial rows.
- An absorbed statement for the cycle still counts as existing.
- In `save_new`, `{:error, {:already_exists, existing}}` keeps the modal open with the
  submitted header and lines. The error banner reads:
  `Já existe uma fatura de <card name> para <format_competencia>[, vencimento <dd/mm/yyyy>]. Nada foi salvo.`
  When the existing statement has no competência, the cycle part is
  `para o vencimento <dd/mm/yyyy>`. Below the text, the banner has a link
  `Abrir fatura existente` (id `open-existing-statement`). The link closes the modal and
  patches to `/statements?id=<existing id>`.
- Any other `{:error, _}` keeps today's message "Não foi possível criar a fatura. Revise
  os valores.".
- The `{:ok, _}` branch, the only branch that flashes "Fatura criada.", is reached only when
  the context inserted a new row. That follows from the context change, and a test proves it.
- `create_statement/2`, imports and the backfill behave exactly as before.

**Files touched**

- `lib/cash_lens/credit_cards.ex`: `create_manual_statement/3` refuses an existing cycle
  with `{:error, {:already_exists, statement}}`, inserts new rows without the upsert, and its
  `@doc` states this.
- `lib/cash_lens_web/live/credit_card_statement_live/index.ex`: `save_new` handles
  `:already_exists`. The modal's error banner can show the existing-statement message and the
  `Abrir fatura existente` link, which closes the modal and opens the detail.
- `test/cash_lens/credit_cards_test.exs`: context tests for the refusal (by competência and
  by due date), with the existing row and the transaction count unchanged, and a test that
  pins the `create_statement/2` upsert.
- `test/cash_lens_web/live/credit_card_statement_live_test.exs`: LiveView tests in
  `describe "manual statement"` for the error text, the absence of "Fatura criada.", the
  unchanged row (including a blank total), and the link target.
- `docs/behavior.md`: the "Credit-card statements" area gets the lines listed under
  Behavior changes.

**Test criteria**

- Context, refusal by competência. An imported statement exists for card + 2026-09-01
  (`source_file` "fatura.pdf", total 100.00, due 2026-09-15, one line).
  `create_manual_statement(user, %{account_id, competencia: ~D[2026-09-01], due_date: ~D[2026-09-20], total_a_pagar: nil}, [one line])`
  returns `{:error, {:already_exists, %Statement{id: ^existing_id}}}`. Re-reading the row
  gives the same `total_a_pagar`, `due_date`, `source_file` and `updated_at`. The statement
  count stays 1, and the transaction count is unchanged.
- Context, refusal by due date. An existing statement with `competencia: nil` and due
  2026-09-15 blocks a manual submission with blank competência and the same due date, with
  the same "nothing changed" assertions.
- Context, happy path. With no existing cycle, the result is still `{:ok, statement}` with
  `source_file == "manual"`, its lines are stamped, and auto-link still runs. The existing
  tenancy test in `credit_cards_tenancy_test.exs` (foreign account → changeset error) stays
  green.
- Context, upsert kept for imports. A new test in `credit_cards_test.exs` shows that a
  second `create_statement/2` for the same account and competência, with a different total,
  updates the first row: same id, new total, statement count 1. I found no test that pins
  this today.
- LiveView. Submit "Nova fatura" with the existing statement's card and `2026-09`, a blank
  "Total da fatura" and one line. The HTML contains "Já existe uma fatura de Nubank para
  Set/26" and "Nada foi salvo.", and does not contain "Fatura criada.". The existing row's
  `total_a_pagar` is still 100.00. No transaction with the typed description exists. The
  `#open-existing-statement` link targets `/statements?id=<existing id>`, and clicking it
  renders that statement's detail with no `#new-statement-modal`.
- LiveView, regression. The existing tests "creates a statement with its lines and marks it
  manual", "a Crédito line is stored positive" and "an existing payment of the exact amount
  is linked on creation" pass unchanged.
- `mix precommit` passes.

## Behavior changes

- changed: Credit-card statements — An imported statement (fatura) is created for an account and cycle, or the existing one for that cycle is updated; a hand-typed one is never merged into an existing cycle. (CL-98)
- added: Credit-card statements — "Nova fatura" refuses a card and cycle that already has a statement, names it with a link to open it, and changes nothing. (CL-98)

## Expected Results

- [ ] Submitting "Nova fatura" for a card and competência that already has a statement leaves that statement's row unchanged (`total_a_pagar`, `due_date`, `source_file`, `updated_at`) and inserts no statement and no transaction.
- [ ] The same refusal applies when competência is blank and an existing statement without a competência has the same card and due date.
- [ ] The refused submission shows "Já existe uma fatura de <card> para <competência>… Nada foi salvo." in the modal, with an `#open-existing-statement` link to `/statements?id=<existing id>`.
- [ ] "Fatura criada." appears only after a submission that inserted a new `credit_card_statements` row, and never after a refused one.
- [ ] A refused submission with a blank "Total da fatura" leaves the existing statement's `total_a_pagar` at its previous value.
- [ ] `create_statement/2` (the import path) still updates the existing statement of a cycle: a new test in `credit_cards_test.exs` asserts the same id and the new total, and `mix precommit` passes.

## Operator Results Coverage

| Operator result | Spec section | Returned result(s) |
|---|---|---|
| Submitting the form for an existing account + competência does not modify it; the user sees an error naming it (or is asked to confirm) | Scope §1–2, Approach › Behavior (the error-with-link option was chosen) | 1, 2, 3 |
| "Fatura criada." only when a row was actually inserted | Scope §3, Approach › Behavior | 4 |
| A blank `total_a_pagar` never clears an existing statement's total | Approach › Test criteria (LiveView) | 5 |

## Out of Scope

- A merge/confirm flow that adds the typed lines to the existing statement.
- A unique DB constraint on statement cycles.
- Any change to import, backfill or `create_statement/2` upsert semantics.
