defmodule CashLens.MercadoLivre.RejectedRefundOrderPair do
  @moduledoc """
  A refund/order pair the user said is not a match, so
  `CashLens.MercadoLivre.Refunds.suggestions/2` never offers it again.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CashLens.Transactions.Transaction

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "rejected_refund_order_pairs" do
    belongs_to :user, CashLens.Users.User
    belongs_to :refund, Transaction
    belongs_to :order, Transaction

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(pair, attrs) do
    pair
    |> cast(attrs, [:refund_id, :order_id])
    |> validate_required([:refund_id, :order_id])
    |> CashLens.Ownership.validate_owned(:refund_id, Transaction)
    |> CashLens.Ownership.validate_owned(:order_id, Transaction)
    |> unique_constraint([:refund_id, :order_id],
      name: :rejected_refund_order_pairs_refund_id_order_id_index
    )
  end
end
