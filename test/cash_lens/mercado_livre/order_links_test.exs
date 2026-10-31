defmodule CashLens.MercadoLivre.OrderLinksTest do
  use CashLens.DataCase, async: true

  alias CashLens.AccountsFixtures
  alias CashLens.CategoriesFixtures
  alias CashLens.MercadoLivre
  alias CashLens.Repo
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLens.TransactionsFixtures
  alias CashLens.Users.User

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)
    %{user: user}
  end

  defp create_order_ledger_account(user) do
    AccountsFixtures.account_fixture(%{
      user: user,
      name: "Mercado Livre",
      bank: "Mercado Livre",
      is_order_ledger: true,
      is_credit_card: false,
      accepts_import: false,
      balance: Decimal.new("0")
    })
  end

  defp create_card_account(user) do
    AccountsFixtures.account_fixture(%{
      user: user,
      name: "Cartão XP",
      bank: "XP",
      is_credit_card: true,
      is_order_ledger: false
    })
  end

  defp create_cash_account(user) do
    AccountsFixtures.account_fixture(%{
      user: user,
      name: "Conta Corrente",
      bank: "Itaú",
      is_credit_card: false,
      is_order_ledger: false
    })
  end

  defp create_order(user, ledger_account, amount, attrs \\ %{}) do
    TransactionsFixtures.transaction_fixture(
      attrs
      |> Map.merge(%{
        user: user,
        account_id: ledger_account.id,
        amount: amount,
        description: "Pedido ML (##{System.unique_integer([:positive])})",
        source: "file"
      })
    )
  end

  test "links one order of the same amount", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)
    cash_account = create_cash_account(user)

    card_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00"),
        description: "MERCADOLIVRE*PRODUTO",
        source: "file"
      })

    order1 = create_order(user, ledger_account, Decimal.new("-100.00"))

    assert {:ok, [updated1]} = MercadoLivre.link_orders(user, card_line.id, [order1.id])
    assert updated1.parent_transaction_id == card_line.id
    assert Repo.get!(Transaction, order1.id).parent_transaction_id == card_line.id

    pix_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("-50.00"),
        description: "Pix enviado - Mercado Pago",
        source: "file"
      })

    order2 = create_order(user, ledger_account, Decimal.new("-50.00"))

    assert {:ok, [updated2]} = MercadoLivre.link_orders(user, pix_line.id, [order2.id])
    assert updated2.parent_transaction_id == pix_line.id
    assert Repo.get!(Transaction, order2.id).parent_transaction_id == pix_line.id
  end

  test "links several orders that sum to the line", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)

    card_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-150.00"),
        description: "MERCADOLIVRE*COMPRA",
        source: "file"
      })

    order1 = create_order(user, ledger_account, Decimal.new("-90.00"))
    order2 = create_order(user, ledger_account, Decimal.new("-60.00"))

    assert {:ok, [up1, up2]} =
             MercadoLivre.link_orders(user, card_line.id, [order1.id, order2.id])

    assert up1.parent_transaction_id == card_line.id
    assert up2.parent_transaction_id == card_line.id
    assert Repo.get!(Transaction, order1.id).parent_transaction_id == card_line.id
    assert Repo.get!(Transaction, order2.id).parent_transaction_id == card_line.id
  end

  test "refuses orders that do not sum", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)

    card_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-150.00"),
        description: "MERCADOLIVRE*COMPRA",
        source: "file"
      })

    order1 = create_order(user, ledger_account, Decimal.new("-90.00"))
    order2 = create_order(user, ledger_account, Decimal.new("-50.00"))

    assert {:error, :amount_mismatch} =
             MercadoLivre.link_orders(user, card_line.id, [order1.id, order2.id])

    assert is_nil(Repo.get!(Transaction, order1.id).parent_transaction_id)
    assert is_nil(Repo.get!(Transaction, order2.id).parent_transaction_id)
  end

  test "refuses an ineligible line", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)
    cash_account = create_cash_account(user)

    order = create_order(user, ledger_account, Decimal.new("-100.00"))

    # Line on order-ledger account
    ledger_line = create_order(user, ledger_account, Decimal.new("-100.00"))
    assert {:error, :invalid_line} = MercadoLivre.link_orders(user, ledger_line.id, [order.id])

    # Line with positive amount
    positive_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("100.00"),
        description: "positive line #{System.unique_integer([:positive])}"
      })

    assert {:error, :invalid_line} = MercadoLivre.link_orders(user, positive_line.id, [order.id])

    # Line with transfer_key
    transfer_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("-100.00"),
        description: "transfer line #{System.unique_integer([:positive])}",
        transfer_key: Ecto.UUID.generate()
      })

    assert {:error, :invalid_line} = MercadoLivre.link_orders(user, transfer_line.id, [order.id])

    # Line categorized under cartao-de-credito
    card_bill_category =
      CategoriesFixtures.category_fixture(%{
        user: user,
        name: "Cartão de Crédito",
        slug: "cartao-de-credito"
      })

    bill_payment_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("-100.00"),
        description: "bill payment #{System.unique_integer([:positive])}",
        category_id: card_bill_category.id
      })

    assert {:error, :invalid_line} =
             MercadoLivre.link_orders(user, bill_payment_line.id, [order.id])

    # Line categorized under transfer
    transfer_category =
      CategoriesFixtures.category_fixture(%{
        user: user,
        name: "Transferência",
        slug: "transfer"
      })

    transfer_cat_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("-100.00"),
        description: "transfer cat line #{System.unique_integer([:positive])}",
        category_id: transfer_category.id
      })

    assert {:error, :invalid_line} =
             MercadoLivre.link_orders(user, transfer_cat_line.id, [order.id])

    # Line with non-order child
    parent_line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: cash_account.id,
        amount: Decimal.new("-100.00"),
        description: "parent line #{System.unique_integer([:positive])}"
      })

    _card_child =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00"),
        description: "card child #{System.unique_integer([:positive])}",
        parent_transaction_id: parent_line.id
      })

    assert {:error, :invalid_line} = MercadoLivre.link_orders(user, parent_line.id, [order.id])
  end

  test "refuses an already linked order", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)

    line1 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00"),
        description: "card line 1 #{System.unique_integer([:positive])}"
      })

    line2 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00"),
        description: "card line 2 #{System.unique_integer([:positive])}"
      })

    order = create_order(user, ledger_account, Decimal.new("-100.00"))

    assert {:ok, _} = MercadoLivre.link_orders(user, line1.id, [order.id])
    assert {:error, :already_linked} = MercadoLivre.link_orders(user, line2.id, [order.id])
  end

  test "unlink clears only that order", %{user: user} do
    ledger_account = create_order_ledger_account(user)
    card_account = create_card_account(user)

    line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00")
      })

    order1 = create_order(user, ledger_account, Decimal.new("-60.00"))
    order2 = create_order(user, ledger_account, Decimal.new("-40.00"))

    assert {:ok, _} = MercadoLivre.link_orders(user, line.id, [order1.id, order2.id])

    assert {:ok, unlinked1} = MercadoLivre.unlink_order(user, order1.id)
    assert is_nil(unlinked1.parent_transaction_id)
    assert is_nil(Repo.get!(Transaction, order1.id).parent_transaction_id)

    # Line and sibling order are unchanged
    assert Repo.get!(Transaction, order2.id).parent_transaction_id == line.id
    assert Repo.get!(Transaction, line.id).id == line.id

    # Unlinking an already unlinked order is a no-op
    assert {:ok, unlinked_again} = MercadoLivre.unlink_order(user, order1.id)
    assert is_nil(unlinked_again.parent_transaction_id)

    # Unlinking a non-order transaction returns {:error, :not_an_order}
    assert {:error, :not_an_order} = MercadoLivre.unlink_order(user, line.id)

    # Linking with empty order_ids returns {:error, :not_found}
    assert {:error, :not_found} = MercadoLivre.link_orders(user, line.id, [])

    # Linking with a non-order in order_ids returns {:error, :not_an_order}
    not_an_order =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-100.00"),
        description: "another card line #{System.unique_integer([:positive])}"
      })

    assert {:error, :not_an_order} =
             MercadoLivre.link_orders(user, line.id, [not_an_order.id])

    # Linking with a non-existent line returns {:error, :not_found}
    fake_id = Ecto.UUID.generate()
    assert {:error, :not_found} = MercadoLivre.link_orders(user, fake_id, [order1.id])

    # Unlinking a non-existent order returns {:error, :not_found}
    assert {:error, :not_found} = MercadoLivre.unlink_order(user, fake_id)
  end

  test "linking leaves the historical category summary unchanged", %{user: user} do
    category =
      CategoriesFixtures.category_fixture(%{
        user: user,
        name: "Compras Online",
        slug: "compras-online"
      })

    card_account = create_card_account(user)
    ledger_account = create_order_ledger_account(user)

    line =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-120.00"),
        date: ~D[2026-03-10],
        category_id: category.id
      })

    before_summary = Transactions.get_historical_category_summary(user)
    assert before_summary != []

    order = create_order(user, ledger_account, Decimal.new("-120.00"), %{date: ~D[2026-03-10]})

    assert {:ok, _} = MercadoLivre.link_orders(user, line.id, [order.id])

    after_summary = Transactions.get_historical_category_summary(user)
    assert after_summary == before_summary
  end
end
