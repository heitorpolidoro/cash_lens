defmodule CashLens.MercadoLivre.OrderMatcherTest do
  use CashLens.DataCase, async: true

  alias CashLens.AccountsFixtures
  alias CashLens.MercadoLivre
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.TransactionsFixtures
  alias CashLens.Users.User

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)

    ledger_account =
      AccountsFixtures.account_fixture(%{
        user: user,
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        is_credit_card: false,
        accepts_import: false,
        balance: Decimal.new("0")
      })

    card_account =
      AccountsFixtures.account_fixture(%{
        user: user,
        name: "Cartão Nubank",
        bank: "Nubank",
        is_credit_card: true,
        is_order_ledger: false
      })

    %{user: user, ledger_account: ledger_account, card_account: card_account}
  end

  defp create_order(user, ledger_account, attrs) do
    unique = System.unique_integer([:positive])

    TransactionsFixtures.transaction_fixture(
      Map.merge(
        %{
          user: user,
          account_id: ledger_account.id,
          amount: Decimal.new("-50.00"),
          date: ~D[2026-03-10],
          description: "Pedido ML #{unique}",
          source: "file"
        },
        attrs
      )
    )
  end

  defp create_line(user, card_account, attrs) do
    unique = System.unique_integer([:positive])

    TransactionsFixtures.transaction_fixture(
      Map.merge(
        %{
          user: user,
          account_id: card_account.id,
          amount: Decimal.new("-50.00"),
          date: ~D[2026-03-10],
          description: "MERCADOLIVRE*COMPRA #{unique}",
          source: "file"
        },
        attrs
      )
    )
  end

  test "links the single candidate within 5 days", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    # Candidate 5 days after: inclusive
    order1 =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10]
      })

    line1 =
      create_line(user, card_account, %{
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-15],
        description: "MERCADOLIVRE*PRODUTO"
      })

    # Candidate 6 days after: not matched
    order2 =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-30.00"),
        date: ~D[2026-03-01]
      })

    _line2 =
      create_line(user, card_account, %{
        amount: Decimal.new("-30.00"),
        date: ~D[2026-03-07],
        description: "Mercado Pago *Servicos"
      })

    result = MercadoLivre.auto_link(user)

    assert result == %{linked: 1, ambiguous: 0, unmatched: 1}
    assert Repo.get!(Transaction, order1.id).parent_transaction_id == line1.id
    assert is_nil(Repo.get!(Transaction, order2.id).parent_transaction_id)
  end

  test "skips an order with two candidate lines", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    order =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-10]
      })

    _line1 =
      create_line(user, card_account, %{
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-09],
        description: "Mercado Pago *Compra"
      })

    _line2 =
      create_line(user, card_account, %{
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-11],
        description: "MERCADO LIVRE DO BRASIL"
      })

    result = MercadoLivre.auto_link(user)

    assert result == %{linked: 0, ambiguous: 1, unmatched: 0}
    assert is_nil(Repo.get!(Transaction, order.id).parent_transaction_id)
  end

  test "skips two orders for one line", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    _line =
      create_line(user, card_account, %{
        amount: Decimal.new("-75.00"),
        date: ~D[2026-03-10],
        description: "Mercado Pago Pagamento"
      })

    order1 =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-75.00"),
        date: ~D[2026-03-09]
      })

    order2 =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-75.00"),
        date: ~D[2026-03-11]
      })

    result = MercadoLivre.auto_link(user)

    assert result == %{linked: 0, ambiguous: 2, unmatched: 0}
    assert is_nil(Repo.get!(Transaction, order1.id).parent_transaction_id)
    assert is_nil(Repo.get!(Transaction, order2.id).parent_transaction_id)
  end

  test "ignores SUPERMERCADO and installment lines", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    order =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-100.00"),
        date: ~D[2026-03-10]
      })

    _supermercado =
      create_line(user, card_account, %{
        amount: Decimal.new("-100.00"),
        date: ~D[2026-03-10],
        description: "SUPERMERCADO MERCADO SAO PAULO"
      })

    _parc_line =
      create_line(user, card_account, %{
        amount: Decimal.new("-100.00"),
        date: ~D[2026-03-10],
        description: "MercadoLivre PARC 01/03"
      })

    _parcela_line =
      create_line(user, card_account, %{
        amount: Decimal.new("-100.00"),
        date: ~D[2026-03-10],
        description: "Mercado Pago Parcela 2/6"
      })

    result = MercadoLivre.auto_link(user)

    assert result == %{linked: 0, ambiguous: 0, unmatched: 1}
    assert is_nil(Repo.get!(Transaction, order.id).parent_transaction_id)
  end

  test "second run links nothing", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    order =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10]
      })

    line =
      create_line(user, card_account, %{
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "MERCADOLIVRE"
      })

    # Line already linked by hand to an order
    line_hand =
      create_line(user, card_account, %{
        amount: Decimal.new("-120.00"),
        date: ~D[2026-03-10],
        description: "MERCADOPAGO"
      })

    order_hand =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-120.00"),
        date: ~D[2026-03-10]
      })

    assert {:ok, _} = MercadoLivre.link_orders(user, line_hand.id, [order_hand.id])

    # Unlinked order of the same amount as line_hand
    unlinked_order =
      create_order(user, ledger_account, %{
        amount: Decimal.new("-120.00"),
        date: ~D[2026-03-10]
      })

    # First run links order to line; unlinked_order is unmatched because line_hand is already linked
    res1 = MercadoLivre.auto_link(user)
    assert res1 == %{linked: 1, ambiguous: 0, unmatched: 1}
    assert Repo.get!(Transaction, order.id).parent_transaction_id == line.id

    # Second run links nothing
    res2 = MercadoLivre.auto_link(user)
    assert res2 == %{linked: 0, ambiguous: 0, unmatched: 1}

    # Links remain unchanged; line_hand never receives a second order
    assert Repo.get!(Transaction, order.id).parent_transaction_id == line.id
    assert Repo.get!(Transaction, order_hand.id).parent_transaction_id == line_hand.id
    assert is_nil(Repo.get!(Transaction, unlinked_order.id).parent_transaction_id)
  end
end
