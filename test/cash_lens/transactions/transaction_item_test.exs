defmodule CashLens.Transactions.TransactionItemTest do
  use CashLens.DataCase, async: true

  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import CashLens.UsersFixtures

  alias CashLens.Tenancy
  alias CashLens.Transactions.TransactionItem

  setup do
    user = Repo.get!(CashLens.Users.User, Repo.current_user_id())
    tx = transaction_fixture(%{user: user, amount: "-300.00"})
    category = category_fixture(%{user: user, name: "Eletrônicos"})
    %{user: user, tx: tx, category: category}
  end

  defp base_item(%{user: user, tx: tx}) do
    %TransactionItem{user_id: user.id, transaction_id: tx.id}
  end

  describe "changeset/2" do
    test "accepts negative and positive amounts with and without a category", ctx do
      for amount <- ["-180.00", "180.00", Decimal.new("-0.01"), Decimal.new("50")],
          category_id <- [nil, ctx.category.id] do
        cs =
          TransactionItem.changeset(base_item(ctx), %{
            description: "Fone Bluetooth",
            amount: amount,
            category_id: category_id
          })

        assert cs.valid?,
               "expected valid for #{inspect({amount, category_id})}: #{inspect(cs.errors)}"
      end
    end

    test "trims description and accepts 255 characters", ctx do
      cs =
        TransactionItem.changeset(base_item(ctx), %{
          description: "  Fone Bluetooth  ",
          amount: "-100.00"
        })

      assert cs.valid?
      assert get_change(cs, :description) == "Fone Bluetooth"

      max_desc = String.duplicate("a", 255)

      cs_max =
        TransactionItem.changeset(base_item(ctx), %{
          description: "  #{max_desc}  ",
          amount: "-10.00"
        })

      assert cs_max.valid?
      assert get_change(cs_max, :description) == max_desc
    end

    test "rejects blank, whitespace-only and 256-character descriptions", ctx do
      for blank <- [nil, "", "   ", "\t\n "] do
        cs =
          TransactionItem.changeset(base_item(ctx), %{
            description: blank,
            amount: "-10.00"
          })

        refute cs.valid?
        assert %{description: ["can't be blank"]} = errors_on(cs)
      end

      existing = %{base_item(ctx) | description: "Existing", amount: Decimal.new("-10.00")}
      cs_update = TransactionItem.changeset(existing, %{description: "   "})
      refute cs_update.valid?
      assert %{description: ["can't be blank"]} = errors_on(cs_update)

      too_long = String.duplicate("a", 256)

      cs_long =
        TransactionItem.changeset(base_item(ctx), %{
          description: too_long,
          amount: "-10.00"
        })

      refute cs_long.valid?
      assert %{description: ["should be at most 255 character(s)"]} = errors_on(cs_long)
    end

    test "rejects missing and zero amounts regardless of scale", ctx do
      cs_nil = TransactionItem.changeset(base_item(ctx), %{description: "Item", amount: nil})
      refute cs_nil.valid?
      assert %{amount: ["can't be blank"]} = errors_on(cs_nil)

      for zero <- [
            0,
            "0",
            "0.0",
            "0.00",
            "-0.0",
            Decimal.new("0"),
            Decimal.new("0.00"),
            Decimal.new("-0.0")
          ] do
        cs =
          TransactionItem.changeset(base_item(ctx), %{
            description: "Item",
            amount: zero
          })

        refute cs.valid?, "expected zero #{inspect(zero)} to be rejected"
        assert %{amount: ["must be not equal to 0"]} = errors_on(cs)
      end
    end

    test "ignores user_id and transaction_id in attrs", ctx do
      other_user_id = Ecto.UUID.generate()
      other_tx_id = Ecto.UUID.generate()

      cs =
        TransactionItem.changeset(base_item(ctx), %{
          "description" => "Cabo USB-C",
          "amount" => "-60.00",
          "user_id" => other_user_id,
          "transaction_id" => other_tx_id
        })

      assert cs.valid?
      refute Map.has_key?(cs.changes, :user_id)
      refute Map.has_key?(cs.changes, :transaction_id)
      assert get_field(cs, :user_id) == ctx.user.id
      assert get_field(cs, :transaction_id) == ctx.tx.id
    end

    test "rejects another user's category on category_id", ctx do
      other = user_fixture()
      other_cat = Tenancy.acting_as(other, fn -> category_fixture(%{user: other}) end)

      cs =
        TransactionItem.changeset(base_item(ctx), %{
          description: "Cabo USB-C",
          amount: "-60.00",
          category_id: other_cat.id
        })

      refute cs.valid?
      assert %{category_id: ["does not exist"]} = errors_on(cs)
    end
  end
end
