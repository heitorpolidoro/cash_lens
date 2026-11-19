defmodule CashLens.TransferQueryBudgetTest do
  @moduledoc """
  Query budgets for the transfer reconciliation reads.

  `Transactions.list_linked_transfer_pairs/1` and
  `Transactions.list_transfer_suggestions/1` used to preload each side of each
  pair on its own, so `/transfers` cost a few queries per pair. These tests pin
  the cost to a constant: the count for one pair must equal the count for ten.
  """
  # Never async: the counter filters by process, but a fixed numeric budget is
  # no place to also be racing other tests over a shared sandbox.
  use CashLensWeb.ConnCase, async: false

  import Ecto.Query
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.QueryCounter
  alias CashLens.Repo
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction

  defp user, do: Repo.get!(CashLens.Users.User, Repo.current_user_id())

  setup do
    transfer_cat = category_fixture(%{name: "Transfer", slug: "transfer"})

    accounts =
      for n <- 1..3, do: account_fixture(%{name: "Conta #{n}", bank: "Banco #{n}"})

    %{cat: transfer_cat, accounts: List.to_tuple(accounts)}
  end

  # Both sides of pair `i` sit on two of the three accounts, rotating, so the
  # batched preload has several distinct accounts to resolve.
  defp accounts_for(accounts, i) do
    {elem(accounts, rem(i, 3)), elem(accounts, rem(i + 1, 3))}
  end

  defp pair_rows(cat, {from, to}, amount, date) do
    out =
      transaction_fixture(%{
        account_id: from.id,
        category_id: cat.id,
        amount: "-#{amount}",
        date: date
      })

    inc =
      transaction_fixture(%{account_id: to.id, category_id: cat.id, amount: amount, date: date})

    {out, inc}
  end

  # Unique amounts per pair keep the greedy pairing from crossing pairs.
  defp linked_pairs(cat, accounts, range) do
    for i <- range do
      {out, inc} = pair_rows(cat, accounts_for(accounts, i), "#{500 + i}.00", date_for(i))

      Repo.update_all(from(t in Transaction, where: t.id in [^out.id, ^inc.id]),
        set: [transfer_key: Ecto.UUID.generate()]
      )
    end
  end

  defp suggested_pairs(cat, accounts, range) do
    for i <- range do
      {out, inc} = pair_rows(cat, accounts_for(accounts, i), "#{100 + i}.00", date_for(i))

      Repo.update_all(from(t in Transaction, where: t.id in [^out.id, ^inc.id]),
        set: [transfer_key: nil]
      )
    end
  end

  # Ten days apart: no suggestion window (3 days) spans two pairs.
  defp date_for(i), do: Date.add(~D[2026-01-01], i * 10)

  describe "list_linked_transfer_pairs/1" do
    test "issues the same number of queries for 1 pair as for 10", %{cat: cat, accounts: accs} do
      linked_pairs(cat, accs, 1..1)

      {one, one_counts} =
        QueryCounter.count(fn -> Transactions.list_linked_transfer_pairs(user()) end)

      linked_pairs(cat, accs, 2..10)

      {ten, ten_counts} =
        QueryCounter.count(fn -> Transactions.list_linked_transfer_pairs(user()) end)

      assert length(one) == 1
      assert length(ten) == 10
      assert ten_counts.total == one_counts.total, inspect({one_counts, ten_counts})
    end
  end

  describe "list_transfer_suggestions/1" do
    test "issues the same number of queries for 1 suggestion as for 10", %{
      cat: cat,
      accounts: accs
    } do
      suggested_pairs(cat, accs, 1..1)

      {one, one_counts} =
        QueryCounter.count(fn -> Transactions.list_transfer_suggestions(user()) end)

      suggested_pairs(cat, accs, 2..10)

      {ten, ten_counts} =
        QueryCounter.count(fn -> Transactions.list_transfer_suggestions(user()) end)

      assert length(one) == 1
      assert length(ten) == 10
      assert ten_counts.total == one_counts.total, inspect({one_counts, ten_counts})
    end
  end

  describe "GET /transfers" do
    # `QueryCounter` only sees the calling process, so the page is measured
    # through its dead render, which runs the same `mount/3` and `load_data/1`
    # the connected LiveView does.
    test "renders with a query count that does not grow with the pairs", %{
      conn: conn,
      cat: cat,
      accounts: accs
    } do
      linked_pairs(cat, accs, 1..1)
      suggested_pairs(cat, accs, 1..1)
      {conn_one, one_counts} = QueryCounter.count(fn -> get(conn, ~p"/transfers") end)
      assert html_response(conn_one, 200) =~ "Central de Transferências"

      linked_pairs(cat, accs, 2..10)
      suggested_pairs(cat, accs, 2..10)
      {conn_ten, ten_counts} = QueryCounter.count(fn -> get(conn, ~p"/transfers") end)
      assert html_response(conn_ten, 200) =~ "Central de Transferências"

      assert ten_counts.total == one_counts.total, inspect({one_counts, ten_counts})
      assert ten_counts.total < 40, inspect(ten_counts)
    end
  end

  describe "returned pairs" do
    # Two rows with the same positive amount, then the one with the higher id
    # becomes the debit: the pairing queries hand back `a.id < b.id`, so the
    # debit arrives second and the orientation has to swap it to the front.
    defp higher_id_debit_pair(cat, {from, to}, amount, date) do
      {x, y} = pair_rows(cat, {from, to}, amount, date)
      [low, high] = Enum.sort_by([x, y], & &1.id)

      Repo.update_all(from(t in Transaction, where: t.id == ^low.id),
        set: [amount: Decimal.new(amount)]
      )

      Repo.update_all(from(t in Transaction, where: t.id == ^high.id),
        set: [amount: Decimal.negate(Decimal.new(amount))]
      )

      {high.id, low.id}
    end

    test "linked pairs are debit-first, date desc, with accounts preloaded", %{
      cat: cat,
      accounts: accs
    } do
      older = higher_id_debit_pair(cat, accounts_for(accs, 0), "70.00", ~D[2026-02-01])
      newer = higher_id_debit_pair(cat, accounts_for(accs, 1), "80.00", ~D[2026-03-01])

      for {debit_id, credit_id} <- [older, newer] do
        Repo.update_all(from(t in Transaction, where: t.id in [^debit_id, ^credit_id]),
          set: [transfer_key: Ecto.UUID.generate()]
        )
      end

      pairs = Transactions.list_linked_transfer_pairs(user())

      assert Enum.map(pairs, fn {out, inc} -> {out.id, inc.id} end) == [newer, older]
      assert_oriented_and_preloaded(pairs, [:account])
    end

    test "suggestions are debit-first, date desc, with account and category preloaded", %{
      cat: cat,
      accounts: accs
    } do
      older = higher_id_debit_pair(cat, accounts_for(accs, 0), "70.00", ~D[2026-02-01])
      newer = higher_id_debit_pair(cat, accounts_for(accs, 1), "80.00", ~D[2026-03-01])
      Repo.update_all(Transaction, set: [transfer_key: nil])

      pairs = Transactions.list_transfer_suggestions(user())

      assert Enum.map(pairs, fn {out, inc} -> {out.id, inc.id} end) == [newer, older]
      assert_oriented_and_preloaded(pairs, [:account, :category])

      for {out, inc} <- pairs, do: assert(out.category.id == cat.id and inc.category.id == cat.id)
    end
  end

  defp assert_oriented_and_preloaded(pairs, assocs) do
    for {out, inc} <- pairs do
      assert Decimal.negative?(out.amount)
      assert Decimal.positive?(inc.amount)

      for tx <- [out, inc], assoc <- assocs do
        assert Ecto.assoc_loaded?(Map.fetch!(tx, assoc)), "#{assoc} not preloaded"
      end

      assert out.account.id == out.account_id
      assert inc.account.id == inc.account_id
    end
  end
end
