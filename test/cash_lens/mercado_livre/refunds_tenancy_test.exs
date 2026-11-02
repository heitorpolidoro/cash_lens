defmodule CashLens.MercadoLivre.RefundsTenancyTest do
  @moduledoc """
  User A never sees user B's orders or refunds in suggestions or search, and
  cannot link, unlink or reject with an id of user B.

  The calls made for A with B's ids run with the process pinned to B on
  purpose: row-level security would then let B's rows through, so what keeps
  them out is only the application-level `Ownership.scope/2` filter.
  """
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.MercadoLivre.Refunds
  alias CashLens.MercadoLivre.RejectedRefundOrderPair
  alias CashLens.Tenancy
  alias CashLens.Transactions.Transaction

  @refund_desc "Pix-Envio devolvido - MERCADO PAGO INSTITUICAO D"

  setup do
    %{a: a, b: b} = cross_tenant()

    %{a: a, b: b}
    |> Map.merge(prefixed(:a, Tenancy.acting_as(a, fn -> world(a) end)))
    |> Map.merge(prefixed(:b, Tenancy.acting_as(b, fn -> world(b) end)))
  end

  defp world(user) do
    bank = account_fixture(%{user: user, name: "Conta Corrente"})

    ledger =
      account_fixture(%{
        user: user,
        name: "Mercado Livre",
        is_order_ledger: true,
        accepts_import: false,
        balance: "0"
      })

    order =
      transaction_fixture(%{
        user: user,
        account_id: ledger.id,
        description: "Pedido",
        amount: "-65.94",
        date: ~D[2025-02-09]
      })

    refund =
      transaction_fixture(%{
        user: user,
        account_id: bank.id,
        description: @refund_desc,
        amount: "65.94",
        date: ~D[2025-02-13]
      })

    linked =
      transaction_fixture(%{
        user: user,
        account_id: bank.id,
        description: @refund_desc,
        amount: "10.00",
        date: ~D[2025-02-14]
      })

    big_order =
      transaction_fixture(%{
        user: user,
        account_id: ledger.id,
        description: "Pedido grande",
        amount: "-500.00",
        date: ~D[2025-02-01]
      })

    {:ok, linked} = Refunds.link(user, linked.id, big_order.id)

    %{order: order, refund: refund, linked: linked, big_order: big_order}
  end

  defp prefixed(prefix, map),
    do: Map.new(map, fn {k, v} -> {:"#{prefix}_#{k}", v} end)

  defp snapshot(user) do
    Tenancy.acting_as(user, fn ->
      {Repo.all(from t in Transaction, order_by: t.id, select: {t.id, t.refunded_order_id}),
       Repo.all(RejectedRefundOrderPair)}
    end)
  end

  test "B's orders never appear in A's suggestions or search", ctx do
    Tenancy.acting_as(ctx.a, fn ->
      suggested = Enum.map(Refunds.suggestions(ctx.a, ctx.a_refund), & &1.id)
      assert suggested == [ctx.a_order.id]

      searched = Enum.map(Refunds.search_orders(ctx.a, ctx.a_refund, ""), & &1.id)
      assert ctx.a_order.id in searched
      refute ctx.b_order.id in searched
      refute ctx.b_big_order.id in searched
    end)
  end

  test "A gets nothing for B's refunds even when pinned to B", ctx do
    Tenancy.acting_as(ctx.b, fn ->
      assert Refunds.suggestions(ctx.a, ctx.b_refund) == []
      assert Refunds.suggestions(ctx.a, ctx.b_refund.id) == []
      assert Refunds.search_orders(ctx.a, ctx.b_refund, "") == []
      assert Refunds.linked_order(ctx.a, ctx.b_linked) == nil

      # B's own view is intact
      assert [%{id: id}] = Refunds.suggestions(ctx.b, ctx.b_refund)
      assert id == ctx.b_order.id
    end)
  end

  test "linking, unlinking or rejecting with an id of B is not found and writes nothing",
       ctx do
    before_a = snapshot(ctx.a)
    before_b = snapshot(ctx.b)

    Tenancy.acting_as(ctx.b, fn ->
      assert {:error, :not_found} = Refunds.link(ctx.a, ctx.b_refund.id, ctx.b_order.id)
      assert {:error, :not_found} = Refunds.unlink(ctx.a, ctx.b_linked.id)
      assert {:error, :not_found} = Refunds.reject(ctx.a, ctx.b_refund.id, ctx.b_order.id)
    end)

    Tenancy.acting_as(ctx.a, fn ->
      # A's refund with B's order, and B's refund with A's order
      assert {:error, :not_found} = Refunds.link(ctx.a, ctx.a_refund.id, ctx.b_order.id)
      assert {:error, :not_found} = Refunds.link(ctx.a, ctx.b_refund.id, ctx.a_order.id)
      assert {:error, :not_found} = Refunds.reject(ctx.a, ctx.a_refund.id, ctx.b_order.id)
      assert {:error, :not_found} = Refunds.reject(ctx.a, ctx.b_refund.id, ctx.a_order.id)
    end)

    assert snapshot(ctx.a) == before_a
    assert snapshot(ctx.b) == before_b
  end
end
