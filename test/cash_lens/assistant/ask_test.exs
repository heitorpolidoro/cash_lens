defmodule CashLens.Assistant.AskTest do
  # Not async: tests override `config :cash_lens, CashLens.Assistant` with
  # Application.put_env, which is global.
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.UsersFixtures
  import ExUnit.CaptureLog
  import Mox
  import Sentry.Test

  alias CashLens.Assistant
  alias CashLens.Assistant.ClientMock
  alias CashLens.Assistant.Message
  alias CashLens.Assistant.Tools

  @notice "(Resposta incompleta: o limite de tamanho foi atingido. Peça para eu continuar.)"
  @prompt_path "docs/tasks/assistant-system-prompt.md"

  setup :verify_on_exit!

  setup %{current_user_id: user_id} do
    previous = Application.get_env(:cash_lens, Assistant)
    on_exit(fn -> Application.put_env(:cash_lens, Assistant, previous) end)

    stub(ClientMock, :enabled?, fn -> true end)

    user = Repo.get!(CashLens.Users.User, user_id)
    {:ok, conversation} = Assistant.start_conversation(user)
    %{user: user, conversation: conversation}
  end

  defp put_config(overrides) do
    current = Application.get_env(:cash_lens, Assistant, [])
    Application.put_env(:cash_lens, Assistant, Keyword.merge(current, overrides))
  end

  # Expects one create_message call: sends the received params to the test
  # process and answers with `reply`.
  defp expect_reply(reply) do
    test_pid = self()

    expect(ClientMock, :create_message, fn params, opts ->
      send(test_pid, {:request, params, opts})
      reply
    end)
  end

  defp text_block(text), do: %{"type" => "text", "text" => text}

  defp final(text, stop_reason \\ "end_turn") do
    {:ok, %{"role" => "assistant", "content" => [text_block(text)], "stop_reason" => stop_reason}}
  end

  defp tool_use(id, name, input) do
    {:ok,
     %{
       "role" => "assistant",
       "content" => [
         text_block("Vou olhar."),
         %{"type" => "tool_use", "id" => id, "name" => name, "input" => input}
       ],
       "stop_reason" => "tool_use"
     }}
  end

  defp next_request do
    assert_received {:request, params, opts}
    {params, opts}
  end

  test "start_conversation and ask return the final assistant message", %{user: user} do
    assert {:ok, conversation} = Assistant.start_conversation(user)
    assert conversation.user_id == user.id

    expect_reply(final("Você gastou R$ 10,00."))

    assert {:ok, %Message{role: "assistant"} = message} =
             Assistant.ask(user, conversation, "Quanto gastei?")

    assert message.content == [text_block("Você gastou R$ 10,00.")]
    assert message.stop_reason == "end_turn"
    refute Assistant.incomplete?(message)

    {params, opts} = next_request()
    assert opts == []

    assert params["messages"] == [
             %{"role" => "user", "content" => [text_block("Quanto gastei?")]}
           ]

    assert params["max_tokens"] == 4096
    refute Map.has_key?(params, "model")

    assert [
             %Message{role: "user", content: [%{"text" => "Quanto gastei?"}]},
             %Message{role: "assistant", id: id}
           ] = Assistant.list_messages(user, conversation)

    assert id == message.id
  end

  test "screen_context is sent as a tela_atual block and nil adds none", %{
    user: user,
    conversation: conversation
  } do
    cases = [
      {"Rota: /month/2026/2", "<tela_atual>\nRota: /month/2026/2\n</tela_atual>"},
      {%{"rota" => "/month", "mes" => 2},
       "<tela_atual>\n" <>
         Jason.encode!(%{"rota" => "/month", "mes" => 2}, pretty: true) <> "\n</tela_atual>"}
    ]

    for {context, expected} <- cases do
      {:ok, conversation} = Assistant.start_conversation(user)
      expect_reply(final("ok"))
      assert {:ok, _} = Assistant.ask(user, conversation, "Por quê?", context)

      {params, _} = next_request()

      assert [%{"role" => "user", "content" => [first, second]}] = params["messages"]
      assert first == text_block("Por quê?")
      assert second == text_block(expected)

      # Persisted with the message, so later turns keep the context.
      assert [%Message{content: [^first, ^second]}, _] =
               Assistant.list_messages(user, conversation)
    end

    for context <- [nil, "", "   ", %{}] do
      {:ok, conversation} = Assistant.start_conversation(user)
      expect_reply(final("ok"))
      assert {:ok, _} = Assistant.ask(user, conversation, "Por quê?", context)

      {params, _} = next_request()
      assert [%{"content" => [only]}] = params["messages"]
      assert only == text_block("Por quê?")
    end

    # The 3-arity form defaults screen_context to nil.
    expect_reply(final("ok"))
    assert {:ok, _} = Assistant.ask(user, conversation, "Oi")
    {params, _} = next_request()
    assert [%{"content" => [_]}] = params["messages"]
  end

  test "system prompt and tools are sent with cache_control", %{
    user: user,
    conversation: conversation
  } do
    expect_reply(final("ok"))
    assert {:ok, _} = Assistant.ask(user, conversation, "Oi")
    {params, _} = next_request()

    ephemeral = %{"type" => "ephemeral"}

    assert [system] = params["system"]
    assert system["type"] == "text"
    assert system["text"] == File.read!(@prompt_path)
    assert system["cache_control"] == ephemeral

    tools = params["tools"]
    assert Enum.map(tools, & &1["name"]) == Enum.map(Tools.definitions(), & &1["name"])
    {init, [last]} = Enum.split(tools, -1)
    assert last["cache_control"] == ephemeral
    assert Map.delete(last, "cache_control") == List.last(Tools.definitions())
    refute Enum.any?(init, &Map.has_key?(&1, "cache_control"))
    assert init == Enum.drop(Tools.definitions(), -1)
  end

  test "tool_use runs the tool and sends tool_result until the final answer", %{
    user: user,
    conversation: conversation
  } do
    account_fixture(%{user: user, name: "Conta Teste"})

    expect_reply(tool_use("toolu_1", "list_accounts", %{}))
    expect_reply(final("Você tem uma conta."))

    assert {:ok, %Message{role: "assistant", stop_reason: "end_turn"} = message} =
             Assistant.ask(user, conversation, "Quais contas eu tenho?")

    assert message.content == [text_block("Você tem uma conta.")]

    {first, _} = next_request()
    assert [%{"role" => "user"}] = first["messages"]

    {second, _} = next_request()
    assert [_user, %{"role" => "assistant"} = assistant, last] = second["messages"]
    assert [_, %{"type" => "tool_use", "id" => "toolu_1"}] = assistant["content"]
    assert %{"role" => "user", "content" => [result]} = last
    assert result["type"] == "tool_result"
    assert result["tool_use_id"] == "toolu_1"
    refute Map.has_key?(result, "is_error")

    assert %{"accounts" => [%{"name" => "Conta Teste"}]} = Jason.decode!(result["content"])

    assert [
             %Message{role: "user"},
             %Message{role: "assistant", stop_reason: "tool_use"},
             %Message{role: "user", content: [^result]},
             %Message{role: "assistant", stop_reason: "end_turn"}
           ] = Assistant.list_messages(user, conversation)
  end

  test "invalid tool input is returned to the model as an is_error tool_result", %{
    user: user,
    conversation: conversation
  } do
    expect_reply(tool_use("toolu_bad", "month_breakdown", %{"year" => "x"}))
    expect_reply(final("Não consegui."))

    assert {:ok, _} = Assistant.ask(user, conversation, "E fevereiro?")

    _ = next_request()
    {second, _} = next_request()
    assert %{"role" => "user", "content" => [result]} = List.last(second["messages"])
    assert result["tool_use_id"] == "toolu_bad"
    assert result["is_error"] == true
    assert %{"error" => message} = Jason.decode!(result["content"])
    assert message =~ "missing required field"
  end

  test "stops at max_iterations and returns an error without raising", %{
    user: user,
    conversation: conversation
  } do
    put_config(max_iterations: 2)
    test_pid = self()

    expect(ClientMock, :create_message, 2, fn params, _opts ->
      send(test_pid, {:request, params, []})
      tool_use("toolu_#{length(params["messages"])}", "recurring_items", %{})
    end)

    log =
      capture_log(fn ->
        assert Assistant.ask(user, conversation, "Repete") == {:error, :max_iterations}
      end)

    assert log =~ conversation.id
    assert log =~ "2"

    messages = Assistant.list_messages(user, conversation)
    assert length(messages) == 5

    assert %Message{role: "user", content: [%{"type" => "tool_result", "tool_use_id" => id}]} =
             List.last(messages)

    assert id == "toolu_3"
  end

  test "max_tokens saves an incomplete reply with a notice", %{
    user: user,
    conversation: conversation
  } do
    expect_reply(
      {:ok,
       %{
         "content" => [
           text_block("Começo da resposta"),
           %{"type" => "tool_use", "id" => "toolu_cut", "name" => "list_accounts", "input" => %{}}
         ],
         "stop_reason" => "max_tokens"
       }}
    )

    assert {:ok, %Message{} = message} = Assistant.ask(user, conversation, "Explique tudo")

    assert Assistant.incomplete?(message)
    assert message.stop_reason == "max_tokens"
    assert message.content == [text_block("Começo da resposta"), text_block(@notice)]

    # Only one request: no tool ran and no tool_result was saved.
    assert [%Message{role: "user"}, %Message{id: id}] =
             Assistant.list_messages(user, conversation)

    assert id == message.id
  end

  test "incomplete?/1 is false for any other stop_reason" do
    refute Assistant.incomplete?(%Message{stop_reason: "end_turn"})
    refute Assistant.incomplete?(%Message{stop_reason: nil})
    assert Assistant.incomplete?(%Message{stop_reason: "max_tokens"})
  end

  test "an error mid-loop keeps the messages already saved", %{
    user: user,
    conversation: conversation
  } do
    expect_reply(tool_use("toolu_1", "installments", %{}))
    expect_reply({:error, :unavailable})

    assert Assistant.ask(user, conversation, "Parcelas?") == {:error, :unavailable}

    assert [
             %Message{role: "user"},
             %Message{role: "assistant", stop_reason: "tool_use"},
             %Message{role: "user", content: [%{"type" => "tool_result"}]} = tool_result
           ] = Assistant.list_messages(user, conversation)

    _ = next_request()
    _ = next_request()

    # The next question follows a user turn: both merge into one user message.
    expect_reply(final("Agora sim."))
    assert {:ok, _} = Assistant.ask(user, conversation, "Tenta de novo")

    {params, _} = next_request()
    roles = Enum.map(params["messages"], & &1["role"])
    assert roles == ["user", "assistant", "user"]

    assert List.last(params["messages"])["content"] ==
             tool_result.content ++ [text_block("Tenta de novo")]
  end

  test "client errors are returned as typed errors", %{user: user} do
    for reason <- [:no_credits, :rate_limited, :unavailable, :auth, :timeout, :disabled] do
      {:ok, conversation} = Assistant.start_conversation(user)
      expect_reply({:error, reason})

      assert Assistant.ask(user, conversation, "Oi") == {:error, reason}
      assert [%Message{role: "user"}] = Assistant.list_messages(user, conversation)
    end
  end

  test "disabled assistant saves nothing", %{user: user, conversation: conversation} do
    stub(ClientMock, :enabled?, fn -> false end)
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    assert Assistant.ask(user, conversation, "Oi") == {:error, :disabled}
    assert Assistant.list_messages(user, conversation) == []
  end

  test "another user's conversation returns :not_found", %{user: user} do
    other = user_fixture()

    theirs =
      Repo.with_user(other.id, fn ->
        {:ok, conversation} = Assistant.start_conversation(other)
        conversation
      end)

    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    assert Assistant.ask(user, theirs, "Oi") == {:error, :not_found}

    Repo.with_user(other.id, fn ->
      assert Assistant.list_messages(other, theirs) == []
    end)
  end

  test "blank text returns :empty_message", %{user: user, conversation: conversation} do
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    for text <- ["", "   ", "\n\t", nil] do
      assert Assistant.ask(user, conversation, text) == {:error, :empty_message}
    end

    assert Assistant.list_messages(user, conversation) == []
  end

  test "a failed append returns :storage_failed and logs no content", %{
    user: user,
    conversation: conversation
  } do
    # An empty content list fails Message validation.
    expect_reply({:ok, %{"content" => [], "stop_reason" => "end_turn"}})

    log =
      capture_log(fn ->
        assert Assistant.ask(user, conversation, "Segredo financeiro") ==
                 {:error, :storage_failed}
      end)

    assert log =~ conversation.id
    assert log =~ "content"
    refute log =~ "Segredo"
    assert [%Message{role: "user"}] = Assistant.list_messages(user, conversation)
  end

  test "an exception inside the loop returns :unexpected and reports it without content", %{
    user: user,
    conversation: conversation
  } do
    start_collecting_sentry_reports()
    sentinel = "SENTINEL-saldo-R$-9876"

    expect(ClientMock, :create_message, fn _params, _opts ->
      raise RuntimeError, "boom #{sentinel}"
    end)

    log =
      capture_log(fn ->
        assert Assistant.ask(user, conversation, "Quanto gastei?") == {:error, :unexpected}
      end)

    assert [%Message{role: "user"}] = Assistant.list_messages(user, conversation)

    assert [event] = pop_sentry_reports()
    event_text = inspect(event, limit: :infinity, printable_limit: :infinity)
    assert event_text =~ "RuntimeError"
    assert event_text =~ conversation.id
    refute event_text =~ sentinel
    refute event_text =~ "Quanto gastei"

    assert log =~ conversation.id
    assert log =~ "RuntimeError"
    refute log =~ sentinel
    refute log =~ "Quanto gastei"

    # The pinned user is released: this process is still pinned to its own user.
    assert Repo.current_user_id() == user.id
  end

  test "storage_failed is reported to Sentry", %{user: user, conversation: conversation} do
    start_collecting_sentry_reports()
    expect_reply({:ok, %{"content" => [], "stop_reason" => "end_turn"}})

    capture_log(fn ->
      assert Assistant.ask(user, conversation, "Segredo financeiro") == {:error, :storage_failed}
    end)

    assert [event] = pop_sentry_reports()
    event_text = inspect(event, limit: :infinity, printable_limit: :infinity)
    assert event.extra.conversation_id == conversation.id
    assert event.extra.role == "assistant"
    assert event.extra.errors == ["content"]
    refute event_text =~ "Segredo"
  end

  test "client reasons produce no Sentry event from ask/4", %{user: user} do
    start_collecting_sentry_reports()

    capture_log(fn ->
      for reason <- [:no_credits, :rate_limited, :unavailable, :timeout, :disabled] do
        {:ok, conversation} = Assistant.start_conversation(user)
        expect_reply({:error, reason})
        assert Assistant.ask(user, conversation, "Oi") == {:error, reason}
      end

      # :max_iterations
      put_config(max_iterations: 1)
      {:ok, conversation} = Assistant.start_conversation(user)
      expect_reply(tool_use("toolu_1", "list_accounts", %{}))
      assert Assistant.ask(user, conversation, "Oi") == {:error, :max_iterations}

      # :empty_message
      assert Assistant.ask(user, conversation, "  ") == {:error, :empty_message}

      # :not_found
      other = user_fixture()

      theirs =
        Repo.with_user(other.id, fn ->
          {:ok, theirs} = Assistant.start_conversation(other)
          theirs
        end)

      assert Assistant.ask(user, theirs, "Oi") == {:error, :not_found}

      # :disabled, from enabled?/0
      stub(ClientMock, :enabled?, fn -> false end)
      assert Assistant.ask(user, conversation, "Oi") == {:error, :disabled}
    end)

    assert pop_sentry_reports() == []
  end

  test "other stop reasons end the loop with the assistant message", %{
    user: user,
    conversation: conversation
  } do
    for stop_reason <- ["stop_sequence", "refusal", "something_new"] do
      expect_reply(final("fim", stop_reason))
      assert {:ok, %Message{stop_reason: ^stop_reason}} = Assistant.ask(user, conversation, "Oi")
    end
  end

  test "config sets max_tokens in the request", %{user: user, conversation: conversation} do
    put_config(max_tokens: 1234)
    expect_reply(final("ok"))
    assert {:ok, _} = Assistant.ask(user, conversation, "Oi")
    {params, _} = next_request()
    assert params["max_tokens"] == 1234
  end
end
