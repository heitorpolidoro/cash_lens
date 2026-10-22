defmodule CashLens.Assistant do
  @moduledoc """
  Persistence of financial-assistant conversations and their messages.

  Every function takes the `%CashLens.Users.User{}` it acts for first, reads
  through `Ownership.scope/2` and sets `user_id` on what it creates. Another
  user's conversation is never visible: reads return nothing for it and writes
  to it are rejected.
  """

  import Ecto.Query

  alias CashLens.Assistant.Conversation
  alias CashLens.Assistant.Message
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Users.User

  @doc "Creates a conversation owned by `user`; a `user_id` in `attrs` is ignored."
  def create_conversation(%User{} = user, attrs \\ %{}) do
    %Conversation{user_id: user.id}
    |> Conversation.changeset(attrs)
    |> Repo.insert()
  end

  @doc "The user's conversations, most recently updated first."
  def list_conversations(%User{} = user) do
    Conversation
    |> Ownership.scope(user)
    |> order_by([c], desc: c.updated_at, desc: c.inserted_at, desc: c.id)
    |> Repo.all()
  end

  @doc """
  One of the user's conversations; `{:error, :not_found}` for another user's
  id, an unknown id or a malformed one.
  """
  def get_conversation(%User{} = user, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %Conversation{} = conversation <-
           Conversation |> Ownership.scope(user) |> Repo.get(id) do
      {:ok, conversation}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Appends a message to one of the user's conversations and bumps the
  conversation's `updated_at`, in one transaction.

  A conversation not owned by `user` yields `{:error, changeset}` with an error
  on `conversation_id`, and nothing is inserted.
  """
  def append_message(%User{} = user, %Conversation{id: conversation_id}, attrs) do
    changeset =
      %Message{user_id: user.id}
      |> Ecto.Changeset.change(conversation_id: conversation_id)
      |> Message.changeset(attrs)

    Repo.transaction(fn ->
      case Repo.insert(changeset) do
        {:ok, message} ->
          touch_conversation(user, conversation_id)
          message

        {:error, changeset} ->
          Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  The messages of `conversation` in insertion order; `[]` when it belongs to
  another user.
  """
  def list_messages(%User{} = user, %Conversation{id: conversation_id}) do
    Message
    |> Ownership.scope(user)
    |> where([m], m.conversation_id == ^conversation_id)
    |> order_by([m], asc: m.seq)
    |> Repo.all()
  end

  defp touch_conversation(user, conversation_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Conversation
    |> Ownership.scope(user)
    |> where([c], c.id == ^conversation_id)
    |> Repo.update_all(set: [updated_at: now])
  end
end
