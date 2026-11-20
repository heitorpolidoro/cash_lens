defmodule CashLens.QueryBudgetTest do
  @moduledoc """
  CL-110: the month closing screen loads the category tree a bounded number of
  times, and `/reimbursements` computes its suggestions once per load with a
  query count that does not grow with the number of suggested pairs.

  Every budget is checked twice: the count must not move when the data grows,
  and it stays under an absolute ceiling.
  """
  # Not async: QueryCounter attaches a global telemetry handler.
  use CashLensWeb.ConnCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import Ecto.Query, only: [from: 2]
  import Phoenix.LiveViewTest

  alias CashLens.QueryCounter
  alias CashLens.Repo
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLensWeb.MonthLive.MonthData

  @event [:cash_lens, :repo, :query]

  describe "month closing" do
    setup %{user: user} do
      checking = account_fixture(%{is_credit_card: false})
      card = account_fixture(%{is_credit_card: true})

      ledger =
        account_fixture(%{
          name: "Mercado Livre",
          bank: "Mercado Livre",
          is_order_ledger: true,
          is_credit_card: false,
          accepts_import: false,
          balance: Decimal.new("0")
        })

      cc = category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})
      compras = category_fixture(%{name: "Compras", slug: "compras"})
      casa = category_fixture(%{name: "Casa", slug: "casa"})

      # A detailed card bill payment: paid in October from checking, with one
      # card purchase reconciled under it.
      payment = tx(checking, cc, "-300.00", ~D[2026-10-10], "Pagamento fatura")
      purchase = tx(card, compras, "-300.00", ~D[2026-09-15], "Compra cartão")
      set_parent(purchase, payment)

      # A Mercado Livre opened line: a Pix with a linked order.
      pix = tx(checking, compras, "-150.00", ~D[2026-10-05], "Pix Mercado Pago")
      order = tx(ledger, casa, "-150.00", ~D[2026-10-01], "Pedido ML")
      set_parent(order, pix)

      # Income in October, plain spending in September for the comparison.
      tx(checking, nil, "1000.00", ~D[2026-10-02], "Salário")
      tx(checking, compras, "-40.00", ~D[2026-09-03], "Mercado")

      %{compras: compras, casa: casa}
    end

    test "month build_single loads categories a bounded number of times",
         %{user: user, compras: compras, casa: casa} do
      # The fixture reaches both the detailed card bill and the opened line.
      rows = MonthData.build_single(user, {2026, 10}).expense_rows
      assert Decimal.equal?(Enum.find(rows, &(&1.category_id == compras.id)).total, 300)
      assert Decimal.equal?(Enum.find(rows, &(&1.category_id == casa.id)).total, 150)

      small = category_queries(fn -> MonthData.build_single(user, {2026, 10}) end)
      grow_tree()
      large = category_queries(fn -> MonthData.build_single(user, {2026, 10}) end)

      assert small == large
      assert large <= 4
    end

    test "month comparison loads categories a bounded number of times", %{user: user} do
      compare = fn -> MonthData.build_comparison(user, {2026, 9}, {2026, 10}) end

      small = category_queries(compare)
      grow_tree()
      large = category_queries(compare)

      assert small == large
      assert large <= 8
    end
  end

  describe "reimbursements" do
    setup do
      %{expense_account: account_fixture(), credit_account: account_fixture()}
    end

    test "reimbursement suggestions query count is independent of pair count",
         %{user: user} = ctx do
      add_pairs(ctx, 1..1)

      {one, one_counts} =
        QueryCounter.count(fn -> Transactions.list_reimbursement_suggestions(user) end)

      assert length(one) == 1

      add_pairs(ctx, 2..6)

      {six, six_counts} =
        QueryCounter.count(fn -> Transactions.list_reimbursement_suggestions(user) end)

      assert length(six) == 6

      assert one_counts.total == six_counts.total
    end

    test "reimbursements page computes suggestions once", %{conn: conn} = ctx do
      add_pairs(ctx, 1..1)

      {{:ok, _view, html_one}, one_counts} =
        QueryCounter.count(fn -> live(conn, ~p"/reimbursements") end)

      assert html_one =~ "Reembolso 1"

      add_pairs(ctx, 2..6)

      {{:ok, _view, html_six}, six_counts} =
        QueryCounter.count(fn -> live(conn, ~p"/reimbursements") end)

      assert html_six =~ "Reembolso 6"

      assert one_counts.total == six_counts.total
    end

    test "reimbursements dead render runs the suggestion query exactly once",
         %{conn: conn, user: user} = ctx do
      add_pairs(ctx, 1..6)

      {conn, page_runs} = suggestion_queries(fn -> get(conn, ~p"/reimbursements") end)
      assert html_response(conn, 200) =~ "Reembolso 6"
      assert page_runs == 1

      {_suggestions, direct_runs} =
        suggestion_queries(fn -> Transactions.list_reimbursement_suggestions(user) end)

      assert direct_runs == 1
    end
  end

  defp tx(account, category, amount, date, description) do
    transaction_fixture(%{
      account_id: account.id,
      category_id: category && category.id,
      amount: amount,
      date: date,
      description: description
    })
  end

  defp set_parent(child, parent) do
    {1, _} =
      from(t in Transaction, where: t.id == ^child.id)
      |> Repo.update_all(set: [parent_transaction_id: parent.id])
  end

  # From the 3 categories of the setup to 25: roots and children.
  defp grow_tree do
    roots = for i <- 1..11, do: category_fixture(%{name: "Raiz #{i}"})
    for root <- roots, do: category_fixture(%{name: "Filha de #{root.name}", parent_id: root.id})
  end

  defp category_queries(fun) do
    {_result, counts} = QueryCounter.count(fun)
    QueryCounter.for_table(counts, "categories")
  end

  # Each pair has its own amount, so no expense matches another pair's credit.
  defp add_pairs(ctx, range) do
    for i <- range do
      amount = Decimal.new(100 + i)

      transaction_fixture(%{
        account_id: ctx.expense_account.id,
        amount: Decimal.negate(amount),
        date: ~D[2026-10-01],
        description: "Despesa #{i}",
        reimbursement_status: "pending"
      })

      transaction_fixture(%{
        account_id: ctx.credit_account.id,
        amount: amount,
        date: ~D[2026-10-05],
        description: "Reembolso #{i}"
      })
    end
  end

  # Statements issued by this process that run the suggestion query: the only
  # SELECT in the codebase that references `rejected_reimbursement_pairs`.
  defp suggestion_queries(fun) do
    owner = self()
    tally = :counters.new(1, [])
    handler_id = {__MODULE__, System.unique_integer([:positive])}

    :telemetry.attach(
      handler_id,
      @event,
      fn _event, _measurements, metadata, _config ->
        sql = Map.get(metadata, :query) || ""

        if self() == owner and String.starts_with?(sql, "SELECT") and
             String.contains?(sql, "rejected_reimbursement_pairs"),
           do: :counters.add(tally, 1, 1)
      end,
      nil
    )

    try do
      result = fun.()
      {result, :counters.get(tally, 1)}
    after
      :telemetry.detach(handler_id)
    end
  end
end
