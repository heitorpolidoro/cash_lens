defmodule CashLens.AccountsReactivationTest do
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Tenancy

  setup %{current_user_id: user_id} do
    {:ok, user: CashLens.Repo.get!(CashLens.Users.User, user_id)}
  end

  describe "closed_with_nonzero_balance/2" do
    test "returns closed account with non-zero latest balance", %{user: user} do
      closed = account_fixture(%{name: "Poupança Antiga", is_closed: true, balance: "0"})

      _tx =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "150.00",
          date: ~D[2025-03-10]
        })

      assert [%{account: found, balance: balance}] =
               Accounts.closed_with_nonzero_balance(user, [closed.id])

      assert found.id == closed.id
      assert Decimal.equal?(balance, Decimal.new("150.00"))
    end

    test "falls back to account base balance when no monthly balance row exists", %{user: user} do
      closed = account_fixture(%{name: "Carteira Antiga", is_closed: true, balance: "75.50"})

      assert [%{account: found, balance: balance}] =
               Accounts.closed_with_nonzero_balance(user, [closed.id])

      assert found.id == closed.id
      assert Decimal.equal?(balance, Decimal.new("75.50"))
    end

    test "ignores open accounts and closed accounts with zero balance", %{user: user} do
      open_account = account_fixture(%{name: "Conta Ativa", is_closed: false, balance: "500.00"})
      closed_zero = account_fixture(%{name: "Encerrada Zero", is_closed: true, balance: "0.00"})

      closed_tx_zero =
        account_fixture(%{name: "Encerrada Tx Zero", is_closed: true, balance: "0"})

      _tx1 =
        transaction_fixture(%{
          account_id: closed_tx_zero.id,
          amount: "100.00",
          date: ~D[2025-02-01]
        })

      _tx2 =
        transaction_fixture(%{
          account_id: closed_tx_zero.id,
          amount: "-100.00",
          date: ~D[2025-02-02]
        })

      assert Accounts.closed_with_nonzero_balance(user, [
               open_account.id,
               closed_zero.id,
               closed_tx_zero.id
             ]) == []
    end

    test "ignores order-ledger accounts even when closed with non-zero balance", %{user: user} do
      ledger =
        account_fixture(%{
          name: "Mercado Livre",
          is_closed: true,
          is_order_ledger: true,
          balance: "200.00"
        })

      assert Accounts.closed_with_nonzero_balance(user, [ledger.id]) == []
    end

    test "drops nil values, invalid UUIDs, deduplicates IDs, and handles empty lists", %{
      user: user
    } do
      closed = account_fixture(%{name: "BB Antiga", is_closed: true, balance: "-42.50"})

      assert Accounts.closed_with_nonzero_balance(user, []) == []
      assert Accounts.closed_with_nonzero_balance(user, [nil, "", "not-a-uuid"]) == []

      assert [%{account: found, balance: balance}] =
               Accounts.closed_with_nonzero_balance(user, [nil, closed.id, closed.id, "invalid"])

      assert found.id == closed.id
      assert Decimal.equal?(balance, Decimal.new("-42.50"))
    end

    test "returns multiple closed accounts with non-zero balances", %{user: user} do
      closed_a = account_fixture(%{name: "Conta A", is_closed: true, balance: "10.00"})
      closed_b = account_fixture(%{name: "Conta B", is_closed: true, balance: "-25.00"})

      entries = Accounts.closed_with_nonzero_balance(user, [closed_a.id, closed_b.id])
      assert Enum.map(entries, & &1.account.id) == [closed_a.id, closed_b.id]
    end

    test "never returns another user's closed accounts" do
      %{a: a, b: b} = cross_tenant()

      other_closed =
        account_fixture(%{user: a, name: "Conta de A", is_closed: true, balance: "99.00"})

      Tenancy.acting_as(b, fn ->
        assert Accounts.closed_with_nonzero_balance(b, [other_closed.id]) == []
      end)
    end
  end

  describe "reactivate_account/2" do
    test "sets is_closed to false and rebuilds monthly balances through the current month", %{
      user: user
    } do
      closed = account_fixture(%{name: "BB RF Simples", is_closed: true, balance: "0"})

      _tx =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "150.00",
          date: ~D[2025-01-15]
        })

      # Remove balance rows after 2025-01 to simulate an account whose balance chain
      # stopped at its last transaction month and verify reactivation rebuilds it.
      import Ecto.Query

      CashLens.Repo.delete_all(
        from b in CashLens.Accounting.Balance,
          where: b.account_id == ^closed.id and (b.year > 2025 or b.month > 1)
      )

      before_latest = Accounting.get_latest_balance_for_account(user, closed.id)
      assert {before_latest.year, before_latest.month} == {2025, 1}

      assert {:ok, updated} = Accounts.reactivate_account(user, closed.id)
      assert updated.is_closed == false
      assert Accounts.get_account!(user, closed.id).is_closed == false

      today = Date.utc_today()
      after_latest = Accounting.get_latest_balance_for_account(user, closed.id)
      assert {after_latest.year, after_latest.month} == {today.year, today.month}
      assert Decimal.equal?(after_latest.final_balance, Decimal.new("150.00"))
    end

    test "returns {:error, :not_found} for unknown or invalid account IDs", %{user: user} do
      assert {:error, :not_found} = Accounts.reactivate_account(user, Ecto.UUID.generate())
      assert {:error, :not_found} = Accounts.reactivate_account(user, "not-a-uuid")
    end

    test "returns {:error, :not_found} for another user's account and leaves it closed" do
      %{a: a, b: b} = cross_tenant()
      other_closed = account_fixture(%{user: a, name: "A Closed", is_closed: true, balance: "50"})

      Tenancy.acting_as(b, fn ->
        assert {:error, :not_found} = Accounts.reactivate_account(b, other_closed.id)
      end)

      Tenancy.acting_as(a, fn ->
        assert Accounts.get_account!(a, other_closed.id).is_closed == true
      end)
    end
  end
end
