# CL-64 — Recurring bill paid before its due date counts as paid in the forecast and dashboard

## Scope
In `CashLens.Forecast`, a recurring outflow item whose category already has an outflow transaction in the current month is treated as paid for that month: its current-month occurrence is not projected, whether the due day is past, today, or ahead. Later months project normally. Card accounts count: a payment booked on a credit-card account settles the category.

Dashboard and forecast screens read the same projection (`project/4` -> `upcoming_bills/4`), so fixing the projection fixes both. No UI change.

Not covered: payments filed under another category or none (data fix); income items (positive amount) keep today's behavior; the `latest` ledger-reach guard on overdue bills stays as is.

## Approach
Behavior:
- "Settled" = the category has at least one transaction in the current calendar month with `amount < 0`, on any of the user's accounts (cash or credit card). This replaces the cash-only, sign-agnostic `settled_categories/3`.
- `overdue_occurrences/2` uses the new settled set (so a card payment now clears an overdue bill).
- `project/4` drops, from each active outflow item's `future_occurrences`, any occurrence dated in the current month when the item's category is settled. Occurrences in following months are untouched. Active outflow items only; inactive items are already excluded.
- A bill that is not settled and not yet due is projected as before.

Files touched:
- `lib/cash_lens/forecast.ex`: widen/rename the settled-categories query (all accounts, outflow only); apply it in `overdue?/4` and in the recurring-occurrence step of `project/4`; update the `overdue_occurrences/2` doc to mention early and card payments.
- `test/cash_lens/forecast_test.exs`: new cases below.

Tests:
- Item with day 25, outflow in category on the 10th, today the 15th: no current-month occurrence, next month's present.
- Item due today with an outflow already on the category: current month omitted.
- Item with day passed (overdue case) paid on a credit-card account: not overdue, not projected.
- Unpaid future-day item still projected this month (regression).
- Category with only a positive transaction this month stays projected.
- `upcoming_bills/4` built from such a projection omits the paid bill.
- Existing overdue tests keep passing.

## Expected Results
- [ ] A recurring outflow whose category has an outflow this month, with due day still ahead, has no current-month occurrence in `Forecast.project/4`, and its next-month occurrence is present.
- [ ] The same holds when the due day is today or already past (no overdue entry either).
- [ ] An outflow booked on a credit-card account in the item's category settles the item.
- [ ] A recurring outflow with no outflow in its category this month is still projected or overdue as before.
- [ ] A category with only a positive transaction this month does not settle its item.
- [ ] `Forecast.upcoming_bills/4` does not list a bill settled this month, so the dashboard stops showing it.
- [ ] New tests in `test/cash_lens/forecast_test.exs` cover the above and `mix test` passes.

## Out of Scope
Payments in another category or uncategorized; changing `typical_day`; income items; UI changes.
