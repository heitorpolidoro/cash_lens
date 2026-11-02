defmodule CashLens.MercadoLivreTenancyTest do
  use CashLens.DataCase, async: true

  alias CashLens.AccountsFixtures
  alias CashLens.MercadoLivre
  alias CashLens.Repo
  alias CashLens.Tenancy
  alias CashLens.Transactions.Transaction
  alias CashLens.TransactionsFixtures

  setup do
    %{a: user_a, b: user_b} = cross_tenant()

    # User A accounts
    ledger_a =
      AccountsFixtures.account_fixture(%{
        user: user_a,
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        is_credit_card: false,
        balance: Decimal.new("0")
      })

    card_a =
      AccountsFixtures.account_fixture(%{
        user: user_a,
        name: "Cartão A",
        bank: "Banco A",
        is_credit_card: true,
        is_order_ledger: false
      })

    # User B accounts
    ledger_b =
      AccountsFixtures.account_fixture(%{
        user: user_b,
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        is_credit_card: false,
        balance: Decimal.new("0")
      })

    card_b =
      AccountsFixtures.account_fixture(%{
        user: user_b,
        name: "Cartão B",
        bank: "Banco B",
        is_credit_card: true,
        is_order_ledger: false
      })

    %{
      user_a: user_a,
      user_b: user_b,
      ledger_a: ledger_a,
      card_a: card_a,
      ledger_b: ledger_b,
      card_b: card_b
    }
  end

  test "cross-user link and unlink return {:error, :not_found}", %{
    user_a: user_a,
    user_b: user_b,
    ledger_a: ledger_a,
    card_a: card_a,
    ledger_b: ledger_b,
    card_b: card_b
  } do
    line_a =
      TransactionsFixtures.transaction_fixture(%{
        user: user_a,
        account_id: card_a.id,
        amount: Decimal.new("-100.00"),
        description: "MERCADOLIVRE A"
      })

    order_a =
      TransactionsFixtures.transaction_fixture(%{
        user: user_a,
        account_id: ledger_a.id,
        amount: Decimal.new("-100.00"),
        description: "Pedido ML A",
        source: "file"
      })

    line_b =
      TransactionsFixtures.transaction_fixture(%{
        user: user_b,
        account_id: card_b.id,
        amount: Decimal.new("-100.00"),
        description: "MERCADOLIVRE B"
      })

    order_b =
      TransactionsFixtures.transaction_fixture(%{
        user: user_b,
        account_id: ledger_b.id,
        amount: Decimal.new("-100.00"),
        description: "Pedido ML B",
        source: "file"
      })

    # User A tries to link user A's line with user B's order
    Tenancy.acting_as(user_a, fn ->
      assert {:error, :not_found} = MercadoLivre.link_orders(user_a, line_a.id, [order_b.id])
      assert {:error, :not_found} = MercadoLivre.link_orders(user_a, line_b.id, [order_a.id])
    end)

    # User B tries to link user B's line with user A's order
    Tenancy.acting_as(user_b, fn ->
      assert {:error, :not_found} = MercadoLivre.link_orders(user_b, line_b.id, [order_a.id])
      assert {:error, :not_found} = MercadoLivre.link_orders(user_b, line_a.id, [order_b.id])
    end)

    # Confirm neither order is linked
    Tenancy.acting_as(user_a, fn ->
      assert is_nil(Repo.get!(Transaction, order_a.id).parent_transaction_id)
    end)

    Tenancy.acting_as(user_b, fn ->
      assert is_nil(Repo.get!(Transaction, order_b.id).parent_transaction_id)
    end)

    # Link user B's order to user B's line
    Tenancy.acting_as(user_b, fn ->
      assert {:ok, _} = MercadoLivre.link_orders(user_b, line_b.id, [order_b.id])
      assert Repo.get!(Transaction, order_b.id).parent_transaction_id == line_b.id
    end)

    # User A tries to unlink user B's order
    Tenancy.acting_as(user_a, fn ->
      assert {:error, :not_found} = MercadoLivre.unlink_order(user_a, order_b.id)
    end)

    # User B's order is still linked to line B
    Tenancy.acting_as(user_b, fn ->
      assert Repo.get!(Transaction, order_b.id).parent_transaction_id == line_b.id
    end)
  end

  test "auto_link for user A leaves user B rows unlinked", %{
    user_a: user_a,
    user_b: user_b,
    ledger_a: ledger_a,
    card_a: card_a,
    ledger_b: ledger_b,
    card_b: card_b
  } do
    _line_a =
      TransactionsFixtures.transaction_fixture(%{
        user: user_a,
        account_id: card_a.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "MERCADOLIVRE COMPRA A"
      })

    order_a =
      TransactionsFixtures.transaction_fixture(%{
        user: user_a,
        account_id: ledger_a.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML A",
        source: "file"
      })

    _line_b =
      TransactionsFixtures.transaction_fixture(%{
        user: user_b,
        account_id: card_b.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "MERCADOLIVRE COMPRA B"
      })

    order_b =
      TransactionsFixtures.transaction_fixture(%{
        user: user_b,
        account_id: ledger_b.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML B",
        source: "file"
      })

    # Run auto_link for user A only
    Tenancy.acting_as(user_a, fn ->
      assert %{linked: 1, ambiguous: 0, unmatched: 0} = MercadoLivre.auto_link(user_a)
    end)

    # Check user A order is linked
    Tenancy.acting_as(user_a, fn ->
      assert not is_nil(Repo.get!(Transaction, order_a.id).parent_transaction_id)
    end)

    # Check user B order is completely unlinked
    Tenancy.acting_as(user_b, fn ->
      assert is_nil(Repo.get!(Transaction, order_b.id).parent_transaction_id)
    end)
  end

  test "clean: true does not touch other users' orders", %{
    user_a: user_a,
    user_b: user_b,
    ledger_a: ledger_a,
    ledger_b: ledger_b
  } do
    order_a =
      TransactionsFixtures.transaction_fixture(%{
        user: user_a,
        account_id: ledger_a.id,
        amount: Decimal.new("-30.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML A unlinked",
        source: "file"
      })

    order_b =
      TransactionsFixtures.transaction_fixture(%{
        user: user_b,
        account_id: ledger_b.id,
        amount: Decimal.new("-40.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML B unlinked",
        source: "file"
      })

    path =
      Path.join(
        System.tmp_dir!(),
        "ml_tenancy_clean_#{System.unique_integer([:positive])}.json"
      )

    File.write!(
      path,
      Jason.encode!([
        %{
          "orderId" => "ORD-A-NEW",
          "title" => "Novo Pedido A",
          "priceStr" => "99,00",
          "dateStr" => "10 de março de 2026"
        }
      ])
    )

    on_exit(fn -> File.rm(path) end)

    Tenancy.acting_as(user_a, fn ->
      assert {:ok, %{cleaned: 1, imported: 1}} =
               MercadoLivre.import_orders(user_a, path,
                 clean: true,
                 reference_date: ~D[2026-03-15]
               )

      assert is_nil(Repo.get(Transaction, order_a.id))
    end)

    Tenancy.acting_as(user_b, fn ->
      # User B's order remains completely intact
      assert Repo.get(Transaction, order_b.id) != nil
      assert Repo.get!(Transaction, order_b.id).amount == Decimal.new("-40.00")
    end)
  end
end
