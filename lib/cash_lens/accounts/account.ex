defmodule CashLens.Accounts.Account do
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  @supported_currencies ~w(BRL USD EUR)

  @doc "Currency codes an account may hold."
  def supported_currencies, do: @supported_currencies

  schema "accounts" do
    belongs_to :user, CashLens.Users.User
    field :name, :string
    field :bank, :string
    field :balance, :decimal, default: 0
    field :currency, :string, default: "BRL"
    field :color, :string
    field :icon, :string
    field :accepts_import, :boolean, default: true
    field :parser_type, :string
    field :is_closed, :boolean, default: false
    field :is_credit_card, :boolean, default: false
    field :is_order_ledger, :boolean, default: false
    # A label, not an exclusion: an investment account's balance counts
    # everywhere a bank account's does.
    field :is_investment, :boolean, default: false
    # Where the account sits in the lists. Null means never placed, and sorts
    # behind everything the user has arranged.
    field :position, :integer
    field :closing_day, :integer
    field :due_day, :integer
    # Display-only grouping (CL-66): a linked account is listed under its main
    # account, one level deep. `group_name` is read from the main account only.
    belongs_to :linked_to_account, __MODULE__
    field :group_name, :string

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(account, attrs) do
    account
    |> cast(attrs, [
      :name,
      :bank,
      :balance,
      :currency,
      :color,
      :icon,
      :accepts_import,
      :parser_type,
      :is_closed,
      :is_credit_card,
      :is_order_ledger,
      :is_investment,
      :position,
      :closing_day,
      :due_day,
      :linked_to_account_id,
      :group_name
    ])
    |> validate_required([:name, :bank, :balance, :currency, :accepts_import, :is_closed])
    |> validate_inclusion(:currency, @supported_currencies)
    |> validate_inclusion(:closing_day, 1..31)
    |> validate_inclusion(:due_day, 1..31)
    |> validate_link()
  end

  defp validate_link(changeset) do
    link_id = get_field(changeset, :linked_to_account_id)

    cond do
      is_nil(link_id) ->
        changeset

      get_field(changeset, :is_credit_card) ->
        add_error(changeset, :linked_to_account_id, "um cartão de crédito não pode ser vinculado")

      link_id == get_field(changeset, :id) ->
        add_error(changeset, :linked_to_account_id, "não pode ser a própria conta")

      true ->
        validate_link_target(changeset, link_id)
    end
  end

  defp validate_link_target(changeset, link_id) do
    target = CashLens.Repo.get(__MODULE__, link_id)

    cond do
      is_nil(target) or target.user_id != get_field(changeset, :user_id) ->
        add_error(changeset, :linked_to_account_id, "conta inválida")

      target.is_credit_card ->
        add_error(changeset, :linked_to_account_id, "um cartão de crédito não pode ser vinculado")

      not is_nil(target.linked_to_account_id) ->
        add_error(changeset, :linked_to_account_id, "essa conta já está vinculada a outra")

      has_members?(get_field(changeset, :id), get_field(changeset, :user_id)) ->
        add_error(changeset, :linked_to_account_id, "outras contas já estão vinculadas a esta")

      true ->
        changeset
    end
  end

  @doc false
  def has_members?(nil, _user_id), do: false

  def has_members?(id, user_id) do
    import Ecto.Query, only: [from: 2]

    CashLens.Repo.exists?(
      from a in __MODULE__, where: a.linked_to_account_id == ^id and a.user_id == ^user_id
    )
  end
end
