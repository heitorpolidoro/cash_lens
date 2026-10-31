VERDICT: APPROVED

Round 1 (full review) of `docs/tasks/CL-87-spec.md`.

## Blocking Findings
None.

## Suggestions
- **Duplicate ids in `order_ids`** (Approach › Link): the spec does not say what `link_orders/3`
  does with `[o1, o1]`. If the duplicate is counted twice by the sum rule, a single order could
  "explain" a line of twice its amount, which breaks the "every link is complete" property the
  spec claims. Suggest stating that duplicates are de-duplicated before the sum rule (or return
  `{:error, :amount_mismatch}`) and adding a one-line test for it.
- **Error precedence** (Approach › Link): when several errors apply at once (e.g. one order is
  foreign and another is already linked), the spec lists the errors but not explicitly their order.
  The bullet order (`:not_found` → `:invalid_line` → `:not_an_order` → `:already_linked` →
  `:amount_mismatch`) reads as the intended precedence; stating it as such would remove any doubt.
- **"An unexpected argument"** (Approach › Mix task): `Ownership.operator_parse_args/1` uses
  `OptionParser.parse(strict: [user: :string])` and silently drops unknown switches (`--foo`) into
  the discarded `invalid` list, so only stray positional args reach `rest`. Say which one triggers
  the usage/exit 2 (non-empty `rest`, matching `mix cash_lens.import`), or accept that `--foo` is
  ignored.
- **Compound expected results**: results 2, 4 and 7 each pair two sides of one rule (accept/refuse,
  link/skip, cross-user link/unlink + matcher isolation). Each names its tests and is mechanically
  verifiable, and splitting them would push the list past eight while they mirror the operator's
  own combined results, so this is not blocking.
- **Categorized orders vs. `get_historical_category_summary/2`** (Existing parent consumers): after
  this task the paying line stays in that summary even when linked. If orders are ever categorized
  (out of scope here; part 3 / later), both the line and its orders would count. Part 3 should own
  that decision explicitly; a one-line note in Out of Scope pointing there would help.

## Evidence

### Expected results gate
- 8 results, each one sentence, each naming the ExUnit test (or mix task test) that verifies it —
  within the 3–8 cap and mechanically verifiable.
- Each is producible by the spec: link/sum rule/unlink (Approach › Link, Unlink), matcher one-to-one
  and 5-day window (Automatic matcher), idempotency (inputs exclude linked orders and lines with a
  linked order), summary line format (Mix task), tenancy via `Ownership.scope/2`, summary unchanged
  (Existing parent consumers).
- Operator results (7) all survive:
  1. one-order link to card charge or Pix line → ER1; test criteria cover both a card-charge and a
     Pix-on-cash-account line.
  2. several orders summing / error and no row changed → ER2.
  3. unlink → ER3.
  4. matcher: same amount, ±5 days, skip ambiguity on either side → ER4 (both negative, so "equal"
     equals "same absolute amount"; window inclusive both ways, test checks day 5 vs day 6).
  5. second run no new links, never re-proposes linked order or line → ER5 + test criterion "a line
     already linked by hand never gets a second order".
  6. mix task pinned user, summary with linked/skipped counts → ER6.
  7. two-user tenancy through `Ownership.scope/2`, cross-user link refused → ER7 + Approach › Link.

### Global-rule check (`exclude_transactions_with_children/2`)
- `lib/cash_lens/transactions.ex:1111` — private helper; its only caller is the historical category
  summary query (`:1060`). Changing it to ignore order-ledger children affects nothing else.
- `exclude_transactions_with_cash_children/2` (`:1128`) filters children through
  `Scopes.cash_accounts_only/2`; once CL-84 adds `is_order_ledger == false` to
  `cash_account_binding/2`, ledger children are ignored there — the spec's claim holds given CL-84.
- Month-screen card-bill detail (`detailed_payments_query` / `detailed_children_query`, `:756–802`)
  only consider children on `is_credit_card` accounts — orders are not, so unaffected.
- `retry_credit_card_matching` (`:1579`) reads only `cartao-de-credito` lines, which are never
  eligible lines — unaffected.
- `CreditCards.link_payment/unlink_payment` (`credit_cards.ex:885–968`) write
  `parent_transaction_id` only on rows whose `import_batch_id` is in the statement's cycle; orders
  have none, and the card charge's own parent (bill payment) is untouched by order links.
- `ranked_candidates` (`credit_cards.ex:1010`) and `Matcher.exact_amount_payments` (`matcher.ex:42`)
  filter on the payment's own `parent_transaction_id`; linking orders sets the order's, not the
  line's, so bill-payment candidacy is unchanged (CL-84 already removes ledger accounts there).
- No other `parent_transaction_id` reader exists under `lib/`.

### Architecture / conventions
- Mix task follows the existing pattern (`operator_parse_args/1` + `operator_user!/1`, usage + exit
  `{:shutdown, 2}`, as in `lib/mix/tasks/cash_lens.import.ex`).
- All reads through `Ownership.scope/2`; `user_scoping_audit_test.exs` scans `lib/` for unscoped
  `Repo.*` calls, so new modules must use `Ownership.scope(` or `user_id` in each query function —
  the spec requires `mix precommit` including that test.
- No migration: reuses `transactions.parent_transaction_id` (already validated with
  `Ownership.validate_owned/3` in `Transaction.changeset`).
- Depends on CL-84 (`accounts.is_order_ledger`, `lib/cash_lens/mercado_livre.ex`), which is not on
  this branch yet (CL-84 is in `spec_approval`); `blockedBy: ["CL-84"]` covers it.

### Behavior registry
- `## Behavior changes` present with two `added:` lines under Transactions. Read areas Transactions,
  Credit-card statements, Installments, Balances and accounting (lines 12–88 of
  `docs/behavior.md`). No existing line is contradicted: the month-screen card-bill line (88) only
  concerns card-account children; the installment-marker lines are consistent with excluding
  installment charges from candidates.

### Scope
- Domain layer only (link, unlink, matcher, mix task, one helper change) — PR-sized. Task is a part
  of a part (CL-87 → CL-85 → CL-82), so `NEEDS_SPLIT` is not available; none needed.

### UI / mock
- No user-visible change (UI is CL-85 part 2/3). No mock required.

### Language
- Spec and expected results in English.

QUESTIONS:
