defmodule CashLens.MercadoLivreTest do
  use CashLens.DataCase, async: true

  alias CashLens.Accounts.Account
  alias CashLens.MercadoLivre
  alias CashLens.Ownership
  alias CashLens.Tenancy
  alias CashLens.Transactions.PendingImportRow
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id)}
  end

  defp write_fixture!(entries) do
    path =
      Path.join(
        System.tmp_dir!(),
        "ml_orders_#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, Jason.encode!(entries))
    on_exit(fn -> File.rm(path) end)
    path
  end

  describe "import_orders/3" do
    # 77 of the 589 scraped orders had titles over 255 characters (2026-10-31).
    test "imports an order whose title is longer than 255 characters", %{user: user} do
      title = String.duplicate("Kit 2 Blusas Manga Curta + ", 40)

      path =
        write_fixture!([
          %{
            "orderId" => "2000018938947368",
            "title" => title,
            "priceStr" => "199,90",
            "dateStr" => "12 de dezembro de 2025",
            "url" => "https://example.com/long"
          }
        ])

      assert {:ok, %{imported: 1}} =
               MercadoLivre.import_orders(user, path, reference_date: ~D[2026-03-01])

      assert [%Transaction{description: description}] =
               Transaction |> Ownership.scope(user) |> Repo.all()

      assert String.starts_with?(description, title)
    end

    test "imports one transaction per order", %{user: user} do
      path =
        write_fixture!([
          %{
            "orderId" => "2000011234567890",
            "title" => "Fone Bluetooth",
            "priceStr" => "1.588,90",
            "dateStr" => "12 de dezembro de 2025",
            "url" => "https://example.com/1"
          },
          %{
            "orderId" => "2000011234567891",
            "title" => "Cabo USB",
            "priceStr" => "65,94",
            "dateStr" => "13 de fev.",
            "url" => "https://example.com/2"
          },
          %{
            "orderId" => "2000011234567892",
            "title" => "Produto Mercado Livre",
            "priceStr" => "0,00",
            "dateStr" => "14 de fev.",
            "url" => "https://example.com/3"
          }
        ])

      assert {:ok, %{imported: 2, existing: 0, skipped: 1, account_created: true}} =
               MercadoLivre.import_orders(user, path, reference_date: ~D[2025-03-01])

      assert [%Account{} = account] =
               Account |> Ownership.scope(user) |> Repo.all()

      assert account.name == "Mercado Livre"
      assert account.bank == "Mercado Livre"
      assert account.is_order_ledger == true
      assert account.is_credit_card == false
      assert account.accepts_import == false
      assert Decimal.equal?(account.balance, Decimal.new("0"))

      txs =
        Transaction
        |> Ownership.scope(user)
        |> order_by([t], asc: t.date)
        |> Repo.all()

      assert [tx1, tx2] = txs

      assert tx1.account_id == account.id
      assert tx1.date == ~D[2025-02-13]
      assert Decimal.equal?(tx1.amount, Decimal.new("-65.94"))
      assert tx1.description == "Cabo USB (#2000011234567891)"
      assert tx1.external_id == "2000011234567891"
      assert tx1.source == "file"

      assert tx2.account_id == account.id
      assert tx2.date == ~D[2025-12-12]
      assert Decimal.equal?(tx2.amount, Decimal.new("-1588.90"))
      assert tx2.description == "Fone Bluetooth (#2000011234567890)"
      assert tx2.external_id == "2000011234567890"
      assert tx2.source == "file"
    end

    test "re-import creates nothing", %{user: user} do
      path =
        write_fixture!([
          %{
            "orderId" => "2000011234567890",
            "title" => "Fone Bluetooth",
            "priceStr" => "100,00",
            "dateStr" => "10 de janeiro de 2026"
          },
          %{
            "orderId" => "2000011234567891",
            "title" => "Zero",
            "priceStr" => "0,00",
            "dateStr" => "10 de janeiro de 2026"
          }
        ])

      assert {:ok, %{imported: 1, existing: 0, skipped: 1, account_created: true}} =
               MercadoLivre.import_orders(user, path, reference_date: ~D[2026-01-15])

      assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 1

      assert {:ok, %{imported: 0, existing: 1, skipped: 1, account_created: false}} =
               MercadoLivre.import_orders(user, path, reference_date: ~D[2026-01-15])

      assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 1
      assert Repo.aggregate(Ownership.scope(Account, user), :count) == 1
    end

    test "split-payment ids", %{user: user} do
      path =
        write_fixture!([
          %{
            "orderId" => "X",
            "title" => "Compra Parcelada",
            "priceStr" => "1.200,00",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "X-p2",
            "title" => "Compra Parcelada",
            "priceStr" => "388,90",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "X",
            "title" => "Compra Parcelada",
            "priceStr" => "1.200,00",
            "dateStr" => "6 de fevereiro de 2025"
          }
        ])

      assert {:ok, %{imported: 2, existing: 0, skipped: 0}} =
               MercadoLivre.import_orders(user, path, reference_date: ~D[2025-03-01])

      txs =
        Transaction
        |> Ownership.scope(user)
        |> order_by([t], asc: t.external_id)
        |> Repo.all()

      assert [tx1, tx2] = txs
      assert tx1.external_id == "X"
      assert Decimal.equal?(tx1.amount, Decimal.new("-1200.00"))
      assert tx2.external_id == "X-p2"
      assert Decimal.equal?(tx2.amount, Decimal.new("-388.90"))
    end

    test "same date and amount", %{user: user} do
      path1 =
        write_fixture!([
          %{
            "orderId" => "ORD-1",
            "title" => "Item A",
            "priceStr" => "50,00",
            "dateStr" => "10 de março de 2025"
          }
        ])

      path2 =
        write_fixture!([
          %{
            "orderId" => "ORD-2",
            "title" => "Item B",
            "priceStr" => "50,00",
            "dateStr" => "10 de março de 2025"
          }
        ])

      assert {:ok, %{imported: 1}} =
               MercadoLivre.import_orders(user, path1, reference_date: ~D[2025-03-15])

      # Even when imported in a later run with identical date and amount, the second
      # order is inserted directly and never parked in pending_import_rows.
      assert {:ok, %{imported: 1}} =
               MercadoLivre.import_orders(user, path2, reference_date: ~D[2025-03-15])

      assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 2
      assert Repo.aggregate(Ownership.scope(PendingImportRow, user), :count) == 0
    end

    test "two users" do
      %{a: user_a, b: user_b} = cross_tenant()

      path =
        write_fixture!([
          %{
            "orderId" => "20000999",
            "title" => "Teclado Mecânico",
            "priceStr" => "250,00",
            "dateStr" => "20 de janeiro de 2026"
          }
        ])

      b_accounts_before =
        Tenancy.acting_as(user_b, fn ->
          Repo.aggregate(Ownership.scope(Account, user_b), :count)
        end)

      b_txs_before =
        Tenancy.acting_as(user_b, fn ->
          Repo.aggregate(Ownership.scope(Transaction, user_b), :count)
        end)

      Tenancy.acting_as(user_a, fn ->
        assert {:ok, %{imported: 1, existing: 0, skipped: 0}} =
                 MercadoLivre.import_orders(user_a, path, reference_date: ~D[2026-01-25])

        assert [%Account{user_id: acc_uid, is_order_ledger: true}] =
                 Repo.all(Ownership.scope(Account, user_a))

        assert acc_uid == user_a.id

        assert [%Transaction{user_id: tx_uid, external_id: "20000999"}] =
                 Repo.all(Ownership.scope(Transaction, user_a))

        assert tx_uid == user_a.id
      end)

      Tenancy.acting_as(user_b, fn ->
        assert Repo.aggregate(Ownership.scope(Account, user_b), :count) == b_accounts_before
        assert Repo.aggregate(Ownership.scope(Transaction, user_b), :count) == b_txs_before
      end)
    end

    test "clean: true removes unlinked orders and preserves linked orders", %{user: user} do
      # 1. Import initial orders to create account and 2 orders
      initial_fixture =
        write_fixture!([
          %{
            "orderId" => "ORD-UNLINKED-1",
            "title" => "Old Unlinked Order",
            "priceStr" => "50,00",
            "dateStr" => "10 de janeiro de 2025"
          },
          %{
            "orderId" => "ORD-LINKED-1",
            "title" => "Linked Order",
            "priceStr" => "120,00",
            "dateStr" => "10 de janeiro de 2025"
          }
        ])

      assert {:ok, %{imported: 2}} =
               MercadoLivre.import_orders(user, initial_fixture, reference_date: ~D[2025-02-01])

      [ledger_account] = Repo.all(Ownership.scope(Account, user))

      # Create a card transaction to link ORD-LINKED-1
      card_account =
        CashLens.AccountsFixtures.account_fixture(%{
          user: user,
          name: "Cartão",
          bank: "Banco",
          is_credit_card: true,
          is_order_ledger: false
        })

      card_line =
        CashLens.TransactionsFixtures.transaction_fixture(%{
          user: user,
          account_id: card_account.id,
          amount: Decimal.new("-120.00"),
          date: ~D[2025-01-10],
          description: "MERCADOLIVRE COMPRA"
        })

      linked_order =
        Repo.one!(
          from t in Ownership.scope(Transaction, user),
            where: t.account_id == ^ledger_account.id and t.external_id == "ORD-LINKED-1"
        )

      unlinked_order =
        Repo.one!(
          from t in Ownership.scope(Transaction, user),
            where: t.account_id == ^ledger_account.id and t.external_id == "ORD-UNLINKED-1"
        )

      assert {:ok, _} = MercadoLivre.link_orders(user, card_line.id, [linked_order.id])

      # 2. Re-import with clean: true and a new fixture
      new_fixture =
        write_fixture!([
          %{
            "orderId" => "ORD-NEW-1",
            "title" => "New Order",
            "priceStr" => "80,00",
            "dateStr" => "15 de janeiro de 2025"
          }
        ])

      assert {:ok, %{cleaned: 1, imported: 1, existing: 0, skipped: 0}} =
               MercadoLivre.import_orders(user, new_fixture,
                 clean: true,
                 reference_date: ~D[2025-02-01]
               )

      # ORD-UNLINKED-1 was removed
      assert is_nil(Repo.get(Transaction, unlinked_order.id))

      # ORD-LINKED-1 was preserved with parent_transaction_id intact
      reloaded_linked = Repo.get!(Transaction, linked_order.id)
      assert reloaded_linked.parent_transaction_id == card_line.id

      # ORD-NEW-1 was imported
      assert Repo.exists?(
               from t in Ownership.scope(Transaction, user),
                 where: t.external_id == "ORD-NEW-1"
             )
    end

    test "imports individual items from pack fixture", %{user: user} do
      # Pack fixture containing distinct items (including 1.588,90 and 65,94)
      pack_fixture =
        write_fixture!([
          %{
            "orderId" => "2000007149045711-1",
            "title" => "Nobreak Ragtech Laser 1400VA",
            "priceStr" => "1.588,90",
            "dateStr" => "6 de fevereiro de 2025",
            "url" => "https://myaccount.mercadolivre.com.br/my_purchases/2000007149045711/status"
          },
          %{
            "orderId" => "2000007149045711-2",
            "title" => "Cabo Adaptador Força",
            "priceStr" => "65,94",
            "dateStr" => "6 de fevereiro de 2025",
            "url" => "https://myaccount.mercadolivre.com.br/my_purchases/2000007149045711/status"
          }
        ])

      assert {:ok, %{cleaned: 0, imported: 2, existing: 0, skipped: 0}} =
               MercadoLivre.import_orders(user, pack_fixture,
                 clean: true,
                 reference_date: ~D[2025-03-01]
               )

      txs =
        Transaction
        |> Ownership.scope(user)
        |> order_by([t], asc: t.external_id)
        |> Repo.all()

      assert [tx1, tx2] = txs

      assert tx1.external_id == "2000007149045711-1"
      assert tx1.description == "Nobreak Ragtech Laser 1400VA (#2000007149045711-1)"
      assert Decimal.equal?(tx1.amount, Decimal.new("-1588.90"))
      assert tx1.date == ~D[2025-02-06]

      assert tx2.external_id == "2000007149045711-2"
      assert tx2.description == "Cabo Adaptador Força (#2000007149045711-2)"
      assert Decimal.equal?(tx2.amount, Decimal.new("-65.94"))
      assert tx2.date == ~D[2025-02-06]
    end
  end
end
