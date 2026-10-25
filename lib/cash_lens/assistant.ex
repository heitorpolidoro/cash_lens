defmodule CashLens.Assistant do
  @moduledoc """
  The financial assistant: conversations, their messages, and `ask/4`, which
  turns one question into a saved, answered exchange.

  Every function takes the `%CashLens.Users.User{}` it acts for first, reads
  through `Ownership.scope/2` and sets `user_id` on what it creates. Another
  user's conversation is never visible: reads return nothing for it and writes
  to it are rejected.
  """

  import Ecto.Query

  require Logger

  alias CashLens.Assistant.Client
  alias CashLens.Assistant.Conversation
  alias CashLens.Assistant.ConversationLoop
  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Prompt
  alias CashLens.Assistant.ScreenContext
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

  @typedoc """
  Every reason `ask/4` can fail with: the client's reasons, passed through
  unchanged, plus the loop's own.
  """
  @type ask_error ::
          :disabled
          | :no_credits
          | :rate_limited
          | :unavailable
          | :auth
          | :timeout
          | :invalid_request
          | :unexpected
          | :max_iterations
          | :not_found
          | :empty_message
          | :storage_failed
          | :nothing_to_retry

  @doc "Starts a new, untitled conversation for `user`."
  def start_conversation(%User{} = user), do: create_conversation(user, %{})

  @doc """
  Asks the assistant `text` in one of the user's conversations and returns the
  final assistant message, already saved, or `{:error, t:ask_error/0}`. Never
  raises toward the caller.

  `screen_context` (a string or a map describing what the user is looking at)
  is saved with the question as a second `<tela_atual>` text block; `nil`, a
  blank string and `%{}` add none. Nothing is saved when the conversation is not
  the user's, the text is blank or the client is disabled. Otherwise every
  message is saved as it happens (see `CashLens.Assistant.ConversationLoop`),
  so an error mid-loop keeps what was already saved.

  An exception raised while answering is rescued and returned as
  `{:error, :unexpected}`, logged and reported to Sentry with only the
  conversation id and the exception module (never its message). No other
  reason is reported from here: `:storage_failed` is reported by the loop and
  the client reports its own unexpected failures.
  """
  @spec ask(struct(), struct(), String.t(), String.t() | map() | nil) ::
          {:ok, struct()} | {:error, ask_error()}
  def ask(%User{} = user, %Conversation{} = conversation, text, screen_context \\ nil) do
    Repo.with_user(user.id, fn ->
      with {:ok, conversation} <- get_conversation(user, conversation.id),
           :ok <- check_text(text),
           :ok <- check_enabled() do
        content = Prompt.user_content(text, screen_context)
        ConversationLoop.run(user, conversation, content)
      end
    end)
  rescue
    exception -> report_exception(conversation.id, exception)
  end

  # Only the conversation id and the exception module leave this process: the
  # message may hold amounts or message content. No `crash_reason` metadata, so
  # Sentry.LoggerHandler does not send a second event.
  defp report_exception(conversation_id, exception) do
    module = inspect(exception.__struct__)

    Logger.error("assistant conversation #{conversation_id} raised #{module}")

    Sentry.capture_message("Assistant ask raised #{module}",
      extra: %{conversation_id: conversation_id, exception: module}
    )

    {:error, :unexpected}
  end

  @doc """
  Re-runs the loop of one of the user's conversations on its saved history,
  without saving another user message. Used after an error left the history
  ending on a user turn (the question, or tool results).

  Returns what `ask/4` returns; `{:error, :nothing_to_retry}`, with no request
  sent, when the last message is not a `"user"` message.
  """
  @spec retry(struct(), struct()) :: {:ok, struct()} | {:error, ask_error()}
  def retry(%User{} = user, %Conversation{} = conversation) do
    Repo.with_user(user.id, fn ->
      with {:ok, conversation} <- get_conversation(user, conversation.id),
           :ok <- check_retryable(user, conversation),
           :ok <- check_enabled() do
        ConversationLoop.resume(user, conversation)
      end
    end)
  end

  @max_location_bytes 2048

  @doc """
  What the user is looking at, given the screen's path and decoded query
  params: the text summary of that screen built by
  `CashLens.Assistant.ScreenContext.screen_context/3`, the `screen_context`
  argument of `ask/4`. `nil` for a path that is not absolute or longer than
  #{@max_location_bytes} bytes.
  """
  @spec screen_context(struct(), String.t() | nil, map()) :: String.t() | nil
  def screen_context(%User{} = user, "/" <> _ = path, params)
      when byte_size(path) <= @max_location_bytes and is_map(params),
      do: ScreenContext.screen_context(user, path, params)

  def screen_context(%User{}, _path, _params), do: nil

  @doc "Whether `message` was cut off by the `max_tokens` limit."
  def incomplete?(%Message{stop_reason: stop_reason}), do: stop_reason == "max_tokens"

  defp check_retryable(user, conversation) do
    case List.last(list_messages(user, conversation)) do
      %Message{role: "user"} -> :ok
      _ -> {:error, :nothing_to_retry}
    end
  end

  defp check_text(text) when is_binary(text) do
    if String.trim(text) == "", do: {:error, :empty_message}, else: :ok
  end

  defp check_text(_text), do: {:error, :empty_message}

  defp check_enabled do
    if Client.enabled?(), do: :ok, else: {:error, :disabled}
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
