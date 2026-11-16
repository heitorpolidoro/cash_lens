defmodule CashLens.Transactions.PendingImportRow do
  @moduledoc """
  An imported row parked because a stored transaction of the same account has
  the same date and amount (CL-65). It is not a transaction yet: the user
  decides whether it is the same as the stored row (`:replace`, the import's
  data replaces it) or another one (`:keep_separate`, a separate charge). See
  `CashLens.Transactions.resolve_pending_row/3`.

  `matched_transaction_id` is nilified when the matched transaction is deleted;
  a row with no match is treated as a separate charge.
  """
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "pending_import_rows" do
    belongs_to :user, CashLens.Users.User
    belongs_to :account, CashLens.Accounts.Account
    belongs_to :matched_transaction, CashLens.Transactions.Transaction
    belongs_to :category, CashLens.Categories.Category
    field :statement_id, :binary_id
    field :date, :date
    field :time, :time
    field :description, :string
    field :amount, :decimal
    field :fingerprint, :string
    field :dedup_key, :string
    field :source, :string
    field :source_file, :string

    timestamps(type: :utc_datetime)
  end
end
