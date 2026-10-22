defmodule CashLens.Assistant.Conversation do
  @moduledoc "One assistant conversation, owned by a user."
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "assistant_conversations" do
    field :title, :string

    belongs_to :user, CashLens.Users.User
    has_many :messages, CashLens.Assistant.Message

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(conversation, attrs) do
    conversation
    |> cast(attrs, [:title])
    |> validate_length(:title, max: 255)
  end
end
