defmodule CashLensWeb.MonthLive.MonthData do
  @moduledoc """
  What the month closing screen (`/months/:year/:month`) shows: the period it
  reads from the route and the query string, and the figures of one month or of
  two months compared.

  `CashLensWeb.MonthLive.Show` renders from these, and the financial assistant
  describes the screen from the same ones (`CashLens.Assistant.ScreenContext`),
  so the two always agree. Every read is scoped to `user`.

  A period is a `{year, month}` tuple. The comparison pair is kept strictly
  chronological — base before analysis — so its deltas always read
  *analysis − base*.
  """

  alias CashLens.Accounting
  alias CashLens.ExchangeRates
  alias CashLens.Transactions

  # `list_balances/3` is paginated; one month never has more rows than the number
  # of accounts, so a single generous page covers it.
  @balances_page_size 500

  @doc """
  Parses the route's year and month; `:error` for anything that is not a real
  month, which the screen answers by redirecting to the current one.
  """
  def parse_period(year, month) do
    with {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         true <- month in 1..12,
         {:ok, _date} <- Date.new(year, month, 1) do
      {:ok, {year, month}}
    else
      _ -> :error
    end
  end

  @doc """
  The base month of the comparison named by `compare_year`/`compare_month`, or
  `nil` when the params do not hold a valid pair.

  A malformed compare pair degrades to "no comparison"; a valid but
  non-chronological one is corrected to the month right before the analysed one
  rather than flipping the panels under the user.
  """
  def base_period(params, analysis) do
    with year when is_binary(year) <- params["compare_year"],
         month when is_binary(month) <- params["compare_month"],
         {:ok, base} <- parse_period(year, month) do
      if before?(base, analysis), do: base, else: previous_month(analysis)
    else
      _ -> nil
    end
  end

  @doc "One month in isolation: its totals, balances and category rows."
  def build_single(user, {year, month}) do
    {opening, final, conversion} = consolidated_balances(user, year, month)
    income_rows = Transactions.get_month_income_breakdown(user, year, month)
    expense_rows = Transactions.get_month_category_breakdown(user, year, month)
    income_total = total_of(income_rows)
    expense_total = total_of(expense_rows)

    %{
      year: year,
      month: month,
      opening_balance: opening,
      final_balance: final,
      # The currencies summed into the two balances and their rates, for the
      # conversion note under them (CL-113).
      conversion: conversion,
      income_total: income_total,
      expense_total: expense_total,
      net: Decimal.sub(income_total, expense_total),
      income_rows: with_pct(income_rows, income_total),
      expense_rows: with_pct(expense_rows, expense_total),
      expanded: MapSet.new(),
      transactions: %{}
    }
  end

  @doc """
  Two months side by side: both months' totals, the deltas and the union rows.
  `base` must come before `analysis`.

  `expanded` holds the row keys opened in both panels at once, and
  `transactions` caches each side's listing per row key; both start empty, so a
  new pair always renders collapsed.
  """
  def build_comparison(user, base, analysis) do
    base_totals = month_totals(user, base)
    analysis_totals = month_totals(user, analysis)

    %{
      base: base_totals,
      analysis: analysis_totals,
      income_rows:
        union_rows(
          base_totals.income_breakdown,
          analysis_totals.income_breakdown,
          base_totals.income_total,
          analysis_totals.income_total
        ),
      expense_rows:
        union_rows(
          base_totals.expense_breakdown,
          analysis_totals.expense_breakdown,
          base_totals.expense_total,
          analysis_totals.expense_total
        ),
      income_delta: Decimal.sub(analysis_totals.income_total, base_totals.income_total),
      expense_delta: Decimal.sub(analysis_totals.expense_total, base_totals.expense_total),
      net_delta: Decimal.sub(analysis_totals.net, base_totals.net),
      blocked: blocked_moves(base, analysis),
      expanded: MapSet.new(),
      transactions: %{base: %{}, analysis: %{}}
    }
  end

  @doc "Whether the first period comes before the second."
  def before?({base_year, base_month}, {year, month}),
    do: {base_year, base_month} < {year, month}

  @doc ~S'Moves a period by `dir` units, `"year"` or `"month"`; months wrap across years.'
  def shift({year, month}, "year", dir), do: {year + dir, month}

  def shift({year, month}, "month", dir) do
    case month + dir do
      0 -> {year - 1, 12}
      13 -> {year + 1, 1}
      shifted -> {year, shifted}
    end
  end

  @doc "The month right before `period`."
  def previous_month(period), do: shift(period, "month", -1)

  defp month_totals(user, {year, month}) do
    income_breakdown = Transactions.get_month_income_breakdown(user, year, month)
    expense_breakdown = Transactions.get_month_category_breakdown(user, year, month)
    income_total = total_of(income_breakdown)
    expense_total = total_of(expense_breakdown)

    %{
      year: year,
      month: month,
      income_total: income_total,
      expense_total: expense_total,
      net: Decimal.sub(income_total, expense_total),
      income_breakdown: income_breakdown,
      expense_breakdown: expense_breakdown
    }
  end

  # The active union of both months: every category that moved in at least one of
  # them. A category that moved in only one side still gets a row on the other,
  # showing R$ 0,00 and the delta; a category that moved in neither is absent
  # altogether (breakdown queries only return non-zero categories).
  #
  # The analysed month's own ranking drives the shared order, with the
  # base-only categories appended in the base month's ranking, so both panels
  # print the same rows on the same lines.
  defp union_rows(base_rows, analysis_rows, base_total, analysis_total) do
    base_by_id = Map.new(base_rows, &{&1.category_id, &1})
    analysis_by_id = Map.new(analysis_rows, &{&1.category_id, &1})

    base_only = Enum.reject(base_rows, &Map.has_key?(analysis_by_id, &1.category_id))

    Enum.map(analysis_rows ++ base_only, fn row ->
      base_value = row_total(base_by_id[row.category_id])
      analysis_value = row_total(analysis_by_id[row.category_id])

      %{
        category_id: row.category_id,
        name: row.name,
        type: row.type,
        base_total: base_value,
        analysis_total: analysis_value,
        base_pct: percentage(base_value, base_total),
        analysis_pct: percentage(analysis_value, analysis_total),
        delta: Decimal.sub(analysis_value, base_value)
      }
    end)
  end

  # This screen reports one transaction universe and one only: the month on a
  # cash basis, as the category breakdowns see it — accounts with
  # `is_credit_card == false`, minus transfers and opening balances. A card
  # purchase is not a cash movement; it reaches the month through the bill
  # payment, which is opened into the purchases' categories (dated by the
  # payment). What the purchases do not explain stays in the
  # "Cartão de Crédito (não detalhado)" expense row. A line with linked Mercado
  # Livre orders is opened into its orders the same way, its remainder in the
  # "Mercado Livre (não detalhado)" expense row.
  #
  # So both `Receitas`/`Despesas` totals are summed straight from the rows of
  # `get_month_income_breakdown/2` and `get_month_category_breakdown/2` rather
  # than read from `Transactions.get_monthly_summary/1`. Deriving the total from
  # the same rows the table prints is what keeps `% do total` a true share: the
  # denominator is by construction the sum of the numerators, so the rows always
  # add up to the KPI card above them and no percentage can exceed 100%.
  #
  # `opening_balance`/`final_balance` are deliberately NOT part of this universe
  # — see `consolidated_balances/3`, they are a cash position, not a flow.
  defp total_of(rows), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, &1.total))

  defp row_total(nil), do: Decimal.new(0)
  defp row_total(row), do: row.total

  defp with_pct(rows, total) do
    Enum.map(rows, &Map.put(&1, :pct, percentage(&1.total, total)))
  end

  defp percentage(value, total) do
    if Decimal.gt?(total, 0),
      do: value |> Decimal.div(total) |> Decimal.mult(100) |> Decimal.round(1),
      else: Decimal.new("0.0")
  end

  # Consolidated opening/closing cash position of the month. Credit-card and
  # order-ledger accounts are left out: their balance is not cash on hand.
  # Each row is converted from its account's currency to BRL (CL-112).
  defp consolidated_balances(user, year, month) do
    balances =
      user
      |> Accounting.list_balances(%{"year" => year, "month" => month}, 1, @balances_page_size)
      |> Enum.reject(&(&1.account && (&1.account.is_credit_card or &1.account.is_order_ledger)))

    currencies = Enum.map(balances, &balance_currency/1)
    rate_details = ExchangeRates.rate_details_for(user, currencies)
    rates = ExchangeRates.rates_of(rate_details)
    ExchangeRates.warn_missing(currencies, rates)

    sum = fn field ->
      balances
      |> Enum.map(&{Map.fetch!(&1, field), balance_currency(&1)})
      |> ExchangeRates.sum_in_brl(rates, warn: false)
    end

    {sum.(:initial_balance), sum.(:final_balance),
     %{currencies: currencies, rate_details: rate_details}}
  end

  defp balance_currency(%{account: %{currency: currency}}) when is_binary(currency), do: currency
  defp balance_currency(_balance), do: "BRL"

  # Which arrows would break the chronological order and must render disabled.
  defp blocked_moves(base, analysis) do
    %{
      "base" => blocked_side(base, fn candidate -> before?(candidate, analysis) end),
      "analysis" => blocked_side(analysis, fn candidate -> before?(base, candidate) end)
    }
  end

  defp blocked_side(period, allowed?) do
    Map.new(
      [
        prev_year: {"year", -1},
        next_year: {"year", 1},
        prev_month: {"month", -1},
        next_month: {"month", 1}
      ],
      fn {key, {unit, dir}} -> {key, not allowed?.(shift(period, unit, dir))} end
    )
  end
end
