VERDICT: APPROVED

Task: CL-119 — Require zero balance to close an account and warn on existing non-zero closed accounts
Branch: `meridian/CL-119` @ `eb0e337` (`feat(CL-119): require zero balance to close an account`)
Date: 2026-12-08

## What was exercised

1. Full `mix quality_check` (ecto.create/migrate, provision, `compile --warnings-as-errors`, `deps.unlock --unused`, `format --check-formatted`, `credo --strict`, `mix test`) in the task worktree — see "Test suite" below.
2. Code inspection of the diff `master...HEAD` (lib + tests).
3. Browser (Playwright) against a throwaway dev server started from the worktree on `127.0.0.1:4555` (`mix run --no-start` with the endpoint re-pointed, `CASH_LENS_DEV_LOGIN_AS` auto-login, assets built with `mix assets.build`) against the local dev database. No data was written: every closing attempt exercised is one the task must refuse, and the DB state was re-read afterwards.

Dev DB state used (read via `mix run` with the RLS user pinned):
- `BB MM Ouro` — closed, `balance` 8235.92, latest `Balance.final_balance` **0.00** → must *not* warn.
- `Previdência` — open, investment, current balance 1464.61 → closing must be refused.
- No closed account with a non-zero current balance exists in the dev DB, so the positive banner/badge case is verified through the LiveView tests (they render the full page HTML) and code reading, not a screenshot.

## Technical Criteria Checked

- [x] TC-1 — verified via reading `test/cash_lens/accounts_test.exs` (diff) and running `mix quality_check`: tests `update_account/3 refuses to close an account whose latest final balance is non-zero` (two balance rows, latest 42.10 → `{:error, changeset}` with `errors_on(changeset).is_closed`, account still open) and `... with no balance row and a non-zero initial balance` (120.50 → error on `:is_closed`). Implementation `validate_zero_balance_on_close/3` adds the error on `:is_closed`; `Repo.update` short-circuits on an invalid changeset. Live-system confirmation: both UI paths below returned the error and `Previdência` stayed `is_closed: false`.
- [x] TC-2 — verified via the same file: `closes an account whose latest final balance is zero` (initial 500.00, final `"0.00"` → `{:ok, %Account{is_closed: true}}`), `closes an account with no balance row and a zero initial balance` (`"0"`), `open accounts with a zero balance can be created and updated`, plus `takes an initial balance change in the same call into account` (30.00 + (70.00 − 100.00) = 0 → ok; 0 + 5 → error) and `leaves reopening and editing closed accounts unrestricted`. All pass in the suite run.
- [x] TC-3 — verified via `test/cash_lens_web/live/account_live_test.exs` `closing a non-zero account from the modal keeps it open and shows the error` (submits `#account-form` with `is_closed: true`, asserts the message, `#account-form` still present, DB `is_closed` false) and in the browser: `/accounts/<Previdência>/edit` → tick `Conta encerrada?` → `Salvar Conta` → modal stays open, paragraph "não é possível encerrar uma conta com saldo diferente de zero" rendered directly under the checkbox (screenshot `docs/tasks/qa/CL-119-modal-error.png`); DB re-read: `Previdência` still open.
- [x] TC-4 — verified via test `refuses to archive an account with a non-zero balance` (renders flash text, refutes "Conta não encontrada", DB still open, card still present) and in the browser: clicking `Arquivar conta` on `Previdência` on `/accounts` → `role="alert"` flash "Não é possível encerrar uma conta com saldo diferente de zero.", card still listed under Investimentos with Saldo Atual R$ 1.464,61 (screenshot `docs/tasks/qa/CL-119-toggle-archive-error.png`).
- [x] TC-5 — verified via tests `warns about a closed account that still has a balance, even with closed accounts hidden` (`#closed-nonzero-warning[role="alert"]` present with name, "33,40" and `href="/accounts/<id>/edit"`, then badge `[data-role=closed-nonzero-badge]` on the card once `show_closed` is on), `the warning reads the latest calculated balance, not the initial one` (initial 50.00 but final 0 → no warning), `no warning for closed accounts with a zero balance` (bank + credit card, with and without `show_closed`), `warns on a closed credit card that still has a balance`, `order-ledger accounts never trigger the warning`. Browser negative case: `/accounts` with `BB MM Ouro` (closed, final 0.00, initial 8235.92) → no `#closed-nonzero-warning` in `<main>`, and with "Mostrar contas encerradas" on, its card shows only the `Encerrada` chip, no `Saldo ≠ 0` badge (screenshot `docs/tasks/qa/CL-119-show-closed-no-warning.png`). This also confirms the warning uses the latest calculated balance rather than the initial one.

## Product Acceptance Criteria

- AC-1 — PASS (TC-1, TC-2)
- AC-2 — PASS (TC-3, TC-4)
- AC-3 — PASS (TC-5)

## Expected Results Checked

- [x] `Accounts.update_account/3` returns an error changeset when closing a non-zero account (latest `final_balance` or initial balance fallback) — verified via unit tests (TC-1) run in `mix quality_check`, and via the two UI paths against the dev DB (`Previdência` refused, remains open).
- [x] `Accounts.update_account/3` succeeds when closing a zero-balance account — verified via unit tests (TC-2) and the updated LiveView tests `archives an active account` / `closing the account from the modal archives it`, which now close `balance: "0"` fixtures successfully.
- [x] Creating and updating open accounts with a zero balance works — verified via unit test `open accounts with a zero balance can be created and updated`; by code, the validation only fires when `is_closed` changes to `true` on an open account (`validate_zero_balance_on_close/3` second clause is a passthrough).
- [x] Submitting the FormComponent with `Conta encerrada` checked on a non-zero account keeps it open and shows a clear error — verified in the browser and by test (TC-3).
- [x] `toggle_archive` on a non-zero account keeps it open and shows a clear error flash — verified in the browser and by test (TC-4). The previous generic "Conta não encontrada." fallback is no longer hit for this case.
- [x] `/accounts` warns for already-closed non-zero accounts and not for zero-balance closed ones — positive case by LiveView tests (banner + card badge, bank and credit card, order ledger excluded), negative case in the browser against real data (TC-5).

## Test suite

`mix quality_check` (test env) in the worktree, run by me (not taken from any report):

- `ecto.create`, `ecto.migrate`, `cash_lens.db.provision`, `compile --warnings-as-errors`, `deps.unlock --unused`, `format --check-formatted`, `credo --strict`: all passed (the alias reached `mix test`, which only happens when every earlier step succeeds; the process exited 0).
- `mix test`: `2722 tests, 14 failures, 5 excluded, 1 skipped` in 1243 s.
- `mix test --failed` immediately afterwards: `14 tests, 2 failures` — 12 of the 14 were transient (the full run logged two `Postgrex.Protocol ... disconnected: client exited` events during the long sync phase; those tests pass when re-run).
- The 2 persistent failures are both in `test/cash_lens_web/live/installment_live_test.exs` (`:467` "parcelas pagas reaches a contract that began before the statement" — expects "Parcela 81 de 360", renders "Parcela 83 de 360"; `:688` "shows type badges, outstanding balance and payoff month" — a 10-month financing starting 2026-01 is no longer listed). Both are calendar-dependent (today is 2026-12-08: the first drifts by exactly the two months since the fixture's Sep/2026 anchor, the second's contract ended Oct/2026). Neither the test file nor any installment module is touched by this task (`git diff master...HEAD --stat` on those paths is empty; the file was last changed in CL-109 on 2026-11-20), so they are pre-existing failures on the base branch, not a regression of CL-119. Listed under Suggestions.
- The task's own declared test files run alone: `mix test test/cash_lens/accounts_test.exs test/cash_lens_web/live/account_live_test.exs test/cash_lens_web/live/account_links_live_test.exs test/cash_lens/accounting_test.exs` → `126 tests, 0 failures`.

## Registry lines checked

Areas touched: **Accounts** (spec scope) and **Balances and accounting** (balance lookup used by the validation).

Accounts:
- Accounts are listed as cards, create/edit open as a modal over the list — pass (browser: cards under Contas Bancárias / Investimentos / Cartões; `/accounts/:id/edit` opened the modal over the list).
- `is_credit_card` flag; cash-only queries exclude credit-card and order-ledger accounts, which are not listed on `/accounts` — pass. `load_accounts/1` now reads `Accounts.list_accounts/1` once and partitions it; bank/investment sections reject `is_credit_card or is_order_ledger`, credit cards filter `is_credit_card`, which matches the former `list_bank_accounts/list_credit_cards` sets and ordering (`in_display_order/1` is shared). Browser showed 3 bank + 4 investment + 4 cards, no order-ledger card; test `order-ledger accounts never trigger the warning` passes.
- Accounts can be linked to each other — pass (`account_links_live_test.exs` updated to zero the member before closing; suite green).
- Account detail page at `/accounts/:id` — not touched by the diff; `AccountLive.Show` unchanged.
- Another user's account is never read or changed — pass; `update_account/3` still goes through `fetch_owned/2`, and the balance lookup uses `get_latest_balance_for_account(user, id)` (tenancy tests in the suite).
- Closing an account requires a zero current balance, and already-closed non-zero accounts warn on /accounts (CL-119) — pass (the task's own line; verified above).

Balances and accounting:
- Balance row per account/month chained from the previous — unaffected; `accounting_test.exs` changes only create closed fixtures directly instead of closing via `update_account/3`, and the rebuild assertions are unchanged.
- All of an account's balances can be rebuilt; closed account missing its balance is not rebuilt; rebuild stops at last transaction month for a closed account — pass in the suite.
- Balance recalculation worker, balance adjuster, balances screen, month screen lines — not touched by the diff; covered by the full suite.

## Registry file check

No `package.json` in this project, so there is no `test:registry` script to run. The single registry line the diff adds (`docs/behavior.md`, Accounts area) is well formed: one line, area heading present, backticked source path, `(CL-119)` suffix, and it is exactly the line declared under the spec's `## Behavior changes`.

## Blocking Findings

None.

## Suggestions

- Board-state, not this task: `test/cash_lens_web/live/installment_live_test.exs:467` and `:688` fail on today's date (2026-12-08) regardless of branch — they anchor on fixed 2026 dates and on "today". Worth a follow-up task to pin the clock in those tests. Also, the full suite showed 12 transient failures tied to Postgrex disconnects during the ~20-minute sync phase; all passed on `mix test --failed`.
- The warning banner is only verifiable with real data once a closed non-zero account exists; the dev DB currently has none, so the positive case rests on the LiveView tests. Nothing to change in the task.
- `?show_closed=true` in the URL does not enable the closed-accounts view (only the checkbox does). Pre-existing behaviour, out of scope here.
- QA artefacts left untracked for the operator's reference, not for commit: `docs/tasks/qa/CL-119-*.png` (three screenshots). The two throwaway `mix run tmp/qa/serve.exs` beam processes (pids 71787, 73157) could not be killed from this headless run (`kill` needs approval); they exit when the run's background timeout fires. The `tmp/qa` scripts were removed.

## Path exercised

```mermaid
flowchart TD
  A["/accounts (dev DB)"] --> B["No closed-nonzero banner: pass"]
  A --> C["Arquivar conta on Previdencia (1464.61)"]
  C --> D["Flash: nao e possivel encerrar...: pass"]
  D --> E["Card still open, DB is_closed=false: pass"]
  A --> F["Edit modal Previdencia, tick Conta encerrada, Salvar"]
  F --> G["Error under checkbox, modal stays open: pass"]
  G --> H["DB is_closed=false: pass"]
  A --> I["Mostrar contas encerradas on"]
  I --> J["BB MM Ouro (final 0.00): Encerrada chip, no Saldo badge: pass"]
```
