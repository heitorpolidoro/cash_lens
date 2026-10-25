defmodule CashLens.Assistant.Runner do
  @moduledoc """
  Runs `CashLens.Assistant.ask/4` and `retry/2` off the caller's process, so a
  LiveView waiting on the model stays responsive.

  Each run is a child of `CashLens.Assistant.TaskSupervisor`, not linked to the
  caller. It binds the user for row-level security, registers itself in
  `CashLens.Assistant.Registry` under the conversation id (a conversation runs
  at most one request at a time: a second run while one is in flight does
  nothing), and turns any raise, exit or throw into `{:error, :unexpected}`,
  logging only the conversation id and the kind of crash.
  In every case it then broadcasts `{:assistant_reply, conversation_id, result}`
  on `topic/2` and exits. The broadcast is the only way a result leaves the
  task.
  """

  require Logger

  alias CashLens.Assistant
  alias CashLens.Assistant.Conversation
  alias CashLens.Repo
  alias CashLens.Users.User

  @supervisor CashLens.Assistant.TaskSupervisor
  @registry CashLens.Assistant.Registry
  @pubsub CashLens.PubSub

  @doc "Starts `Assistant.ask/4` in the background."
  def ask(%User{} = user, %Conversation{} = conversation, text, screen_context) do
    start(user, conversation, fn -> Assistant.ask(user, conversation, text, screen_context) end)
  end

  @doc "Starts `Assistant.retry/2` in the background."
  def retry(%User{} = user, %Conversation{} = conversation) do
    start(user, conversation, fn -> Assistant.retry(user, conversation) end)
  end

  @doc "Whether a run for `conversation_id` is in flight."
  def running?(conversation_id) do
    Enum.any?(Registry.lookup(@registry, conversation_id), fn {pid, _} ->
      Process.alive?(pid)
    end)
  end

  @doc "The PubSub topic a conversation's results are broadcast on."
  def topic(user_id, conversation_id), do: "assistant:#{user_id}:#{conversation_id}"

  @doc "Subscribes the caller to the results of one of `user`'s conversations."
  def subscribe(%User{id: user_id}, %Conversation{id: id}),
    do: Phoenix.PubSub.subscribe(@pubsub, topic(user_id, id))

  @doc "Undoes `subscribe/2`."
  def unsubscribe(%User{id: user_id}, %Conversation{id: id}),
    do: Phoenix.PubSub.unsubscribe(@pubsub, topic(user_id, id))

  defp start(user, conversation, fun) do
    Task.Supervisor.start_child(@supervisor, fn -> run(user, conversation, fun) end)
  end

  defp run(user, %Conversation{id: id}, fun) do
    case Registry.register(@registry, id, nil) do
      {:ok, _owner} ->
        result = Repo.with_user(user.id, fn -> safely(id, fun) end)
        # Unregistered before the broadcast, so whoever gets the result and
        # asks `running?/1` right away already sees no run.
        Registry.unregister(@registry, id)
        Phoenix.PubSub.broadcast(@pubsub, topic(user.id, id), {:assistant_reply, id, result})

      {:error, {:already_registered, _pid}} ->
        :ok
    end
  end

  # Like `Assistant.ask/4`, only the conversation id and what kind of crash it
  # was are logged: an exception message or exit/throw reason may hold amounts
  # or message content.
  defp safely(id, fun) do
    fun.()
  rescue
    exception -> log_crash(id, "raised #{inspect(exception.__struct__)}")
  catch
    kind, _reason when kind in [:exit, :throw] -> log_crash(id, "crashed with #{kind}")
  end

  defp log_crash(id, what) do
    Logger.error("assistant conversation #{id} #{what}")
    {:error, :unexpected}
  end
end
