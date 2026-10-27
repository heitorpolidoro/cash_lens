defmodule CashLens.Transactions.TransactionItem do
  @moduledoc """
  One informational line item of a transaction (CL-90).

  Each item records a description, a non-zero signed amount (following the
  transaction sign rule: negative is money out, positive is money in) and an
  optional category. `seq` is assigned by the database and orders items in
  insertion order.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "transaction_items" do
    belongs_to :user, CashLens.Users.User
    belongs_to :transaction, CashLens.Transactions.Transaction
    belongs_to :category, CashLens.Categories.Category

    field :description, :string
    field :amount, :decimal
    field :seq, :integer, read_after_writes: true

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(item, attrs \\ %{}) do
    item
    |> cast(attrs, [:description, :amount, :category_id])
    |> trim_description()
    |> validate_required([:description, :amount])
    |> validate_length(:description, max: 255)
    |> validate_number(:amount, not_equal_to: 0)
    |> CashLens.Ownership.validate_owned(:category_id, CashLens.Categories.Category)
    |> foreign_key_constraint(:transaction_id)
    |> foreign_key_constraint(:category_id)
  end

  defp trim_description(changeset) do
    case get_change(changeset, :description) do
      text when is_binary(text) ->
        case String.trim(text) do
          "" -> put_change(changeset, :description, nil)
          trimmed -> put_change(changeset, :description, trimmed)
        end

      _ ->
        changeset
    end
  end
end
