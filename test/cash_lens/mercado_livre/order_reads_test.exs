defmodule CashLens.MercadoLivre.OrderReadsTest do
  use CashLens.DataCase, async: true

  alias CashLens.AccountsFixtures
  alias CashLens.CategoriesFixtures
  alias CashLens.MercadoLivre
  alias CashLens.MercadoLivre.OrderMatcher
  alias CashLens.Repo
  alias CashLens.Tenancy
  alias CashLens.Transactions
  alias CashLens.TransactionsFixtures
  alias CashLens.Users.User
  alias CashLens.UsersFixtures

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)
    ledger = ledger_fixture(user)
    card = card_fixture(user)
    %{user: user, ledger: ledger, card: card}
  end

  defp ledger_fixture(user) do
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

  defp card_fixture(user) do
    AccountsFixtures.account_fixture(%{
      user: user,
      name: "Cartão XP",
      bank: "XP",
      is_credit_card: true,
      is_order_ledger: false
    })
  end

  defp order(user, ledger, amount, date) do
    TransactionsFixtures.transaction_fixture(%{
      user: user,
      account_id: ledger.id,
      amount: Decimal.new(amount),
      date: date,
      description: "Pedido ML (##{System.unique_integer([:positive])})",
      source: "file"
    })
  end

  defp line(user, account, amount, description, attrs \\ %{}) do
    TransactionsFixtures.transaction_fixture(
      Map.merge(
        %{
          user: user,
          account_id: account.id,
          amount: Decimal.new(amount),
          date: ~D[2026-09-13],
          description: description,
          source: "file"
        },
        attrs
      )
    )
  end

  defp reload(user, tx), do: Transactions.get_transaction(user, tx.id)

  defp ids(rows), do: Enum.map(rows, & &1.id)

  describe "OrderMatcher.ml_description?/1" do
    test "matches the Mercado Livre pattern without an installment marker" do
      assert OrderMatcher.ml_description?("MERCADOLIVRE*2PRODUTOS")
      assert OrderMatcher.ml_description?("PIX ENVIADO MERCADO PAGO")
      refute OrderMatcher.ml_description?("MERCADOLIVRE*PRODUTO PARC 02/10")
      refute OrderMatcher.ml_description?("SUPERMERCADO DIA")
      refute OrderMatcher.ml_description?(nil)
    end
  end

  describe "paying_line?/2" do
    test "true for an eligible line with a Mercado Livre description", %{user: user, card: card} do
      tx = line(user, card, "-100.00", "MERCADOLIVRE*PRODUTO")
      assert MercadoLivre.paying_line?(user, reload(user, tx))
    end

    test "loads the account when it is not preloaded", %{user: user, card: card} do
      tx = line(user, card, "-100.00", "MERCADOLIVRE*PRODUTO")
      assert MercadoLivre.paying_line?(user, tx)
    end

    test "true for an eligible line that already has a linked order",
         %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-50.00", "COMPRA QUALQUER")
      o = order(user, ledger, "-50.00", ~D[2026-09-12])
      {:ok, _} = MercadoLivre.link_orders(user, tx.id, [o.id])

      assert MercadoLivre.paying_line?(user, reload(user, tx))
    end

    test "false for non-paying transactions", %{user: user, card: card, ledger: ledger} do
      supermarket = line(user, card, "-152.37", "SUPERMERCADO DIA")
      credit = line(user, card, "100.00", "MERCADOLIVRE*ESTORNO")
      installment = line(user, card, "-100.00", "MERCADOLIVRE*PRODUTO PARC 02/10")

      transfer =
        line(user, card, "-100.00", "MERCADO PAGO TRANSF", %{transfer_key: Ecto.UUID.generate()})

      bill_category =
        CategoriesFixtures.category_fixture(%{
          user: user,
          name: "Cartão de Crédito",
          slug: "cartao-de-credito"
        })

      bill = line(user, card, "-100.00", "MERCADO PAGO FATURA", %{category_id: bill_category.id})
      o = order(user, ledger, "-100.00", ~D[2026-09-12])

      for tx <- [supermarket, credit, installment, transfer, bill, o] do
        refute MercadoLivre.paying_line?(user, reload(user, tx)), tx.description
      end
    end
  end

  describe "list_linked_orders/2" do
    test "lists the line's orders by date", %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-300.00", "MERCADOLIVRE*2PRODUTOS")
      o1 = order(user, ledger, "-200.00", ~D[2026-09-12])
      o2 = order(user, ledger, "-100.00", ~D[2026-09-10])
      _other = order(user, ledger, "-100.00", ~D[2026-09-11])
      {:ok, _} = MercadoLivre.link_orders(user, tx.id, [o1.id, o2.id])

      assert ids(MercadoLivre.list_linked_orders(user, tx)) == [o2.id, o1.id]
    end
  end

  describe "list_candidate_orders/2" do
    test "excludes linked orders and applies the 30-day window",
         %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-300.00", "MERCADOLIVRE*2PRODUTOS")
      linked = order(user, ledger, "-300.00", ~D[2026-09-13])
      other_line = line(user, card, "-300.00", "MERCADOLIVRE*OUTRA")
      {:ok, _} = MercadoLivre.link_orders(user, other_line.id, [linked.id])

      inside_before = order(user, ledger, "-10.00", ~D[2026-08-14])
      inside_after = order(user, ledger, "-11.00", ~D[2026-10-13])
      _too_early = order(user, ledger, "-12.00", ~D[2026-08-13])
      _too_late = order(user, ledger, "-13.00", ~D[2026-10-14])

      assert Enum.sort(ids(MercadoLivre.list_candidate_orders(user, tx))) ==
               Enum.sort([inside_before.id, inside_after.id])
    end

    test "sorts exact-remainder orders first, then by distance in days",
         %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-300.00", "MERCADOLIVRE*2PRODUTOS")
      first = order(user, ledger, "-200.00", ~D[2026-09-13])
      far = order(user, ledger, "-20.00", ~D[2026-09-30])
      near = order(user, ledger, "-30.00", ~D[2026-09-14])
      exact_far = order(user, ledger, "-300.00", ~D[2026-10-10])

      assert ids(MercadoLivre.list_candidate_orders(user, tx)) ==
               [exact_far.id, first.id, near.id, far.id]
    end

    test "uses the remainder after linked orders for the exact match",
         %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-300.00", "MERCADOLIVRE*2PRODUTOS")
      a = order(user, ledger, "-200.00", ~D[2026-09-13])
      b = order(user, ledger, "-100.00", ~D[2026-09-13])
      {:ok, _} = MercadoLivre.link_orders(user, tx.id, [a.id, b.id])
      {:ok, _} = MercadoLivre.unlink_order(user, b.id)

      near = order(user, ledger, "-5.00", ~D[2026-09-13])
      exact = order(user, ledger, "-100.00", ~D[2026-10-01])

      # Remainder is -100.00: b (0 days) and exact (18 days) lead, then near.
      assert ids(MercadoLivre.list_candidate_orders(user, tx)) == [b.id, exact.id, near.id]
    end

    test "caps the list at 50 rows", %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-300.00", "MERCADOLIVRE*2PRODUTOS")
      for _ <- 1..51, do: order(user, ledger, "-1.00", ~D[2026-09-13])

      assert length(MercadoLivre.list_candidate_orders(user, tx)) == 50
    end
  end

  describe "tenancy" do
    test "reads ignore another user's rows", %{user: user, card: card, ledger: ledger} do
      tx = line(user, card, "-100.00", "MERCADOLIVRE*PRODUTO")
      mine = order(user, ledger, "-100.00", ~D[2026-09-13])

      other = UsersFixtures.user_fixture()
      other_ledger = ledger_fixture(other)
      _theirs = order(other, other_ledger, "-100.00", ~D[2026-09-13])

      assert ids(MercadoLivre.list_candidate_orders(user, tx)) == [mine.id]

      {:ok, _} = MercadoLivre.link_orders(user, tx.id, [mine.id])
      assert ids(MercadoLivre.list_linked_orders(user, tx)) == [mine.id]

      assert Tenancy.acting_as(other, fn -> MercadoLivre.list_linked_orders(other, tx) end) ==
               []
    end
  end
end
