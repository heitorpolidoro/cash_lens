defmodule CashLens.TransactionItemsTest do
  use CashLens.DataCase, async: true

  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Categories
  alias CashLens.Transactions
  alias CashLens.Transactions.Items
  alias CashLens.Transactions.TransactionItem

  setup do
    user = Repo.get!(CashLens.Users.User, Repo.current_user_id())
    tx = transaction_fixture(%{user: user, amount: "-300.00", description: "MERCADOLIVRE"})
    category = category_fixture(%{user: user, name: "Eletrônicos"})
    %{user: user, tx: tx, category: category}
  end

  describe "CRUD and ordering" do
    test "creates, lists in insertion order, gets, updates and deletes items", ctx do
      %{user: user, tx: tx, category: category} = ctx

      assert Items.list_items(user, tx) == []

      assert {:ok, item1} =
               Items.create_item(user, tx, %{
                 description: "  Fone Bluetooth  ",
                 amount: "-180.00",
                 category_id: category.id
               })

      assert item1.description == "Fone Bluetooth"
      assert Decimal.eq?(item1.amount, Decimal.new("-180.00"))
      assert item1.category_id == category.id
      assert item1.user_id == user.id
      assert item1.transaction_id == tx.id
      assert is_integer(item1.seq)

      assert {:ok, item2} =
               Items.create_item(user, tx, %{
                 description: "Shampoo",
                 amount: "-60.00"
               })

      assert {:ok, item3} =
               Items.create_item(user, tx, %{
                 description: "Cabo USB-C",
                 amount: "-60.00",
                 category_id: category.id
               })

      assert Enum.map(Items.list_items(user, tx), & &1.id) == [item1.id, item2.id, item3.id]
      assert item1.seq < item2.seq and item2.seq < item3.seq

      assert Items.get_item(user, item2.id).id == item2.id
      assert Items.get_item(user, Ecto.UUID.generate()) == nil
      assert Items.get_item(user, "not-a-uuid") == nil

      assert {:ok, updated} =
               Items.update_item(user, item2, %{
                 description: "Shampoo (2 un.)",
                 amount: "-70.00",
                 category_id: category.id
               })

      assert updated.description == "Shampoo (2 un.)"
      assert Decimal.eq?(updated.amount, Decimal.new("-70.00"))
      assert updated.category_id == category.id

      # Updating does not change insertion order.
      assert Enum.map(Items.list_items(user, tx), & &1.id) == [item1.id, item2.id, item3.id]

      assert {:ok, _deleted} = Items.delete_item(user, item2)
      assert Items.get_item(user, item2.id) == nil
      assert Enum.map(Items.list_items(user, tx), & &1.id) == [item1.id, item3.id]
    end

    test "change_item/1 and change_item/2 return a changeset for form building", ctx do
      item = %TransactionItem{user_id: ctx.user.id, transaction_id: ctx.tx.id}
      assert %Ecto.Changeset{} = Items.change_item(item)
      cs = Items.change_item(item, %{description: "Mouse", amount: "-50.00"})
      assert cs.valid?
      assert get_change(cs, :description) == "Mouse"
    end

    test "list_items/2 and create_item/3 handle a malformed transaction id without raising",
         ctx do
      bad_tx = %Transactions.Transaction{id: "not-a-uuid"}
      assert Items.list_items(ctx.user, bad_tx) == []

      assert Items.create_item(ctx.user, bad_tx, %{description: "Item", amount: "-10.00"}) ==
               {:error, :not_found}
    end
  end

  describe "summarize/2" do
    test "returns :empty when there are no items" do
      summary = Items.summarize(Decimal.new("-300.00"), [])
      assert summary.status == :empty
      assert Decimal.eq?(summary.items_total, 0)
      assert Decimal.eq?(summary.remaining, Decimal.new("-300.00"))
    end

    test "returns :partial when remaining is non-zero with the same sign as the transaction" do
      items = [
        %TransactionItem{amount: Decimal.new("-180.00")},
        %TransactionItem{amount: Decimal.new("-60.00")}
      ]

      summary = Items.summarize(Decimal.new("-300.00"), items)
      assert summary.status == :partial
      assert Decimal.eq?(summary.items_total, Decimal.new("-240.00"))
      assert Decimal.eq?(summary.remaining, Decimal.new("-60.00"))

      inc_summary =
        Items.summarize(Decimal.new("150.00"), [%TransactionItem{amount: Decimal.new("100.00")}])

      assert inc_summary.status == :partial
      assert Decimal.eq?(inc_summary.items_total, Decimal.new("100.00"))
      assert Decimal.eq?(inc_summary.remaining, Decimal.new("50.00"))
    end

    test "returns :complete when remaining is zero, including with a discount line and Decimal 0.00" do
      items = [
        %TransactionItem{amount: Decimal.new("-180")}
      ]

      # Scale difference: -180.00 vs -180 gives Decimal("0.00"), compared via Decimal.eq?/2.
      summary = Items.summarize(Decimal.new("-180.00"), items)
      assert summary.status == :complete
      assert summary.remaining == Decimal.new("0.00")
      assert Decimal.eq?(summary.remaining, 0)

      with_discount = [
        %TransactionItem{amount: Decimal.new("-350.00")},
        %TransactionItem{amount: Decimal.new("50.00")}
      ]

      discount_summary = Items.summarize(Decimal.new("-300.00"), with_discount)
      assert discount_summary.status == :complete
      assert Decimal.eq?(discount_summary.items_total, Decimal.new("-300.00"))
      assert Decimal.eq?(discount_summary.remaining, 0)
    end

    test "returns :over when remaining has the opposite sign or transaction amount is zero" do
      over_expense = [
        %TransactionItem{amount: Decimal.new("-180.00")},
        %TransactionItem{amount: Decimal.new("-140.00")}
      ]

      summary = Items.summarize(Decimal.new("-300.00"), over_expense)
      assert summary.status == :over
      assert Decimal.eq?(summary.items_total, Decimal.new("-320.00"))
      assert Decimal.eq?(summary.remaining, Decimal.new("20.00"))

      over_income = [%TransactionItem{amount: Decimal.new("200.00")}]
      inc_summary = Items.summarize(Decimal.new("150.00"), over_income)
      assert inc_summary.status == :over
      assert Decimal.eq?(inc_summary.remaining, Decimal.new("-50.00"))

      zero_tx =
        Items.summarize(Decimal.new("0.00"), [%TransactionItem{amount: Decimal.new("-10.00")}])

      assert zero_tx.status == :over
      assert Decimal.eq?(zero_tx.remaining, Decimal.new("10.00"))
    end
  end

  describe "catalog constraints and cascading deletes" do
    test "catalog defines NOT NULL columns, transaction_id ON DELETE CASCADE and category_id nullable ON DELETE SET NULL" do
      %{rows: col_rows} =
        Repo.query!("""
        SELECT column_name, is_nullable
        FROM information_schema.columns
        WHERE table_schema = 'public' AND table_name = 'transaction_items'
          AND column_name IN ('user_id', 'transaction_id', 'description', 'amount', 'category_id', 'seq')
        ORDER BY column_name
        """)

      assert col_rows == [
               ["amount", "NO"],
               ["category_id", "YES"],
               ["description", "NO"],
               ["seq", "NO"],
               ["transaction_id", "NO"],
               ["user_id", "NO"]
             ]

      %{rows: fk_rows} =
        Repo.query!("""
        SELECT a.attname, c.confrelid::regclass::text, c.confdeltype::text
        FROM pg_constraint c
        JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
        WHERE c.contype = 'f' AND c.conrelid = 'transaction_items'::regclass
        ORDER BY a.attname
        """)

      # "c" = CASCADE, "n" = SET NULL, "r" = RESTRICT
      assert fk_rows == [
               ["category_id", "categories", "n"],
               ["transaction_id", "transactions", "c"],
               ["user_id", "users", "r"]
             ]
    end

    test "delete_transaction/2 deletes the transaction's items", ctx do
      item = transaction_item_fixture(%{user: ctx.user, transaction: ctx.tx})
      assert Items.get_item(ctx.user, item.id)

      assert {:ok, _} = Transactions.delete_transaction(ctx.user, ctx.tx)
      assert Items.get_item(ctx.user, item.id) == nil
      assert Repo.aggregate(TransactionItem, :count) == 0
    end

    test "delete_all_transactions/1 deletes every item of the user's transactions", ctx do
      tx2 = transaction_fixture(%{user: ctx.user, amount: "-50.00", description: "PADARIA"})
      _item1 = transaction_item_fixture(%{user: ctx.user, transaction: ctx.tx})
      _item2 = transaction_item_fixture(%{user: ctx.user, transaction: tx2})
      assert Repo.aggregate(TransactionItem, :count) == 2

      Transactions.delete_all_transactions(ctx.user)
      assert Repo.aggregate(TransactionItem, :count) == 0
    end

    test "deleting a category keeps the item and clears its category_id", ctx do
      item =
        transaction_item_fixture(%{
          user: ctx.user,
          transaction: ctx.tx,
          category_id: ctx.category.id
        })

      assert item.category_id == ctx.category.id
      assert {:ok, _} = Categories.delete_category(ctx.user, ctx.category)

      reloaded = Items.get_item(ctx.user, item.id)
      assert reloaded
      assert reloaded.category_id == nil
    end
  end
end
