# CL-67 — Show how much is missing to reach the next salary without going broke

## Scope
When the projection has a bankruptcy date, the "Projeção de Falência" card says how much money is needed to stay above zero until the salary that follows it. Same card on the dashboard and `/forecast`. Not covered: any change to the projection, `zero_date`, severity bands, or `next_income_date/1`.

## Approach
**Behavior — `Forecast.shortfall_until_salary(projection)`** (public, in `lib/cash_lens/forecast.ex`):
- `nil` when `zero_date` is nil.
- Salary = first occurrence with `item.is_salary` dated strictly after `zero_date`. None in the horizon → `nil`. It never uses the today+30 fallback.
- Lowest daily balance from today through the day before the salary date (same daily series and tie-rule as `trough/2`, so `days` = days from today to the eve). The worst day can precede the eve; use it, not the eve balance.
- Returns `%{amount: max(0, -lowest), salary_date:, low_date:}`. `amount` is a non-negative Decimal; the earliest date wins a tie.
- `daily_balances/2` anchors on `Date.utc_today()`, so tests must build dates relative to it.

**Behavior — card** (`lib/cash_lens_web/components/bankruptcy_card.ex`):
- `assigns_from/4` adds `shortfall` (the map or nil) and `salary_marked?` (any occurrence in the projection has `is_salary`). Add both as attrs on `bankruptcy_card/1`, with defaults so existing callers/tests still render.
- With a bankruptcy date and a shortfall with `amount > 0`: an extra line below the caption, `data-role="salary-shortfall"`: "Faltam R$ 1.234,56 para chegar ao salário de 05/11" (`format_currency`, `format_date` style of the card; DD/MM).
- Amount exactly 0: the line reads "Saldo chega a zero antes do salário de 05/11" — never "R$ 0,00" or "R$ 0,01".
- With a bankruptcy date, no shortfall and no salary marked (`salary_marked?` false): hint line `data-role="salary-hint"`: "Marque o salário principal para ver quanto falta".
- Salary marked but none after `zero_date` in the horizon: no extra line.
- No bankruptcy date: card renders exactly as today.
- Line uses the card's existing ink classes (no own hue), as the severity tint requires.

**Files touched**
- `lib/cash_lens/forecast.ex`: add `shortfall_until_salary/1`.
- `lib/cash_lens_web/components/bankruptcy_card.ex`: new assigns, attrs, and the line.
- Dashboard (`PageController.home`) and `/forecast` LiveView already call `assigns_from`; verify they pass the assigns through to the component (adjust only if they list attrs explicitly).
- `test/cash_lens/forecast_test.exs` (or the existing forecast test file): function tests.
- `test/cash_lens_web/components/bankruptcy_card_test.exs`: rendering tests.
- `docs/tasks/CL-67-mock.html`: visual reference.

**Test criteria**
- Function: nil without `zero_date`; salary after `zero_date` chosen (a salary before it is skipped); amount from the lowest day when it precedes the eve; nil with no later salary; nil with no salary at all (no fallback); lowest exactly 0 → amount 0.
- Component: amount line, zero-text, hint, no extra line for marked-but-out-of-horizon, unchanged card when `zero_date` is nil; at least one test through `assigns_from` shows dashboard and `/forecast` get the same assigns.

## Behavior changes
none (no behavior registry)

## Expected Results
- [ ] `Forecast.shortfall_until_salary/1` returns nil when the projection has no `zero_date`, and nil when no `is_salary` occurrence exists after `zero_date` in the horizon (no today+30 fallback).
- [ ] With a `zero_date`, it uses the first salary occurrence dated after it and returns `amount` = minus the lowest daily balance from today through the day before that salary, plus `salary_date` and `low_date`.
- [ ] When the lowest balance falls before the eve of the salary, `amount` and `low_date` reflect that day, not the eve.
- [ ] A worst balance of exactly 0,00 yields `amount` 0 and the card shows "Saldo chega a zero antes do salário de DD/MM", never "R$ 0,00".
- [ ] The card shows "Faltam R$ X para chegar ao salário de DD/MM" (`data-role="salary-shortfall"`) when there is a bankruptcy date and a later salary, identically on the dashboard and `/forecast`.
- [ ] With a bankruptcy date and no salary marked, the card shows the hint "Marque o salário principal para ver quanto falta" instead of an amount; with no bankruptcy it is unchanged.
- [ ] The new tests and the existing suite pass with `mix test`.

## Out of Scope
Changing the projection, `zero_date`, severity bands or `next_income_date/1`; suggesting how to cover the shortfall.
