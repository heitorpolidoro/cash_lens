# CL-117 — Category keywords and transfer rule patterns with `^` and `$` anchors

## Scope

This task adds optional start (`^`) and end (`$`) anchor support to category auto-categorization keywords and `TransferRule` `description_patterns`, keeping all other characters strictly literal:

- **Unanchored (`X`)**: normalized description contains `X` (preserves existing behavior for all existing rules without `^`/`$`).
- **Start-anchored (`^X`)**: normalized description starts with `X`.
- **End-anchored (`X$`)**: normalized description ends with `X`.
- **Exact (`^X$`)**: normalized description equals `X`.

Matching remains case-insensitive against the normalized description (upcased, internal whitespace runs collapsed to a single space, trimmed). The same matcher is shared by `AutoCategorizer` (both category keywords and transfer rules), `TransferRuleApplier`, and `Categories.keyword_conflicts/1`. The category form modals and the transfer-rule modal display a concise inline syntax hint.

**Does not cover:** whole-word boundaries (`\b`), full regular expressions, escaping `^`/`$` as anchors, or changing `BulkIgnorePattern` (which already uses full regex).

## Approach

### Behavior

1. **Shared pattern matcher (`CashLens.Transactions.PatternMatcher`)**
   - **Description normalization**: `nil` becomes `""`; otherwise upcase, collapse whitespace runs (`\s+` Unicode) to a single space, and trim.
   - **Pattern parsing**: trim outer whitespace, collapse internal whitespace runs to a single space, and upcase. Check for at most one leading `^` (`starts?: true`) and at most one trailing `$` (`ends?: true`), strip those anchor(s), and trim the remaining body (so accidental spacing like `^ IOF` or `IOF $` normalizes cleanly against a trimmed description).
   - **Degenerate patterns**: if the stripped body is `""` (e.g., `""`, `"   "`, `"^"`, `"$"`, `"^$"`), matching always returns `false` so a bare anchor never matches every transaction.
   - **Literal semantics**: no regex engine is used. Matching dispatches to `String.contains?/2`, `String.starts_with?/2`, `String.ends_with?/2`, or `==`. Characters such as `.`, `*`, `+`, `?`, `(`, `)`, `[`, `]`, `\`, `%`, `_`, and mid-string `^` or `$` (e.g. `PREF. SAO JOSE`, `PAG*ALEX`, `R$ 100`) are matched literally.
   - **Subsumption helper (`shadows?/2`)**: reports whether every description matching pattern `b` also matches pattern `a` (both non-empty bodies):
     - `a` unanchored: `b.body` contains `a.body` (any anchors on `b`).
     - `a` start-anchored (`^X`): `b` is start-anchored and `b.body` starts with `a.body`.
     - `a` end-anchored (`X$`): `b` is end-anchored and `b.body` ends with `a.body`.
     - `a` exact (`^X$`): `b` is exact and `b.body == a.body`.

2. **Auto-categorization (`CashLens.Transactions.AutoCategorizer`)**
   - Category keyword matching splits `category.keywords` on `,`, `\n`, `\r\n` and evaluates each entry via `PatternMatcher.match?/2` against the normalized description.
   - `check_transfer_rules/2` loads the user's `TransferRule` records for `r.source_account_id == ^account_id` (via `Ownership.scope(TransferRule, user)`) and evaluates `r.description_patterns` in Elixir with `PatternMatcher.matches_any?/2` instead of SQL `LIKE '%' || lower(p) || '%'`. This guarantees identical anchor, whitespace-normalization, and literal-character semantics (including literal `%` and `_`) between category keywords and transfer rules.

3. **Transfer rule application (`CashLens.Transactions.TransferRuleApplier`)**
   - `apply_rules_to_transaction/3` evaluates each rule's `description_patterns` using `PatternMatcher.matches_any?/2` against `tx.description`, replacing the current `String.contains?(String.downcase(...), ...)` check. `apply_rules/2`, `maybe_apply_rule/2`, and `Transactions.reapply_transfer_rules/1` all inherit the new semantics automatically.

4. **Category keyword conflict detection (`CashLens.Categories`)**
   - `keyword_conflicts/1` parses each keyword via `PatternMatcher` and uses `PatternMatcher.shadows?/2` (with the existing `a.category.id < b.category.id` tie-break when two patterns are canonically identical, setting `exact?: true`).
   - Empty/bare-anchor entries never produce conflicts.
   - All existing unanchored conflict cases behave identically; anchored keywords like `^IOF` no longer conflict with `EMPORIOFLOR`, while `^IOF` vs `^IOF ADICIONAL` and `IOF` vs `^IOF` are still flagged.

5. **UI syntax hints** (see interactive mockup: `docs/tasks/CL-117-mock.html`)
   - **Category form modal** (`CategoryLive.FormComponent`): update the helper paragraph below `keywords` (with `id="category-form-keywords-hint"`) to explain `^termo` (começa com), `termo$` (termina com), `^termo$` (exato), unanchored (contém), and that all other characters are literal.
   - **Quick-category modal** (`TransactionLive.QuickCategoryComponent`): update the helper paragraph below `keywords` with the same concise hint.
   - **Transfer rule modal** (`AutomationLive.Index`): add the same concise hint (`id="transfer-rule-patterns-hint"`) below `description_patterns_raw` so users see that transfer-rule patterns share the literal + `^`/`$` syntax (distinct from full regex on the Exclusions tab).

### Files Touched

- `lib/cash_lens/transactions/pattern_matcher.ex` — New module implementing description normalization, `^`/`$` pattern parsing, `match?/2`, `matches_any?/2`, and `shadows?/2`.
- `lib/cash_lens/transactions/auto_categorizer.ex` — Use `PatternMatcher` for category keywords and replace the SQL `LIKE` fragment in `check_transfer_rules/2` with scoped `TransferRule` loading + `PatternMatcher`.
- `lib/cash_lens/transactions/transfer_rule_applier.ex` — Use `PatternMatcher` when matching `rule.description_patterns`.
- `lib/cash_lens/categories.ex` — Update `keyword_conflicts/1` to use `PatternMatcher` parsing and `shadows?/2`.
- `lib/cash_lens_web/live/category_live/form_component.ex` — Add `id="category-form-keywords-hint"` with the `^`/`$` anchor syntax hint under the keywords textarea.
- `lib/cash_lens_web/live/transaction_live/quick_category_component.ex` — Update the keywords helper text with the same `^`/`$` syntax hint.
- `lib/cash_lens_web/live/automation_live/index.ex` — Add `id="transfer-rule-patterns-hint"` with the `^`/`$` syntax hint under the transfer rule patterns input.
- `test/cash_lens/transactions/pattern_matcher_test.exs` — New unit test suite for `PatternMatcher`.
- `test/cash_lens/transactions/auto_categorizer_test.exs` — Add tests for anchored category keywords, literal punctuation, and anchored `TransferRule` patterns.
- `test/cash_lens/transactions/transfer_rule_applier_test.exs` — Add tests for anchored `TransferRule` patterns and whitespace normalization.
- `test/cash_lens/categories_test.exs` — Add tests for anchored `keyword_conflicts/1` and `keyword_conflicts_for/3`.
- `test/cash_lens_web/live/category_live_test.exs` — Assert `#category-form-keywords-hint` renders the anchor syntax hint.
- `test/cash_lens_web/live/automation_live/index_test.exs` — Assert `#transfer-rule-patterns-hint` renders the anchor syntax hint in the transfer-rule modal.

### Test Criteria

- Unit tests in `pattern_matcher_test.exs` cover all four anchor modes, case/whitespace normalization, literal regex and SQL metacharacters, mid-string `^`/`$`, degenerate empty/bare-anchor inputs, and `shadows?/2`.
- Integration tests in `auto_categorizer_test.exs` verify the real-world `^IOF` vs `EmporioFlorDeYpe` case, `IOF$`, `^IOF$`, `PREF. SAO JOSE` literal dot, unchanged unanchored keywords, and anchored `TransferRule` matching.
- Integration tests in `transfer_rule_applier_test.exs` verify `^X`, `X$`, `^X$`, and whitespace-normalized matching in `apply_rules/2` and `maybe_apply_rule/2`.
- Unit tests in `categories_test.exs` verify anchor-aware conflict detection without breaking any existing unanchored conflict tests.
- LiveView tests in `category_live_test.exs` and `automation_live/index_test.exs` verify the syntax hints render in both modals.
- `mix quality_check` passes cleanly.

## Behavior changes

- changed: Transactions — Auto-categorization rules classify transactions by their normalized description using case-insensitive literal keywords with optional `^` (starts-with), `$` (ends-with), and `^…$` (exact) anchors. (CL-117)
- changed: Transfers — Transfer rule `description_patterns` match normalized transaction descriptions using the same case-insensitive literal and `^`/`$` anchor syntax as category keywords. (CL-117)

## Acceptance Criteria

- [ ] **AC-1** — Category keywords without anchors keep case-insensitive substring matching, while `^X` matches only descriptions starting with `X`, `X$` matches only descriptions ending with `X`, and `^X$` matches only equal descriptions; all other punctuation (such as `.` or `*`) is treated literally.
- [ ] **AC-2** — Transfer rule `description_patterns` use the same literal and `^`/`$` anchor matching semantics in both auto-categorization and transfer-rule application.
- [ ] **AC-3** — Category keyword conflict detection accounts for `^`/`$` anchors so disjoint anchored keywords produce no false warnings while genuinely shadowed keywords are still reported.
- [ ] **AC-4** — The category form modal on `/categories`, the quick-category modal, and the transfer-rule modal on `/automation` display an inline hint documenting the `^termo`, `termo$`, and `^termo$` syntax and literal matching.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/transactions/pattern_matcher_test.exs` passes, covering unanchored contains, `^X`, `X$`, `^X$`, case/whitespace normalization, literal `.` / `*` / `%` / `_` / mid-string `^`/`$`, and empty/bare-anchor patterns (`""`, `"^"`, `"$"`, `"^$"`) returning `false`.
- [ ] **TC-2** → AC-1 — `test/cash_lens/transactions/auto_categorizer_test.exs` passes, verifying `^IOF` matches `"IOF - 12/11"` and `"  iof   diario "` while rejecting `"EmporioFlorDeYpe"` and `"TAXA IOF"`, `IOF$` and `^IOF$` match only suffix/exact descriptions, `"PREF. SAO JOSE"` treats `.` literally, and existing unanchored keyword tests remain green.
- [ ] **TC-3** → AC-2 — `test/cash_lens/transactions/auto_categorizer_test.exs` and `test/cash_lens/transactions/transfer_rule_applier_test.exs` pass, verifying `TransferRule` `description_patterns` with `^X`, `X$`, `^X$`, literal `.` / `%`, and unanchored substrings behave identically in both modules.
- [ ] **TC-4** → AC-3 — `test/cash_lens/categories_test.exs` passes, verifying `Categories.keyword_conflicts/1` reports no conflict between `^IOF` and `EMPORIOFLOR`, flags `^IOF` vs `^IOF ADICIONAL` and `IOF` vs `^IOF`, ignores bare anchors, and keeps all existing unanchored conflict tests green.
- [ ] **TC-5** → AC-4 — `test/cash_lens_web/live/category_live_test.exs` and `test/cash_lens_web/live/automation_live/index_test.exs` pass, asserting the `^termo`, `termo$`, and `^termo$` hint text is rendered in `#category-form-keywords-hint` and `#transfer-rule-patterns-hint`.

## Expected Results

- [ ] `CashLens.Transactions.PatternMatcher` unit tests pass for unanchored contains, `^X`, `X$`, `^X$`, case/whitespace normalization, literal punctuation (`.`, `*`, `%`, `_`, mid-string `^`/`$`), and empty/bare-anchor patterns (`""`, `"^"`, `"$"`, `"^$"`) returning `false`.
- [ ] `CashLens.Transactions.AutoCategorizer.categorize/2` matches category keywords using `^`/`$` anchors and literal punctuation (e.g., `^IOF` matches `"IOF ADICIONAL"` and rejects `"EmporioFlorDeYpe"`), while preserving existing unanchored keyword matching.
- [ ] `TransferRule` `description_patterns` use the same `^`/`$` anchor and normalization semantics in both `AutoCategorizer.categorize/2` and `TransferRuleApplier` (`apply_rules/2` and `maybe_apply_rule/2`).
- [ ] `Categories.keyword_conflicts/1` respects `^`/`$` anchors, avoiding false conflicts on disjoint anchored patterns while still flagging shadowed patterns and keeping existing unanchored behavior.
- [ ] The category form modal on `/categories`, the quick-category modal, and the transfer-rule modal on `/automation` display an inline hint documenting `^termo`, `termo$`, `^termo$`, and literal matching.
- [ ] `mix quality_check` passes with zero warnings, formatting issues, or Credo violations.

## Out of Scope

- Whole-word boundary matching (explicitly excluded by operator decision).
- Full regular expression support in category keywords or transfer rule patterns.
- Changes to `BulkIgnorePattern` (already full regex).
- Database migrations or automatic rewriting of existing stored keywords/patterns.
