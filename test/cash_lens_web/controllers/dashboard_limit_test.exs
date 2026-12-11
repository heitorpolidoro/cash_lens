defmodule CashLensWeb.DashboardLimitTest do
  use CashLensWeb.ConnCase

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())

  alias CashLens.Accounting
  alias CashLens.Accounting.Balance
  alias CashLens.Repo
  alias CashLens.Transactions
  import Ecto.Query, only: [from: 2]
  import CashLens.AccountsFixtures
  import CashLens.AccountingFixtures
  import CashLens.TransactionsFixtures

  describe "dashboard data limiting" do
    setup do
      account = account_fixture(is_closed: true)

      periods =
        for year <- 2025..2026,
            month <- 1..12,
            year == 2025 or (year == 2026 and month <= 3),
            do: {year, month}

      # Create 15 months of transactions: 2025-01 to 2026-03
      for {year, month} <- periods do
        transaction_fixture(%{
          account_id: account.id,
          amount: "50.00",
          date: Date.new!(year, month, 1)
        })
      end

      # Replace auto-rebuilt balances (which extend through today) with the exact
      # 15-month fixture window so the limit test asserts 2025-04..2026-03.
      Repo.delete_all(from b in Balance, where: b.account_id == ^account.id)

      for {year, month} <- periods do
        balance_fixture(%{
          account_id: account.id,
          year: year,
          month: month,
          final_balance: "100.00"
        })
      end

      %{account: account}
    end

    test "Accounting.get_historical_balances limits to 12 months" do
      results =
        Accounting.get_historical_balances(
          CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id()),
          limit: 12,
          heal: false
        )

      assert length(results) == 12

      # Should be the most recent 12: 2025-04 to 2026-03
      first = List.first(results)
      last = List.last(results)

      assert first.year == 2025
      assert first.month == 4
      assert last.year == 2026
      assert last.month == 3
    end

    test "Transactions.get_historical_summary limits to 12 months" do
      results = Transactions.get_historical_summary(user(), limit: 12)
      assert length(results) == 12

      first = List.first(results)
      last = List.last(results)

      assert first.year == 2025
      assert first.month == 4
      assert last.year == 2026
      assert last.month == 3
    end

    test "GET / returns 200 and renders dashboard", %{conn: conn} do
      conn = get(conn, ~p"/")
      assert html_response(conn, 200) =~ "Dashboard"
    end
  end
end
