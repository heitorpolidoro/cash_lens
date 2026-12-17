defmodule CashLens.ExchangeRates.ExchangeRate do
  @moduledoc """
  The last known exchange rate of one currency for one user: how many BRL one
  unit of `currency` is worth (`rate`), the source's quote date (`quoted_on`) and
  when it was fetched (`fetched_at`). One row per `(user_id, currency)`, replaced
  on every successful fetch (CL-112).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias CashLens.Accounts.Account

  @type t :: %__MODULE__{}

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "exchange_rates" do
    belongs_to :user, CashLens.Users.User
    field :currency, :string
    field :rate, :decimal
    field :quoted_on, :date
    field :fetched_at, :utc_datetime

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(exchange_rate, attrs) do
    exchange_rate
    |> cast(attrs, [:currency, :rate, :quoted_on, :fetched_at])
    |> validate_required([:user_id, :currency, :rate, :quoted_on, :fetched_at])
    |> validate_inclusion(:currency, Account.supported_currencies() -- ["BRL"])
    |> validate_number(:rate, greater_than: 0)
    |> unique_constraint([:user_id, :currency])
  end
end
