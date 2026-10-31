defmodule CashLens.Transactions.OrderLinkedBreakdownTest do
  @moduledoc """
  CL-89: a line with linked Mercado Livre orders is opened into its orders'
  root categories on the month breakdown, and the drill-down listings follow.
  """
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import Ecto.Query, only: [from: 2]

  alias CashLens.Repo
  alias CashLens.Tenancy
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @ml_key "mercado-livre-nao-detalhado"
  @ml_name "Mercado Livre (não detalhado)"

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)

    %{
      user: user,
      checking: account_fixture(%{is_credit_card: false}),
      card: account_fixture(%{is_credit_card: true}),
      ledger: ledger_fixture(user),
      cc: category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"}),
      compras: category_fixture(%{name: "Compras", slug: "compras"}),
      casa: category_fixture(%{name: "Casa", slug: "casa"}),
      transporte: category_fixture(%{name: "Transporte", slug: "transporte"}),
      salario: category_fixture(%{name: "Renda", slug: "renda"})
    }
  end

  defp ledger_fixture(user) do
    account_fixture(%{
      user: user,
      name: "Mercado Livre",
      bank: "Mercado Livre",
      is_order_ledger: true,
      is_credit_card: false,
      accepts_import: false,
      balance: Decimal.new("0")
    })
  end

  defp line(_ctx, account, category, amount, date \\ ~D[2026-10-05], desc \\ "Pix Mercado Pago") do
    transaction_fixture(%{
      account_id: account.id,
      category_id: category && category.id,
      amount: amount,
      date: date,
      description: desc
    })
  end

  # An order as CL-84 stores it: one row on the ledger account, its own
  # (purchase) date, uncategorized unless told otherwise.
  defp order(ledger, amount, category \\ nil, parent \\ nil, user \\ nil) do
    attrs = %{
      account_id: ledger.id,
      category_id: category && category.id,
      amount: amount,
      date: ~D[2026-09-28],
      description: "Pedido ML ##{System.unique_integer([:positive])}",
      external_id: "ml-#{System.unique_integer([:positive])}",
      source: "file"
    }

    order = transaction_fixture(if user, do: Map.put(attrs, :user, user), else: attrs)
    if parent, do: link(order, parent, user), else: order
  end

  defp link(order, parent, user \\ nil), do: set_parent(order, parent && parent.id, user)
  defp unlink(order), do: set_parent(order, nil, nil)

  defp set_parent(order, parent_id, user) do
    update = fn ->
      {1, _} =
        from(t in Transaction, where: t.id == ^order.id)
        |> Repo.update_all(set: [parent_transaction_id: parent_id])
    end

    if user, do: Tenancy.acting_as(user, update), else: update.()
    %{order | parent_transaction_id: parent_id}
  end

  defp child_of(ctx, payment, category, amount, desc) do
    child =
      transaction_fixture(%{
        account_id: ctx.card.id,
        category_id: category && category.id,
        amount: amount,
        date: ~D[2026-09-15],
        description: desc
      })

    link(child, payment)
  end

  defp rows(user), do: Transactions.get_month_category_breakdown(user, 2026, 10)
  defp row(rows, id), do: Enum.find(rows, &(&1.category_id == id))
  defp total(rows, id), do: rows |> row(id) |> Map.fetch!(:total)
  defp dec(v), do: Decimal.new(v)
  defp sum(rows), do: Enum.reduce(rows, dec("0"), &Decimal.add(&2, &1.total))
  defp ids(txs), do: txs |> Enum.map(& &1.id) |> Enum.sort()

  defp cash_listing(user, category_id) do
    Transactions.list_all_transactions(user, %{
      "category_id" => category_id,
      "type" => "debit",
      "cash_accounts_only" => true,
      "exclude_reimbursement_linked" => true,
      "exclude_opened_lines" => true,
      "month" => "10",
      "year" => "2026",
      "sort_order" => "asc"
    })
  end

  test "opens a linked Pix line", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-389.90")
    casa_order = order(ctx.ledger, "-249.90", ctx.casa, pix)
    loose_order = order(ctx.ledger, "-140.00", nil, pix)

    result = rows(ctx.user)

    refute row(result, ctx.compras.id)
    assert Decimal.equal?(total(result, ctx.casa.id), dec("249.90"))
    assert Decimal.equal?(total(result, nil), dec("140.00"))
    refute row(result, @ml_key)
    assert Decimal.equal?(sum(result), dec("389.90"))

    assert ids(Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id)) ==
             [casa_order.id]

    assert ids(Transactions.list_month_line_orders(ctx.user, 2026, 10, "nil")) ==
             [loose_order.id]

    assert Transactions.list_month_line_orders(ctx.user, 2026, 9, ctx.casa.id) == []
    assert cash_listing(ctx.user, ctx.compras.id) == []
    assert Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10) == []
  end

  test "opens a linked card charge inside its bill", ctx do
    payment = line(ctx, ctx.checking, ctx.cc, "-1000.00", ~D[2026-10-10], "Fatura")
    transporte = child_of(ctx, payment, ctx.transporte, "-300.00", "Uber")
    ml_charge = child_of(ctx, payment, ctx.compras, "-450.00", "MERCADOLIVRE")

    card_row_before = total(rows(ctx.user), ctx.cc.id)
    casa_order = order(ctx.ledger, "-320.00", ctx.casa, ml_charge)

    result = rows(ctx.user)

    assert Decimal.equal?(total(result, ctx.casa.id), dec("320.00"))
    refute row(result, ctx.compras.id)
    assert Decimal.equal?(total(result, ctx.transporte.id), dec("300.00"))
    assert row(result, @ml_key).name == @ml_name
    assert is_nil(row(result, @ml_key).type)
    assert Decimal.equal?(total(result, @ml_key), dec("130.00"))
    assert Decimal.equal?(total(result, ctx.cc.id), card_row_before)
    assert Decimal.equal?(total(result, ctx.cc.id), dec("250.00"))
    assert Decimal.equal?(sum(result), dec("1000.00"))

    assert ids(Transactions.list_month_card_children(ctx.user, 2026, 10, ctx.casa.id)) ==
             [casa_order.id]

    assert Transactions.list_month_card_children(ctx.user, 2026, 10, ctx.compras.id) == []

    assert ids(Transactions.list_month_card_children(ctx.user, 2026, 10, ctx.transporte.id)) ==
             [transporte.id]

    assert ids(Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10)) ==
             [ml_charge.id]

    # The cash shape listing never returns a card shape order.
    assert Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id) == []
  end

  test "exclude_opened_lines needs a month and a year", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-100.00")
    order(ctx.ledger, "-100.00", ctx.casa, pix)

    listed = fn filters ->
      ctx.user
      |> Transactions.list_all_transactions(
        Map.merge(%{"category_id" => ctx.compras.id, "exclude_opened_lines" => true}, filters)
      )
      |> ids()
    end

    assert listed.(%{}) == [pix.id]
    assert listed.(%{"month" => "13", "year" => "2026"}) == []
    assert listed.(%{"month" => 10, "year" => 2026}) == []

    assert listed.(%{"exclude_opened_lines" => false, "month" => "10", "year" => "2026"}) == [
             pix.id
           ]
  end

  test "remainder row", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-500.00")
    order(ctx.ledger, "-300.00", ctx.casa, pix)
    ctx.ledger |> order("-200.00", ctx.casa, pix) |> unlink()

    result = rows(ctx.user)

    assert Decimal.equal?(total(result, ctx.casa.id), dec("300.00"))
    assert row(result, @ml_key).name == @ml_name
    assert Decimal.equal?(total(result, @ml_key), dec("200.00"))
    assert Decimal.equal?(sum(result), dec("500.00"))

    assert [listed] = Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10)
    assert listed.id == pix.id
    assert Decimal.equal?(listed.amount, dec("-500.00"))
    assert listed.account.id == ctx.checking.id
  end

  test "uncategorized orders", ctx do
    line(ctx, ctx.checking, nil, "-25.00", ~D[2026-10-02], "Padaria")
    pix = line(ctx, ctx.checking, ctx.compras, "-100.00")
    a = order(ctx.ledger, "-60.00", nil, pix)
    b = order(ctx.ledger, "-40.00", nil, pix)

    result = rows(ctx.user)

    assert [%{category_id: nil, name: "Uncategorized"} = uncategorized] = result
    assert Decimal.equal?(uncategorized.total, dec("125.00"))

    assert ids(Transactions.list_month_line_orders(ctx.user, 2026, 10, "nil")) ==
             Enum.sort([a.id, b.id])
  end

  test "an uncategorized linked line leaves Uncategorized for its orders", ctx do
    pix = line(ctx, ctx.checking, nil, "-80.00")
    casa_order = order(ctx.ledger, "-80.00", ctx.casa, pix)

    result = rows(ctx.user)

    refute row(result, nil)
    assert Decimal.equal?(total(result, ctx.casa.id), dec("80.00"))
    assert cash_listing(ctx.user, "nil") == []

    assert ids(Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id)) ==
             [casa_order.id]
  end

  test "totals are unchanged", ctx do
    line(ctx, ctx.checking, ctx.salario, "5000.00", ~D[2026-10-01], "Salário")
    line(ctx, ctx.checking, ctx.casa, "-90.00", ~D[2026-10-03], "Loja")
    pix = line(ctx, ctx.checking, ctx.compras, "-389.90")
    payment = line(ctx, ctx.checking, ctx.cc, "-1000.00", ~D[2026-10-10], "Fatura")
    child_of(ctx, payment, ctx.transporte, "-300.00", "Uber")
    ml_charge = child_of(ctx, payment, ctx.compras, "-450.00", "MERCADOLIVRE")

    orders = [
      order(ctx.ledger, "-249.90", ctx.casa),
      order(ctx.ledger, "-140.00"),
      order(ctx.ledger, "-320.00", ctx.transporte)
    ]

    unlinked = totals(ctx.user)

    [o1, o2, o3] = orders
    link(o1, pix)
    link(o2, pix)
    link(o3, ml_charge)

    linked = totals(ctx.user)

    assert Decimal.equal?(linked.expenses, unlinked.expenses)
    assert Decimal.equal?(linked.income, unlinked.income)
    assert Decimal.equal?(linked.net, unlinked.net)
    assert Decimal.equal?(linked.expenses, dec("1479.90"))
    assert rows(ctx.user) |> row(@ml_key) |> Map.fetch!(:total) |> Decimal.equal?(dec("130.00"))
  end

  defp totals(user) do
    expenses = sum(rows(user))
    income = sum(Transactions.get_month_income_breakdown(user, 2026, 10))
    %{expenses: expenses, income: income, net: Decimal.sub(income, expenses)}
  end

  test "a reimbursement-linked order stays in the remainder", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-100.00")
    keyed = order(ctx.ledger, "-70.00", ctx.casa, pix)

    from(t in Transaction, where: t.id == ^keyed.id)
    |> Repo.update_all(set: [reimbursement_link_key: Ecto.UUID.generate()])

    result = rows(ctx.user)

    refute row(result, ctx.casa.id)
    assert Decimal.equal?(total(result, @ml_key), dec("100.00"))
    assert Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id) == []
  end

  test "a reimbursement-linked line is not opened", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-100.00")
    order(ctx.ledger, "-100.00", ctx.casa, pix)

    from(t in Transaction, where: t.id == ^pix.id)
    |> Repo.update_all(set: [reimbursement_link_key: Ecto.UUID.generate()])

    assert rows(ctx.user) == []
    assert Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id) == []
    assert Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10) == []
  end

  test "unlinked line unchanged", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-389.90")
    payment = line(ctx, ctx.checking, ctx.cc, "-1000.00", ~D[2026-10-10], "Fatura")
    charge = child_of(ctx, payment, ctx.transporte, "-300.00", "Uber")
    # An order linked to nothing is invisible here.
    order(ctx.ledger, "-50.00", ctx.casa)

    assert [
             %{name: "Cartão de Crédito (não detalhado)", total: card_total},
             %{name: "Compras", total: compras_total},
             %{name: "Transporte", total: transporte_total}
           ] = rows(ctx.user)

    assert Decimal.equal?(card_total, dec("700.00"))
    assert Decimal.equal?(compras_total, dec("389.90"))
    assert Decimal.equal?(transporte_total, dec("300.00"))

    assert ids(cash_listing(ctx.user, ctx.compras.id)) == [pix.id]

    assert ids(Transactions.list_month_card_children(ctx.user, 2026, 10, ctx.transporte.id)) ==
             [charge.id]

    assert Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.casa.id) == []
    assert Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10) == []
  end

  test "other user's orders", ctx do
    pix = line(ctx, ctx.checking, ctx.compras, "-389.90")
    payment = line(ctx, ctx.checking, ctx.cc, "-1000.00", ~D[2026-10-10], "Fatura")
    charge = child_of(ctx, payment, ctx.compras, "-450.00", "MERCADOLIVRE")

    snapshot = fn ->
      %{
        rows: rows(ctx.user),
        cash: ids(cash_listing(ctx.user, ctx.compras.id)),
        card: ids(Transactions.list_month_card_children(ctx.user, 2026, 10, ctx.compras.id)),
        orders_nil: Transactions.list_month_line_orders(ctx.user, 2026, 10, "nil"),
        orders_compras: Transactions.list_month_line_orders(ctx.user, 2026, 10, ctx.compras.id),
        remainder: Transactions.list_month_order_remainder_lines(ctx.user, 2026, 10)
      }
    end

    before = snapshot.()

    %{b: user_b} = Tenancy.cross_tenant()
    ledger_b = ledger_fixture(user_b)
    checking_b = account_fixture(%{user: user_b, is_credit_card: false})

    pix_b =
      transaction_fixture(%{
        user: user_b,
        account_id: checking_b.id,
        amount: "-100.00",
        date: ~D[2026-10-05],
        description: "Pix B"
      })

    order(ledger_b, "-100.00", nil, pix_b, user_b)
    # B's orders pointing at A's lines must not open them.
    stray = order(ledger_b, "-389.90", nil, nil, user_b)
    link(stray, pix, user_b)
    stray_card = order(ledger_b, "-450.00", nil, nil, user_b)
    link(stray_card, charge, user_b)

    assert snapshot.() == before
    assert ids(cash_listing(ctx.user, ctx.compras.id)) == [pix.id]
    assert Decimal.equal?(total(before.rows, ctx.compras.id), dec("839.90"))
  end
end
