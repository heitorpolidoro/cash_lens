defmodule CashLens.ClosedAccountNeutralityTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Forecast
  alias CashLensWeb.DashboardSummary

  defp current_user do
    CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())
  end

  describe "closed account neutrality" do
    test "dashboard, forecast, accounts screen, and historical balances agree when closed accounts carry balances",
         %{conn: conn} do
      user = current_user()
      today = Date.utc_today()

      open_bank = account_fixture(%{name: "Open Bank", balance: "1000.00"})
      closed_bank = account_fixture(%{name: "Closed Bank", balance: "400.00", is_closed: true})

      open_investment =
        account_fixture(%{name: "Open Invest", balance: "200.00", is_investment: true})

      closed_investment =
        account_fixture(%{
          name: "Closed Invest",
          balance: "250.00",
          is_investment: true,
          is_closed: true
        })

      _card = account_fixture(%{name: "Card", balance: "999.00", is_credit_card: true})
      _ledger = account_fixture(%{name: "Order Ledger", balance: "777.00", is_order_ledger: true})

      for acc <- [open_bank, closed_bank, open_investment, closed_investment] do
        assert :ok = Accounting.rebuild_account_balances(user, acc.id)
      end

      summary = DashboardSummary.build(user, today)
      projection = Forecast.project(user, 365, today)
      historical = Accounting.get_historical_balances(user)
      latest_historical = List.last(historical)

      expected_total = Decimal.new("1850.00")

      assert Decimal.equal?(summary.total_balance, expected_total)
      assert Decimal.equal?(projection.starting_balance, expected_total)
      assert Decimal.equal?(latest_historical.final_balance, expected_total)
      assert Decimal.equal?(summary.monthly_balance, Decimal.new("0"))

      visible_ids = Enum.map(summary.accounts, & &1.id)
      assert open_bank.id in visible_ids
      assert open_investment.id in visible_ids
      refute closed_bank.id in visible_ids
      refute closed_investment.id in visible_ids

      {:ok, live, _html} = live(conn, ~p"/accounts")
      assert live |> element("#bank-accounts-total") |> render() =~ "1.400,00"
      assert live |> element("#investment-accounts-total") |> render() =~ "450,00"
    end

    test "toggling is_closed on a zero-balance account leaves dashboard, forecast, /accounts totals, and historical balances unchanged",
         %{conn: conn} do
      user = current_user()
      today = Date.utc_today()
      prev_month_date = today |> Date.beginning_of_month() |> Date.add(-1)

      open_bank = account_fixture(%{name: "Main Bank", balance: "1200.00"})

      transaction_fixture(%{
        account_id: open_bank.id,
        amount: "300.00",
        date: today
      })

      zero_acc = account_fixture(%{name: "Zero Bank", balance: "500.00"})

      transaction_fixture(%{
        account_id: zero_acc.id,
        amount: "-500.00",
        date: prev_month_date
      })

      assert :ok = Accounting.rebuild_account_balances(user, open_bank.id)
      assert :ok = Accounting.rebuild_account_balances(user, zero_acc.id)

      before_summary = DashboardSummary.build(user, today)
      before_projection = Forecast.project(user, 365, today)
      before_historical = Accounting.get_historical_balances(user)

      {:ok, live_before, _html} = live(conn, ~p"/accounts")
      before_bank_total_html = live_before |> element("#bank-accounts-total") |> render()

      assert zero_acc.id in Enum.map(before_summary.accounts, & &1.id)

      # Close the zero-balance account
      {:ok, closed_acc} = Accounts.update_account(user, zero_acc, %{is_closed: true})
      assert :ok = Accounting.rebuild_account_balances(user, closed_acc.id)

      closed_summary = DashboardSummary.build(user, today)
      closed_projection = Forecast.project(user, 365, today)
      closed_historical = Accounting.get_historical_balances(user)

      {:ok, live_closed, _html} = live(conn, ~p"/accounts")
      closed_bank_total_html = live_closed |> element("#bank-accounts-total") |> render()

      assert Decimal.equal?(closed_summary.total_balance, before_summary.total_balance)
      assert Decimal.equal?(closed_summary.monthly_balance, before_summary.monthly_balance)

      assert Decimal.equal?(
               closed_projection.starting_balance,
               before_projection.starting_balance
             )

      assert closed_historical == before_historical
      assert closed_bank_total_html == before_bank_total_html
      refute zero_acc.id in Enum.map(closed_summary.accounts, & &1.id)

      # Reopen the zero-balance account
      {:ok, reopened_acc} = Accounts.update_account(user, closed_acc, %{is_closed: false})
      assert :ok = Accounting.rebuild_account_balances(user, reopened_acc.id)

      reopened_summary = DashboardSummary.build(user, today)
      reopened_projection = Forecast.project(user, 365, today)
      reopened_historical = Accounting.get_historical_balances(user)

      {:ok, live_reopened, _html} = live(conn, ~p"/accounts")
      reopened_bank_total_html = live_reopened |> element("#bank-accounts-total") |> render()

      assert Decimal.equal?(reopened_summary.total_balance, before_summary.total_balance)
      assert Decimal.equal?(reopened_summary.monthly_balance, before_summary.monthly_balance)

      assert Decimal.equal?(
               reopened_projection.starting_balance,
               before_projection.starting_balance
             )

      assert reopened_historical == before_historical
      assert reopened_bank_total_html == before_bank_total_html
      assert zero_acc.id in Enum.map(reopened_summary.accounts, & &1.id)
    end
  end
end
