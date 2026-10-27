defmodule CashLens.TransactionItemsTenancyTest do
  @moduledoc """
  User B never reads, creates, updates or deletes user A's transaction items,
  and cannot attach user A's category to an item.

  Calls made for B run with the process pinned to A on purpose: row-level
  security would then let A's rows through, so what keeps them out of B's
  results is only the application-level `Ownership.scope/2` filter.
  """
  use CashLens.DataCase, async: false

  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Tenancy
  alias CashLens.Transactions.Items
  alias CashLens.Transactions.TransactionItem

  setup do
    %{a: a, b: b} = cross_tenant()

    Tenancy.acting_as(a, fn ->
      cat_a = category_fixture(%{user: a, name: "A Eletrônicos"})
      tx_a = transaction_fixture(%{user: a, amount: "-300.00", description: "A ML"})

      item_a =
        transaction_item_fixture(%{
          user: a,
          transaction: tx_a,
          description: "A Fone",
          amount: "-180.00",
          category_id: cat_a.id
        })

      %{a: a, b: b, cat_a: cat_a, tx_a: tx_a, item_a: item_a}
    end)
  end

  defp as_a(ctx, fun), do: Tenancy.acting_as(ctx.a, fun)

  defp snapshot(ctx) do
    as_a(ctx, fn -> Repo.all(from i in TransactionItem, order_by: i.seq) end)
  end

  describe "user B cannot read user A's items" do
    test "list_items and get_item return empty / nil for B even when pinned to A", ctx do
      %{a: a, b: b, tx_a: tx_a, item_a: item_a} = ctx

      as_a(ctx, fn ->
        assert Items.list_items(b, tx_a) == []
        assert Items.get_item(b, item_a.id) == nil

        assert [only] = Items.list_items(a, tx_a)
        assert only.id == item_a.id
        assert Items.get_item(a, item_a.id).id == item_a.id
      end)
    end
  end

  describe "user B cannot create, update or delete user A's items" do
    test "create_item, update_item and delete_item on A's transaction or item return {:error, :not_found}",
         ctx do
      %{b: b, tx_a: tx_a, item_a: item_a} = ctx
      before = snapshot(ctx)

      as_a(ctx, fn ->
        assert {:error, :not_found} =
                 Items.create_item(b, tx_a, %{description: "Forged", amount: "-50.00"})

        assert {:error, :not_found} =
                 Items.update_item(b, item_a, %{description: "Hijacked", amount: "-10.00"})

        assert {:error, :not_found} = Items.delete_item(b, item_a)
      end)

      assert snapshot(ctx) == before
    end
  end

  describe "foreign keys across users" do
    test "B cannot give an item A's category on create or update", ctx do
      %{b: b, cat_a: cat_a} = ctx

      {tx_b, item_b} =
        Tenancy.acting_as(b, fn ->
          tx = transaction_fixture(%{user: b, amount: "-100.00"})
          item = transaction_item_fixture(%{user: b, transaction: tx, amount: "-40.00"})
          {tx, item}
        end)

      Tenancy.acting_as(b, fn ->
        assert {:error, cs_create} =
                 Items.create_item(b, tx_b, %{
                   description: "With A cat",
                   amount: "-20.00",
                   category_id: cat_a.id
                 })

        assert %{category_id: ["does not exist"]} = errors_on(cs_create)

        assert {:error, cs_update} =
                 Items.update_item(b, item_b, %{category_id: cat_a.id})

        assert %{category_id: ["does not exist"]} = errors_on(cs_update)
        assert Items.get_item(b, item_b.id).category_id == nil
      end)
    end
  end
end
