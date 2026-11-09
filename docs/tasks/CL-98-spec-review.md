VERDICT: APPROVED

Round 1 (full review) of `docs/tasks/CL-98-spec.md`.

## Blocking Findings

None.

## Suggestions

- **Helper for error text construction**: In `CreditCardStatementLive.Index`, consider extracting the format helper for the existing statement refusal message (e.g. `format_existing_statement_error(existing, cards)`) so that it can be tested in isolation and keeps `save_new` concise.

## Evidence

### Expected results gate
- 6 results, each a single sentence, within the 3–8 result cap.
- All 6 are mechanically verifiable:
  1. Submitting "Nova fatura" for an existing card and competência leaves `total_a_pagar`, `due_date`, `source_file`, and `updated_at` unchanged, and inserts no statement or transaction (DB row assertions).
  2. The refusal applies when competência is blank and an existing statement has no competência but matches account and due date.
  3. LiveView modal error banner contains "Já existe uma fatura de <card> para <competência>… Nada foi salvo." and an `#open-existing-statement` link pointing to `/statements?id=<existing id>`.
  4. "Fatura criada." flash appears only when a new `credit_card_statements` row was inserted, and never on refusal.
  5. Refused submission with blank "Total da fatura" preserves the existing `total_a_pagar`.
  6. `create_statement/2` maintains upsert behavior for imports; verified by a new test in `credit_cards_test.exs`, and `mix precommit` passes.
- All three `operator_expected_results` are completely covered and mapped in the Operator Results Coverage table.

### Architecture & conventions
- Respects multi-tenancy and ownership: `user` is passed as first argument and queries are scoped using `Ownership.scope/2`.
- Maintains context boundaries: DB operations and validations reside in `CashLens.CreditCards`, while UI event handling and error presentation reside in `CashLensWeb.CreditCardStatementLive.Index`.
- Transaction safety: `Multi` is used so that check and insert happen atomically with no partial rows on failure or refusal.
- Import behavior preserved: `create_statement/2` is intentionally untouched to preserve import and backfill upsert semantics.

### Scope & deliverability
- Clean, focused bugfix spanning `credit_cards.ex`, `index.ex`, and their respective test suites.
- Well within single PR scope.

### Behavior registry
- `## Behavior changes` section is present.
- Area "Credit-card statements" checked using `node scripts/behavior.js area "Credit-card statements"`.
- Correctly updates the existing statement creation line to specify it applies to imports, and adds the new line for manual statement refusal.

### UI & Mock
- `docs/tasks/CL-98-mock.html` exists and is comprehensive.
- Covers:
  - Tab 1: Refusal when cycle has statement (account + competência) with pre-filled inputs and `#open-existing-statement` link.
  - Tab 2: Refusal when competência is blank and due date matches.
  - Tab 3: Normal creation (happy path) showing flash message.
  - Tab 4: Prior bug behavior (silent overwrite).
  - Navigation: Clicking `#open-existing-statement` opens the statement detail view stub.
- Mock script avoids bare window globals by accessing elements via `document.getElementById` wrapper `$()`.

### Language
- Spec, approach, test criteria, and expected results are all written in English (with Portuguese reserved strictly for localized domain/UI strings).
