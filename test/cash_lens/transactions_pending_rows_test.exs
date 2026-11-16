defmodule CashLens.TransactionsPendingRowsTest do
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting.Balance
  alias CashLens.Tenancy
  alias CashLens.Transactions
  alias CashLens.Transactions.PendingImportRow
  alias CashLens.Transactions.Transaction

  defp user, do: Tenancy.current_user()

  setup do
    account = account_fixture()
    category = category_fixture(%{name: "Cartao"})

    existing =
      transaction_fixture(%{
        account_id: account.id,
        date: ~D[2026-04-16],
        amount: "-3273.10",
        description: "PROVISAO GASTO CART CRED",
        category_id: category.id,
        notes: "keep me"
      })

    pending = pending_row(account, existing)
    %{account: account, category: category, existing: existing, pending: pending}
  end

  defp pending_row(account, matched, attrs \\ %{}) do
    id = System.unique_integer([:positive])

    base = %PendingImportRow{
      user_id: user().id,
      account_id: account.id,
      matched_transaction_id: matched && matched.id,
      date: ~D[2026-04-16],
      time: nil,
      description: "GASTOS CARTAO DE CREDITO",
      amount: Decimal.new("-3273.10"),
      fingerprint: "FP-#{id}",
      dedup_key: "DK-#{id}",
      source: "file",
      source_file: "extrato.csv"
    }

    Repo.insert!(struct(base, attrs))
  end

  describe "list_pending_rows/1 and count_pending_rows/1" do
    test "lists rows with the matched transaction and its category", ctx do
      assert Transactions.count_pending_rows(user()) == 1
      assert [row] = Transactions.list_pending_rows(user())
      assert row.id == ctx.pending.id
      assert row.matched_transaction.id == ctx.existing.id
      assert row.matched_transaction.category.id == ctx.category.id
    end

    test "a row whose matched transaction was deleted is inserted as a separate charge",
         ctx do
      Repo.delete!(ctx.existing)

      assert Transactions.list_pending_rows(user()) == []
      assert Transactions.count_pending_rows(user()) == 0
      assert [tx] = Repo.all(Transaction)
      assert tx.description == "GASTOS CARTAO DE CREDITO"
      assert tx.fingerprint == ctx.pending.fingerprint
    end

    test "count_pending_rows/1 ignores a row with no matched transaction, as the list does",
         ctx do
      orphan = pending_row(ctx.account, nil)

      assert Transactions.count_pending_rows(user()) == 1
      assert Repo.get(PendingImportRow, orphan.id)
    end
  end

  describe "resolve_pending_row/3" do
    test ":discard is rejected as an invalid action and keeps the row", ctx do
      assert {:error, :invalid_action} =
               Transactions.resolve_pending_row(user(), ctx.pending.id, :discard)

      assert Repo.get(PendingImportRow, ctx.pending.id)
      assert Repo.reload!(ctx.existing) == ctx.existing
      assert Repo.aggregate(Transaction, :count) == 1
    end

    test ":replace updates the data but keeps category, notes and links, then rebuilds balances",
         ctx do
      assert {:ok, tx} = Transactions.resolve_pending_row(user(), ctx.pending.id, :replace)

      assert tx.id == ctx.existing.id
      reloaded = Repo.reload!(ctx.existing)
      assert reloaded.description == "GASTOS CARTAO DE CREDITO"
      assert reloaded.source == "file"
      assert reloaded.fingerprint == ctx.pending.fingerprint
      assert reloaded.dedup_key == ctx.pending.dedup_key
      assert reloaded.category_id == ctx.category.id
      assert reloaded.notes == "keep me"
      assert reloaded.date == ~D[2026-04-16]
      assert Decimal.equal?(reloaded.amount, Decimal.new("-3273.10"))

      assert Repo.all(PendingImportRow) == []
      assert Repo.aggregate(Transaction, :count) == 1
      assert Repo.aggregate(Balance, :count) > 0
    end

    test ":replace with a fingerprint already stored removes the row and changes no transaction",
         ctx do
      other =
        transaction_fixture(%{account_id: ctx.account.id, description: "OTHER", amount: "-1.00"})

      pending = pending_row(ctx.account, ctx.existing, %{fingerprint: other.fingerprint})
      count = Repo.aggregate(Transaction, :count)

      assert {:ok, nil} = Transactions.resolve_pending_row(user(), pending.id, :replace)
      assert Repo.get(PendingImportRow, pending.id) == nil
      assert Repo.reload!(ctx.existing) == ctx.existing
      assert Repo.reload!(other) == other
      assert Repo.aggregate(Transaction, :count) == count
    end

    test ":keep_separate inserts a new transaction and removes the pending row", ctx do
      assert {:ok, tx} = Transactions.resolve_pending_row(user(), ctx.pending.id, :keep_separate)

      assert tx.id != ctx.existing.id
      assert tx.description == "GASTOS CARTAO DE CREDITO"
      assert tx.fingerprint == ctx.pending.fingerprint
      assert tx.source == "file"
      assert Repo.all(PendingImportRow) == []
      assert Repo.aggregate(Transaction, :count) == 2
      assert Repo.reload!(ctx.existing).description == "PROVISAO GASTO CART CRED"
    end

    test ":keep_separate with a stored fingerprint errors and keeps the pending row", ctx do
      pending = pending_row(ctx.account, ctx.existing, %{fingerprint: ctx.existing.fingerprint})

      assert {:error, :already_imported} =
               Transactions.resolve_pending_row(user(), pending.id, :keep_separate)

      assert Repo.get(PendingImportRow, pending.id)
    end

    test "any action on a row whose match is gone inserts it as a separate charge", ctx do
      orphan = pending_row(ctx.account, nil, %{description: "ORPHAN"})

      assert {:ok, tx} = Transactions.resolve_pending_row(user(), orphan.id, :replace)
      assert tx.description == "ORPHAN"
      assert Repo.get(PendingImportRow, orphan.id) == nil
    end

    test "an unknown id or action is rejected", ctx do
      assert {:error, :not_found} =
               Transactions.resolve_pending_row(user(), Ecto.UUID.generate(), :replace)

      assert {:error, :invalid_action} =
               Transactions.resolve_pending_row(user(), ctx.pending.id, :bogus)
    end
  end

  describe "tenancy" do
    test "another user neither sees nor resolves the pending rows", ctx do
      %{b: b} = Tenancy.cross_tenant()

      # Pinned to A on purpose: only the application-level scope keeps B out.
      assert Transactions.list_pending_rows(b) == []
      assert Transactions.count_pending_rows(b) == 0

      for action <- [:replace, :keep_separate] do
        assert {:error, :not_found} = Transactions.resolve_pending_row(b, ctx.pending.id, action)
      end

      assert Repo.get(PendingImportRow, ctx.pending.id)
    end
  end
end
