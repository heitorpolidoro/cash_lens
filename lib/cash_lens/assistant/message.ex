defmodule CashLens.Assistant.Message do
  @moduledoc """
  One message of an assistant conversation.

  `content` is the Anthropic content-block list (text, `tool_use`,
  `tool_result` blocks), stored and returned unchanged. Tool results travel in a
  `"user"` message, so `role` is `"user"` or `"assistant"`. `seq` is assigned by
  the database and only orders messages in insertion order.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(user assistant)

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "assistant_messages" do
    field :role, :string
    field :content, {:array, :map}
    field :stop_reason, :string
    field :seq, :integer, read_after_writes: true

    belongs_to :user, CashLens.Users.User
    belongs_to :conversation, CashLens.Assistant.Conversation

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(message, attrs) do
    message
    |> cast(attrs, [:role, :content, :stop_reason])
    |> validate_required([:conversation_id, :role, :content])
    |> validate_inclusion(:role, @roles)
    |> validate_length(:content, min: 1)
    |> CashLens.Ownership.validate_owned(:conversation_id, CashLens.Assistant.Conversation)
    |> check_constraint(:role, name: :assistant_messages_role_check)
  end
end
