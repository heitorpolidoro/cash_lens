defmodule CashLens.MercadoLivre.RefundsTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.MercadoLivre.Refunds
  alias CashLens.MercadoLivre.RejectedRefundOrderPair
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @refund_desc "Pix-Envio devolvido - MERCADO PAGO INSTITUICAO D"

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)
    bank = account_fixture(%{user: user, name: "Conta Corrente", bank: "Bradesco"})

    ledger =
      account_fixture(%{
        user: user,
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        accepts_import: false,
        balance: "0"
      })

    %{user: user, bank: bank, ledger: ledger}
  end

  defp refund(bank, attrs) do
    transaction_fixture(
      Map.merge(%{account_id: bank.id, description: @refund_desc, amount: "100.00"}, attrs)
    )
  end

  defp order(ledger, attrs) do
    transaction_fixture(
      Map.merge(%{account_id: ledger.id, description: "Pedido", amount: "-100.00"}, attrs)
    )
  end

  defp ids(list), do: Enum.map(list, & &1.id)

  defp reload(user, tx), do: Transactions.get_transaction!(user, tx.id)

  describe "suggestions/2" do
    test "suggests same-amount order", %{user: user, bank: bank, ledger: ledger} do
      r = refund(bank, %{amount: "1588.90", date: ~D[2025-02-06]})

      same = order(ledger, %{amount: "-1588.90", date: ~D[2025-01-28], description: "Cadeira"})
      older_same = order(ledger, %{amount: "-1588.90", date: ~D[2024-12-15]})
      _different = order(ledger, %{amount: "-1899.00", date: ~D[2025-02-02]})
      _later = order(ledger, %{amount: "-1588.90", date: ~D[2025-02-07]})
      _too_old = order(ledger, %{amount: "-1588.90", date: ~D[2024-08-09]})
      _edge = order(ledger, %{amount: "-1588.90", date: ~D[2024-08-10], description: "Edge"})

      _other_account =
        transaction_fixture(%{account_id: bank.id, amount: "-1588.90", date: ~D[2025-02-01]})

      suggestions = Refunds.suggestions(user, r)

      # closest date first; the 180-day edge (2024-08-10) is inside the window
      assert [first, second, third] = suggestions
      assert first.id == same.id
      assert second.id == older_same.id
      assert third.description == "Edge"

      lower =
        refund(bank, %{
          description: "pix-envio devolvido - mercado pago x",
          amount: "1588.90",
          date: ~D[2025-02-06]
        })

      assert same.id in ids(Refunds.suggestions(user, lower))

      other =
        refund(bank, %{description: "Estorno compra", amount: "1588.90", date: ~D[2025-02-06]})

      assert Refunds.suggestions(user, other) == []
    end

    test "caps at five suggestions", %{user: user, bank: bank, ledger: ledger} do
      r = refund(bank, %{date: ~D[2025-02-06]})
      for d <- 1..7, do: order(ledger, %{date: Date.add(~D[2025-02-06], -d)})

      assert length(Refunds.suggestions(user, r)) == 5
    end

    test "a non-linkable credit gets no suggestions", %{user: user, bank: bank, ledger: ledger} do
      _o = order(ledger, %{date: ~D[2025-02-01]})
      debit = refund(bank, %{amount: "-100.00", date: ~D[2025-02-06]})
      assert Refunds.suggestions(user, debit) == []

      on_ledger =
        order(ledger, %{description: @refund_desc, amount: "100.00", date: ~D[2025-02-06]})

      assert Refunds.suggestions(user, on_ledger) == []

      transfer = refund(bank, %{date: ~D[2025-02-06]})

      {:ok, transfer} =
        Transactions.update_transaction(user, transfer, %{transfer_key: Ecto.UUID.generate()})

      assert Refunds.suggestions(user, transfer) == []
    end
  end

  test "rejected pair is not suggested again", %{user: user, bank: bank, ledger: ledger} do
    r = refund(bank, %{date: ~D[2025-02-06]})
    o = order(ledger, %{date: ~D[2025-02-01]})
    o2 = order(ledger, %{date: ~D[2025-01-20]})

    assert ids(Refunds.suggestions(user, r)) == [o.id, o2.id]
    assert {:ok, %RejectedRefundOrderPair{}} = Refunds.reject(user, r.id, o.id)
    # rejecting twice is harmless
    assert {:ok, _} = Refunds.reject(user, r.id, o.id)

    assert ids(Refunds.suggestions(user, r)) == [o2.id]

    assert Repo.exists?(
             from p in RejectedRefundOrderPair,
               where: p.refund_id == ^r.id and p.order_id == ^o.id and p.user_id == ^user.id
           )

    # still reachable through the manual search
    assert o.id in ids(Refunds.search_orders(user, r, ""))
  end

  test "reject refuses a non-order", %{user: user, bank: bank} do
    r = refund(bank, %{})
    not_order = transaction_fixture(%{account_id: bank.id, amount: "-100.00"})
    assert {:error, :not_found} = Refunds.reject(user, r.id, not_order.id)
  end

  test "linked refund and full order", %{user: user, bank: bank, ledger: ledger} do
    o = order(ledger, %{amount: "-100.00", date: ~D[2025-02-01]})
    r1 = refund(bank, %{amount: "100.00", date: ~D[2025-02-06]})
    r2 = refund(bank, %{amount: "100.00", date: ~D[2025-02-07]})

    assert {:ok, linked} = Refunds.link(user, r1.id, o.id)
    assert linked.refunded_order_id == o.id

    # a linked refund has no suggestions; the order with a refund is not suggested again
    assert Refunds.suggestions(user, reload(user, r1)) == []
    assert Refunds.suggestions(user, r2) == []

    # linking again is refused
    assert {:error, :already_linked} = Refunds.link(user, r1.id, o.id)

    # exceeding the order's amount is refused with nothing written
    assert {:error, :exceeds_order_amount} = Refunds.link(user, r2.id, o.id)
    assert reload(user, r2).refunded_order_id == nil
    refute o.id in ids(Refunds.search_orders(user, r2, ""))

    # two partial refunds summing to the amount both link
    big = order(ledger, %{amount: "-150.00", date: ~D[2025-02-01]})
    p1 = refund(bank, %{amount: "100.00", description: "Estorno 1"})
    p2 = refund(bank, %{amount: "50.00", description: "Estorno 2"})
    p3 = refund(bank, %{amount: "0.01", description: "Estorno 3"})
    assert {:ok, _} = Refunds.link(user, p1.id, big.id)
    assert big.id in ids(Refunds.search_orders(user, p2, ""))
    assert {:ok, _} = Refunds.link(user, p2.id, big.id)
    assert {:error, :exceeds_order_amount} = Refunds.link(user, p3.id, big.id)
  end

  test "link refuses non-linkable refunds and non-orders", %{
    user: user,
    bank: bank,
    ledger: ledger
  } do
    o = order(ledger, %{})
    debit = transaction_fixture(%{account_id: bank.id, amount: "-100.00"})
    assert {:error, :not_linkable} = Refunds.link(user, debit.id, o.id)

    r = refund(bank, %{})

    not_order =
      transaction_fixture(%{account_id: bank.id, amount: "-100.00", description: "Mercado"})

    assert {:error, :not_found} = Refunds.link(user, r.id, not_order.id)
    assert {:error, :not_found} = Refunds.link(user, r.id, "not-a-uuid")
  end

  test "CL-82 refunds", %{user: user, bank: bank, ledger: ledger} do
    compras = category_fixture(%{name: "Compras"})
    casa = category_fixture(%{name: "Casa"})
    eletronicos = category_fixture(%{name: "Eletrônicos"})

    r1 = refund(bank, %{amount: "1588.90", date: ~D[2025-02-06], category_id: compras.id})
    r2 = refund(bank, %{amount: "65.94", date: ~D[2025-02-13], category_id: compras.id})

    o1 = order(ledger, %{amount: "-1588.90", date: ~D[2025-01-28], category_id: casa.id})
    o2 = order(ledger, %{amount: "-65.94", date: ~D[2025-02-09], category_id: eletronicos.id})

    for {r, o, cat} <- [{r1, o1, casa}, {r2, o2, eletronicos}] do
      assert [first | _] = Refunds.suggestions(user, r)
      assert first.id == o.id

      assert {:ok, _} = Refunds.link(user, r.id, first.id)
      linked = reload(user, r)
      assert linked.refunded_order_id == o.id
      assert linked.category_id == cat.id
      refute linked.category_id == compras.id
      assert Refunds.linked_order(user, linked).id == o.id
    end
  end

  test "category follows the order", %{user: user, bank: bank, ledger: ledger} do
    casa = category_fixture(%{name: "Casa"})
    lazer = category_fixture(%{name: "Lazer"})
    saude = category_fixture(%{name: "Saúde"})

    o = order(ledger, %{category_id: casa.id, date: ~D[2025-02-01]})
    r = refund(bank, %{date: ~D[2025-02-06]})
    assert {:ok, _} = Refunds.link(user, r.id, o.id)
    assert reload(user, r).category_id == casa.id

    {:ok, _} = Transactions.update_transaction(user, reload(user, o), %{category_id: lazer.id})
    assert reload(user, r).category_id == lazer.id

    {:ok, _} = Transactions.update_transaction_category(user, o.id, saude.id)
    assert reload(user, r).category_id == saude.id

    {:ok, _} = Transactions.update_transaction_category(user, o.id, nil)
    assert reload(user, r).category_id == nil

    {:ok, _} = Transactions.update_transaction_category(user, o.id, casa.id)

    assert {:ok, unlinked} = Refunds.unlink(user, r.id)
    assert unlinked.refunded_order_id == nil
    assert reload(user, r).category_id == casa.id
    assert {:error, :not_linked} = Refunds.unlink(user, r.id)

    # after unlink the order's category no longer moves the refund
    {:ok, _} = Transactions.update_transaction_category(user, o.id, lazer.id)
    assert reload(user, r).category_id == casa.id
  end

  test "an uncategorized order clears the refund's category on link", %{
    user: user,
    bank: bank,
    ledger: ledger
  } do
    compras = category_fixture(%{name: "Compras"})
    o = order(ledger, %{date: ~D[2025-02-01]})
    r = refund(bank, %{date: ~D[2025-02-06], category_id: compras.id})
    assert {:ok, _} = Refunds.link(user, r.id, o.id)
    assert reload(user, r).category_id == nil
  end

  describe "search_orders/3" do
    test "matches description or amount", %{user: user, bank: bank, ledger: ledger} do
      r = refund(bank, %{amount: "65.94"})
      cadeira = order(ledger, %{description: "Cadeira gamer", amount: "-1588.90"})
      capa = order(ledger, %{description: "Capa de celular", amount: "-65.94"})
      _small = order(ledger, %{description: "Cabo", amount: "-10.00"})

      assert ids(Refunds.search_orders(user, r, "")) |> Enum.sort() ==
               Enum.sort([cadeira.id, capa.id])

      assert ids(Refunds.search_orders(user, r, "cadeira")) == [cadeira.id]
      assert ids(Refunds.search_orders(user, r, "65,94")) == [capa.id]
      assert ids(Refunds.search_orders(user, r, "R$ 1.588,90")) == [cadeira.id]
      assert ids(Refunds.search_orders(user, r, "1588.90")) == [cadeira.id]
    end
  end

  test "linkable?/1 and linked_order/2", %{user: user, bank: bank, ledger: ledger} do
    r = refund(bank, %{})
    assert Refunds.linkable?(Repo.preload(r, :account))
    refute Refunds.linkable?(Repo.preload(order(ledger, %{amount: "5.00"}), :account))
    assert Refunds.linked_order(user, r) == nil
    assert %Transaction{} = r
  end
end
