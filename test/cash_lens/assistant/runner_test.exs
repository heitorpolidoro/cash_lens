defmodule CashLens.Assistant.RunnerTest do
  # Not async: the task runs in a process of its own, so the client mock is
  # global and the sandbox shared.
  use CashLens.DataCase, async: false

  import ExUnit.CaptureLog
  import Mox

  alias CashLens.Assistant
  alias CashLens.Assistant.ClientMock
  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Runner

  setup :set_mox_global
  setup :verify_on_exit!

  setup %{current_user_id: user_id} do
    stub(ClientMock, :enabled?, fn -> true end)

    user = Repo.get!(CashLens.Users.User, user_id)
    {:ok, conversation} = Assistant.start_conversation(user)
    :ok = Runner.subscribe(user, conversation)
    %{user: user, conversation: conversation}
  end

  defp final(text) do
    {:ok,
     %{
       "role" => "assistant",
       "content" => [%{"type" => "text", "text" => text}],
       "stop_reason" => "end_turn"
     }}
  end

  test "ask broadcasts the saved reply on the conversation topic", %{
    user: user,
    conversation: conversation
  } do
    expect(ClientMock, :create_message, fn params, _ ->
      [%{"content" => [_, context]}] = params["messages"]
      assert context["text"] =~ "/months"
      final("Olá!")
    end)

    {:ok, _pid} = Runner.ask(user, conversation, "Oi", %{"path" => "/months"})

    id = conversation.id
    assert_receive {:assistant_reply, ^id, {:ok, %Message{role: "assistant"}}}, 2000
    assert Registry.lookup(CashLens.Assistant.Registry, id) == []
    refute Runner.running?(id)
  end

  test "retry broadcasts the result of retry/2", %{user: user, conversation: conversation} do
    {:ok, _pid} = Runner.retry(user, conversation)

    id = conversation.id
    assert_receive {:assistant_reply, ^id, {:error, :nothing_to_retry}}, 2000
  end

  test "an error tuple is broadcast as is", %{user: user, conversation: conversation} do
    expect(ClientMock, :create_message, fn _, _ -> {:error, :no_credits} end)

    {:ok, _pid} = Runner.ask(user, conversation, "Oi", nil)

    id = conversation.id
    assert_receive {:assistant_reply, ^id, {:error, :no_credits}}, 2000
  end

  test "running? is true while the request is in flight", %{
    user: user,
    conversation: conversation
  } do
    test_pid = self()

    expect(ClientMock, :create_message, fn _, _ ->
      send(test_pid, {:in_flight, self()})

      receive do
        :go -> final("ok")
      end
    end)

    {:ok, pid} = Runner.ask(user, conversation, "Oi", nil)
    assert_receive {:in_flight, ^pid}, 2000

    assert Runner.running?(conversation.id)
    refute Runner.running?(Ecto.UUID.generate())

    send(pid, :go)
    id = conversation.id
    assert_receive {:assistant_reply, ^id, {:ok, _}}, 2000
    refute Runner.running?(id)
  end

  test "a raise, exit or throw becomes :unexpected and is logged without its details", %{
    user: user,
    conversation: conversation
  } do
    # The history ends on a user turn, so retry/2 (which, unlike ask/4, does
    # not rescue) reaches the client and the crash reaches the runner.
    expect(ClientMock, :create_message, fn _, _ -> {:error, :unavailable} end)
    {:error, :unavailable} = Assistant.ask(user, conversation, "Oi")

    crashes = [
      {fn -> raise RuntimeError, "boom R$ 1.234,56" end, "RuntimeError"},
      {fn -> exit({:kaput, "boom R$ 1.234,56"}) end, "exit"},
      {fn -> throw({:oops, "boom R$ 1.234,56"}) end, "throw"}
    ]

    for {crash, label} <- crashes do
      expect(ClientMock, :create_message, fn _, _ -> crash.() end)

      log =
        capture_log(fn ->
          {:ok, _pid} = Runner.retry(user, conversation)
          id = conversation.id
          assert_receive {:assistant_reply, ^id, {:error, :unexpected}}, 2000
        end)

      assert log =~ "assistant"
      assert log =~ conversation.id
      assert log =~ label
      refute log =~ "boom"
      refute log =~ "1.234,56"
      assert Registry.lookup(CashLens.Assistant.Registry, conversation.id) == []
    end
  end

  test "a second run for a conversation already running is skipped", %{
    user: user,
    conversation: conversation
  } do
    test_pid = self()

    expect(ClientMock, :create_message, 1, fn _, _ ->
      send(test_pid, {:in_flight, self()})

      receive do
        :go -> final("ok")
      end
    end)

    {:ok, pid} = Runner.ask(user, conversation, "Oi", nil)
    assert_receive {:in_flight, ^pid}, 2000

    {:ok, second} = Runner.ask(user, conversation, "De novo", nil)
    ref = Process.monitor(second)
    # It may be gone before the monitor is set (:noproc).
    assert_receive {:DOWN, ^ref, :process, ^second, reason}, 2000
    assert reason in [:normal, :noproc]

    send(pid, :go)
    id = conversation.id
    assert_receive {:assistant_reply, ^id, {:ok, _}}, 2000
    refute_received {:assistant_reply, ^id, _}

    assert [%Message{role: "user"}, %Message{role: "assistant"}] =
             Assistant.list_messages(user, conversation)
  end
end
