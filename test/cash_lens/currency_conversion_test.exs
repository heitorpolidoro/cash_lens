defmodule CashLens.CurrencyConversionTest do
  @moduledoc """
  TC-6 / TC-7 of CL-112: every balance total converts a foreign-currency
  account to BRL at the latest stored rate, and leaves out a currency without
  one (logging a warning that names it).

  Fixture: a BRL account at 1000.00 and a USD account at 100.00.
  """
  use CashLens.DataCase, async: false

  import ExUnit.CaptureLog
  import CashLens.ExchangeRatesFixtures

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Forecast
  alias CashLensWeb.BalanceLive.BalanceData
  alias CashLensWeb.DashboardSummary
  alias CashLensWeb.MonthLive.MonthData

  defp d(value), do: Decimal.new(value)

  defp today, do: Date.utc_today()

  defp current_filters,
    do: %{
      "year" => to_string(today().year),
      "month" => to_string(today().month),
      "account_id" => ""
    }

  # Every total named in the spec's Scope, for `user`.
  defp totals(user) do
    [history | _] =
      user |> Accounting.get_historical_balances() |> Enum.reverse()

    dashboard = DashboardSummary.build(user, today())

    %{
      total_balance: Accounts.get_total_balance(user),
      historical_final_balance: history.final_balance,
      dashboard_total_balance: dashboard.total_balance,
      balance_data_totals:
        BalanceData.totals(Accounting.list_balances(user, current_filters())).final_balance,
      balance_data_load: BalanceData.load(user, current_filters()).totals.cash.final_balance,
      month_final_balance:
        MonthData.build_single(user, {today().year, today().month}).final_balance,
      forecast_starting_balance: Forecast.project(user, 30, today()).starting_balance
    }
  end

  describe "with a USD rate of 5.00 stored (TC-6)" do
    test "every balance total equals 1500.00" do
      %{user: user} = brl_and_usd_accounts_fixture(rate: "5.00")

      for {name, value} <- totals(user) do
        assert Decimal.equal?(value, d("1500.00")), "#{name} was #{value}"
      end
    end

    test "the historical sums convert every column, not only final_balance" do
      %{user: user} = brl_and_usd_accounts_fixture(rate: "5.00")

      [row] = Accounting.get_historical_balances(user, limit: 1)
      # No transactions: income, expenses and transfers are zero; balance is the
      # month's movement (zero too).
      for key <- [:income, :expenses, :transfers_in, :transfers_out, :balance] do
        assert Decimal.equal?(Map.fetch!(row, key), d("0")), "#{key} was #{Map.fetch!(row, key)}"
      end

      assert Decimal.equal?(row.final_balance, d("1500.00"))
    end

    test "the dashboard's monthly balance and linked-group total are converted" do
      %{user: user, brl: brl, usd: usd} = brl_and_usd_accounts_fixture(rate: "5.00")
      {:ok, _} = Accounts.update_account(user, usd, %{linked_to_account_id: brl.id})

      dashboard = DashboardSummary.build(user, today())

      assert Decimal.equal?(dashboard.total_balance, d("1500.00"))
      # Opening and closing are the same this month (no movement).
      assert Decimal.equal?(dashboard.monthly_balance, d("0"))
      assert [{:group, group}] = dashboard.account_entries
      assert Decimal.equal?(group.total, d("1500.00"))
    end

    test "the balances-screen totals convert every column" do
      %{user: user} = brl_and_usd_accounts_fixture(rate: "5.00")

      totals = BalanceData.load(user, current_filters()).totals.cash
      assert totals.count == 2
      assert Decimal.equal?(totals.initial_balance, d("1500.00"))
      assert Decimal.equal?(totals.final_balance, d("1500.00"))
    end

    test "the month screen's opening balance is converted" do
      %{user: user} = brl_and_usd_accounts_fixture(rate: "5.00")

      month = MonthData.build_single(user, {today().year, today().month})
      assert Decimal.equal?(month.opening_balance, d("1500.00"))
    end

    test "the rows themselves keep the account's own currency" do
      %{user: user, usd: usd} = brl_and_usd_accounts_fixture(rate: "5.00")

      usd_row =
        user
        |> Accounting.list_balances(current_filters())
        |> Enum.find(&(&1.account_id == usd.id))

      assert Decimal.equal?(usd_row.final_balance, d("100.00"))
      assert Decimal.equal?(Accounts.get_account!(user, usd.id).balance, d("100.00"))
    end
  end

  describe "with no USD rate stored (TC-7)" do
    test "every balance total equals 1000.00 and a warning names USD" do
      %{user: user} = brl_and_usd_accounts_fixture()

      log =
        capture_log(fn ->
          for {name, value} <- totals(user) do
            assert Decimal.equal?(value, d("1000.00")), "#{name} was #{value}"
          end
        end)

      assert log =~ "USD"
    end

    test "each total warns on its own" do
      %{user: user} = brl_and_usd_accounts_fixture()

      for fun <- [
            fn -> Accounts.get_total_balance(user) end,
            fn -> Accounting.get_historical_balances(user) end,
            fn -> DashboardSummary.build(user, today()) end,
            fn -> BalanceData.load(user, current_filters()) end,
            fn -> MonthData.build_single(user, {today().year, today().month}) end,
            fn -> Forecast.project(user, 30, today()) end
          ] do
        assert capture_log(fun) =~ "USD"
      end
    end
  end

  test "with only BRL accounts nothing is converted and nothing is logged" do
    user = CashLens.Tenancy.current_user()
    account = CashLens.AccountsFixtures.account_fixture(%{balance: "250.00"})
    Accounting.rebuild_account_balances(user, account.id)

    assert capture_log(fn ->
             assert Decimal.equal?(Accounts.get_total_balance(user), d("250.00"))

             assert Decimal.equal?(
                      DashboardSummary.build(user, today()).total_balance,
                      d("250.00")
                    )
           end) == ""
  end
end
