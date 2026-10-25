defmodule CashLens.Assistant.EndToEndTest do
  # `ask/4` over the real `AnthropicClient`, with HTTP served by the Req.Test
  # stub that config/test.exs routes the client to, and the real tools over
  # fixture data.
  #
  # Not async: the app config (`:assistant_client` and the client config) and
  # Sentry.Test collection are global.
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures
  import ExUnit.CaptureLog
  import Sentry.Test

  alias CashLens.Assistant
  alias CashLens.Assistant.AnthropicClient
  alias CashLens.Assistant.Message

  @fake_key "sk-ant-test-e2e-fake"
  @prompt_path "docs/tasks/assistant-system-prompt.md"

  setup %{current_user_id: user_id} do
    previous_client = Application.get_env(:cash_lens, :assistant_client)
    previous_config = Application.get_env(:cash_lens, AnthropicClient)

    on_exit(fn ->
      Application.put_env(:cash_lens, :assistant_client, previous_client)
      Application.put_env(:cash_lens, AnthropicClient, previous_config)
    end)

    Application.put_env(:cash_lens, :assistant_client, AnthropicClient)

    # No :model, so the client's own default applies even when the shell
    # exports ANTHROPIC_MODEL (config/runtime.exs writes :model everywhere).
    config =
      (previous_config || [])
      |> Keyword.delete(:model)
      |> Keyword.merge(api_key: @fake_key, sleep: fn _ms -> :ok end)

    Application.put_env(:cash_lens, AnthropicClient, config)

    user = Repo.get!(CashLens.Users.User, user_id)
    {:ok, conversation} = Assistant.start_conversation(user)
    %{user: user, conversation: conversation}
  end

  # Serves `responses` in order (the last one repeats) and sends each request's
  # headers and decoded JSON body to the test process. Returns a function giving
  # the number of requests served.
  defp stub_responses(responses) do
    test_pid = self()
    {:ok, agent} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(AnthropicClient, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:http_request, Map.new(conn.req_headers), Jason.decode!(raw)})

      n = Agent.get_and_update(agent, fn n -> {n, n + 1} end)
      respond = Enum.at(responses, n) || List.last(responses)
      respond.(conn)
    end)

    fn -> Agent.get(agent, & &1) end
  end

  defp requests, do: collect_requests([])

  defp collect_requests(acc) do
    receive do
      {:http_request, headers, body} -> collect_requests([{headers, body} | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp tool_use_response(conn) do
    Req.Test.json(conn, %{
      "id" => "msg_tool",
      "type" => "message",
      "role" => "assistant",
      "stop_reason" => "tool_use",
      "content" => [
        %{"type" => "text", "text" => "Vou olhar suas contas."},
        %{"type" => "tool_use", "id" => "toolu_e2e", "name" => "list_accounts", "input" => %{}}
      ]
    })
  end

  defp end_turn_response(conn) do
    Req.Test.json(conn, %{
      "id" => "msg_final",
      "type" => "message",
      "role" => "assistant",
      "stop_reason" => "end_turn",
      "content" => [%{"type" => "text", "text" => "Você tem a Conta E2E."}]
    })
  end

  defp error_response(status, type, message) do
    fn conn ->
      conn
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(%{"type" => "error", "error" => %{"type" => type, "message" => message}})
    end
  end

  test "ask/4 runs a tool round trip over the Anthropic client", %{
    user: user,
    conversation: conversation
  } do
    account_fixture(%{user: user, name: "Conta E2E"})
    calls = stub_responses([&tool_use_response/1, &end_turn_response/1])

    assert {:ok, %Message{role: "assistant", stop_reason: "end_turn"} = message} =
             Assistant.ask(user, conversation, "Quais contas eu tenho?")

    assert message.content == [%{"type" => "text", "text" => "Você tem a Conta E2E."}]
    assert calls.() == 2

    assert [_first, {_headers, second}] = requests()
    assert %{"role" => "user", "content" => [result]} = List.last(second["messages"])
    assert result["type"] == "tool_result"
    assert result["tool_use_id"] == "toolu_e2e"
    assert %{"accounts" => [%{"name" => "Conta E2E"}]} = Jason.decode!(result["content"])

    assert [
             %Message{role: "user"},
             %Message{role: "assistant", stop_reason: "tool_use"},
             %Message{role: "user", content: [%{"type" => "tool_result"}]},
             %Message{role: "assistant", stop_reason: "end_turn"}
           ] = Assistant.list_messages(user, conversation)
  end

  test "the wire request carries the headers, model and cache_control", %{
    user: user,
    conversation: conversation
  } do
    stub_responses([&end_turn_response/1])

    assert {:ok, _} = Assistant.ask(user, conversation, "Oi")
    assert [{headers, body}] = requests()

    assert headers["x-api-key"] == @fake_key
    assert headers["anthropic-version"] == "2023-06-01"
    assert body["model"] == "claude-opus-5-5"

    ephemeral = %{"type" => "ephemeral"}

    assert [system] = body["system"]
    assert system["type"] == "text"
    assert system["text"] == File.read!(@prompt_path)
    assert system["cache_control"] == ephemeral

    {init, [last]} = Enum.split(body["tools"], -1)
    assert last["cache_control"] == ephemeral
    refute Enum.any?(init, &Map.has_key?(&1, "cache_control"))
  end

  test "an insufficient-credit 400 through ask/4 returns :no_credits once and reports nothing",
       %{user: user, conversation: conversation} do
    start_collecting_sentry_reports()

    calls =
      stub_responses([
        error_response(
          400,
          "invalid_request_error",
          "Your credit balance is too low to access the Anthropic API."
        )
      ])

    capture_log(fn ->
      assert Assistant.ask(user, conversation, "Oi") == {:error, :no_credits}
    end)

    assert calls.() == 1
    assert [%Message{role: "user"}] = Assistant.list_messages(user, conversation)
    assert pop_sentry_reports() == []
  end

  test "a 529 mid-loop through ask/4 returns :unavailable and keeps the saved messages", %{
    user: user,
    conversation: conversation
  } do
    retries = Application.get_env(:cash_lens, AnthropicClient)[:max_unavailable_retries]
    assert is_integer(retries)

    calls =
      stub_responses([
        &tool_use_response/1,
        error_response(529, "overloaded_error", "Overloaded")
      ])

    capture_log(fn ->
      assert Assistant.ask(user, conversation, "Quais contas?") == {:error, :unavailable}
    end)

    assert calls.() == 2 + retries

    assert [
             %Message{role: "user"},
             %Message{role: "assistant", stop_reason: "tool_use"},
             %Message{role: "user", content: [%{"type" => "tool_result"}]}
           ] = Assistant.list_messages(user, conversation)

    stub_responses([&end_turn_response/1])
    assert {:ok, %Message{role: "assistant"}} = Assistant.ask(user, conversation, "De novo")
  end
end
