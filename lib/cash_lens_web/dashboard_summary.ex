defmodule CashLensWeb.DashboardSummary do
  @moduledoc """
  Every figure the dashboard (`GET /`) shows, as the assigns its template
  renders.

  `CashLensWeb.PageController.home/2` renders exactly this, and the financial
  assistant describes the dashboard from it (`CashLens.Assistant.ScreenContext`),
  so the two can never tell different stories. Every read is scoped to `user`.
  """

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.CreditCards
  alias CashLens.ExchangeRates
  alias CashLens.Forecast
  alias CashLens.Transactions
  alias CashLensWeb.BankruptcyCard
  alias CashLensWeb.Formatters

  @history_months 12

  # The same 12-month window the forecast screen projects over, so the card says
  # the same thing on both.
  @forecast_horizon_days 365

  @doc """
  The dashboard's assigns for `user` as of `today`.
  """
  def build(user, today) do
    # Accounts and latest balances are read once and handed down: the forecast
    # would otherwise read both again. `list_latest_balances/1` is also where
    # the read-time self-healing probe runs, so it runs once per request.
    all_accounts = Accounts.list_accounts(user)
    latest_balances = Accounting.list_latest_balances(user, accounts: all_accounts)

    # Exchange rates (CL-112), read once for every converted total below and,
    # with their quote dates, for the captions and notes (CL-113); no query at
    # all when every account is in BRL.
    rate_details = ExchangeRates.rate_details_for(user, Enum.map(all_accounts, & &1.currency))
    rates = ExchangeRates.rates_of(rate_details)

    # One projection serves both the bill list and the bankruptcy card: a
    # 30-day slice of a 365-day projection is the same slice, so building two
    # would only cost twice.
    projection =
      Forecast.project(user, @forecast_horizon_days, today,
        accounts: all_accounts,
        latest_balances: latest_balances,
        rates: rates
      )

    # Resolved once and handed to every summary read: the answer is the same
    # within a request, and it is not kept past it.
    summary_opts = [excluded_category_ids: Transactions.summary_excluded_category_ids(user)]

    # Real history only: the last 12 months up to and including the current one.
    {start_m, start_y} = calculate_start_period(today, @history_months - 1)

    historical_balances = Accounting.get_historical_balances(user, limit: 24, heal: false)
    historical_summary = Transactions.get_historical_summary(user, [{:limit, 24} | summary_opts])

    historical =
      generate_historical_series(start_y, start_m, historical_balances, historical_summary)

    # Credit card and order-ledger accounts never count as cash; closed accounts
    # still count in totals and are only hidden from the visible "Minhas Contas" list.
    cash_accounts =
      all_accounts
      |> Enum.reject(&(&1.is_credit_card or &1.is_order_ledger))
      |> Enum.map(fn account ->
        balance = Enum.find(latest_balances, &(&1.account_id == account.id))

        %{
          id: account.id,
          account: account,
          name: account.name,
          bank: account.bank,
          color: account.color,
          icon: account.icon,
          is_investment: account.is_investment,
          display_balance: if(balance, do: balance.final_balance, else: account.balance)
        }
      end)

    accounts_with_data = Enum.reject(cash_accounts, & &1.account.is_closed)

    # "Saldo Atual" includes all non-credit-card, non-order-ledger accounts
    # (open and closed); each account is converted to BRL first (CL-112). Only
    # this total warns about a missing rate: the ones below read the same accounts.
    total_balance =
      cash_accounts
      |> Enum.map(&{&1.display_balance, &1.account.currency})
      |> ExchangeRates.sum_in_brl(rates)

    summary = Transactions.get_monthly_summary(user, nil, %{}, summary_opts)

    %{
      total_balance: total_balance,
      # The currencies summed into `total_balance`, for its conversion note.
      total_currencies: Enum.map(cash_accounts, & &1.account.currency),
      rate_details: rate_details,
      monthly_income: summary.income,
      monthly_expenses: summary.expenses,
      spend_rate:
        Transactions.spend_rate(user, summary.month, summary.expenses, today, summary_opts),
      # The month's result: income minus expenses, the same figures as the
      # Receitas/Despesas cards and the month-by-month table. The active
      # accounts' balance change would count transfers crossing into them
      # (e.g. a redemption from a closed account) as result.
      monthly_balance: Decimal.sub(summary.income, summary.expenses),
      accounts: accounts_with_data,
      account_entries: account_entries(accounts_with_data, rates),
      summary_month: Formatters.month_name(summary.month.month),
      chart_data: Jason.encode!(historical),
      historical: historical,
      closed_statements: CreditCards.closed_without_statement(user),
      upcoming: Forecast.upcoming_bills(projection),
      bankruptcy_card:
        BankruptcyCard.assigns_from(user, projection, @forecast_horizon_days, today),
      today: today
    }
  end

  # Display-only grouping: linked accounts collapse into one row with their
  # summed balance, in BRL. `total_balance` is computed from the flat list
  # above, so nothing is counted twice.
  defp account_entries(accounts, rates) do
    accounts
    |> Accounts.group_rows(& &1.account)
    |> Enum.map(fn
      {:single, account} ->
        {:single, account}

      {:group, group} ->
        total =
          group.members
          |> Enum.map(&{&1.display_balance, &1.account.currency})
          |> ExchangeRates.sum_in_brl(rates, warn: false)

        {:group,
         group
         |> Map.put(:total, total)
         |> Map.put(:currencies, Enum.map(group.members, & &1.account.currency))}
    end)
  end

  defp calculate_start_period(date, months_back) do
    m = date.month - months_back
    if m <= 0, do: {m + 12, date.year - 1}, else: {m, date.year}
  end

  defp generate_historical_series(start_y, start_m, balances, summaries) do
    # Generate a list of {m, y} pairs for the range (exactly 12 months)
    periods =
      Enum.map(0..(@history_months - 1), fn i ->
        m = start_m + i
        y = start_y + div(m - 1, 12)
        {rem(m - 1, 12) + 1, y}
      end)

    Enum.map(periods, fn {m, y} ->
      hb = Enum.find(balances, &(&1.year == y and &1.month == m))

      summary =
        Enum.find(summaries, &(&1.year == y and &1.month == m)) ||
          %{income: Decimal.new("0"), expenses: Decimal.new("0"), balance: Decimal.new("0")}

      # Use previous month's final balance if current month has no data yet
      final_val = if hb, do: Decimal.to_float(hb.final_balance), else: 0.0

      %{
        year: y,
        month: m,
        final_balance: final_val,
        income: Decimal.to_float(summary.income),
        expenses: Decimal.to_float(summary.expenses),
        balance: Decimal.to_float(summary.balance)
      }
    end)
    # Fill in missing final_balances by carrying forward
    |> Enum.reduce([], fn item, acc ->
      if item.final_balance == 0.0 and acc != [] do
        last = List.last(acc)
        acc ++ [%{item | final_balance: last.final_balance}]
      else
        acc ++ [item]
      end
    end)
  end
end
