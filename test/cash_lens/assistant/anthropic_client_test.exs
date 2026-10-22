defmodule CashLens.Assistant.AnthropicClientTest do
  # Not async: Sentry.Test collection, the app config and the process
  # environment (runtime-config test) are global.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Sentry.Test

  alias CashLens.Assistant.AnthropicClient

  @fake_key "sk-ant-test-fake"
  @config_key AnthropicClient

  setup do
    previous = Application.get_env(:cash_lens, @config_key)

    put_config(api_key: @fake_key, sleep: record_sleep_fun())

    on_exit(fn -> Application.put_env(:cash_lens, @config_key, previous) end)
    :ok
  end

  defp put_config(overrides) do
    current = Application.get_env(:cash_lens, @config_key, [])
    Application.put_env(:cash_lens, @config_key, Keyword.merge(current, overrides))
  end

  defp record_sleep_fun do
    test_pid = self()
    fn ms -> send(test_pid, {:slept, ms}) end
  end

  defp sleeps do
    collect_sleeps([])
  end

  defp collect_sleeps(acc) do
    receive do
      {:slept, ms} -> collect_sleeps([ms | acc])
    after
      0 -> Enum.reverse(acc)
    end
  end

  # Stubs the endpoint with a plug that answers from `responses` in order
  # (the last one repeats) and counts the calls in an Agent.
  defp stub_responses(responses) do
    {:ok, agent} = Agent.start_link(fn -> 0 end)

    Req.Test.stub(AnthropicClient, fn conn ->
      n = Agent.get_and_update(agent, fn n -> {n, n + 1} end)
      respond = Enum.at(responses, n) || List.last(responses)
      respond.(conn)
    end)

    fn -> Agent.get(agent, & &1) end
  end

  defp error(status, type, message, headers \\ []) do
    fn conn ->
      conn =
        Enum.reduce([{"request-id", "req_test_123"} | headers], conn, fn {k, v}, c ->
          Plug.Conn.put_resp_header(c, k, v)
        end)

      conn
      |> Plug.Conn.put_status(status)
      |> Req.Test.json(%{
        "type" => "error",
        "error" => %{"type" => type, "message" => message}
      })
    end
  end

  defp ok_response(conn) do
    Req.Test.json(conn, %{
      "id" => "msg_1",
      "type" => "message",
      "stop_reason" => "end_turn",
      "content" => [%{"type" => "text", "text" => "Olá"}]
    })
  end

  @params %{
    max_tokens: 64,
    messages: [%{role: "user", content: "hello"}]
  }

  test "returns {:error, :disabled} without a request when no key is configured" do
    calls = stub_responses([&ok_response/1])

    for key <- [nil, "", "   "] do
      put_config(api_key: key)
      refute AnthropicClient.enabled?()
      assert AnthropicClient.create_message(@params, []) == {:error, :disabled}
    end

    assert calls.() == 0
  end

  test "enabled?/0 is true with a key" do
    assert AnthropicClient.enabled?()
  end

  describe "runtime config" do
    @vars ["ANTHROPIC_API_KEY", "ANTHROPIC_MODEL"]

    defp read_runtime(env, vars) do
      originals = Map.new(@vars, &{&1, System.get_env(&1)})

      try do
        Enum.each(@vars, fn var ->
          case Map.get(vars, var) do
            nil -> System.delete_env(var)
            value -> System.put_env(var, value)
          end
        end)

        "config/runtime.exs"
        |> Config.Reader.read!(env: env)
        |> Keyword.get(:cash_lens, [])
        |> Keyword.get(AnthropicClient, [])
      after
        Enum.each(originals, fn
          {k, nil} -> System.delete_env(k)
          {k, v} -> System.put_env(k, v)
        end)
      end
    end

    test "runtime config reads the key and defaults the model" do
      for env <- [:dev, :test] do
        with_key = read_runtime(env, %{"ANTHROPIC_API_KEY" => "sk-ant-real"})
        assert with_key[:api_key] == "sk-ant-real"
        assert with_key[:model] == "claude-opus-5-5"

        for blank <- [nil, "", "  "] do
          without = read_runtime(env, %{"ANTHROPIC_API_KEY" => blank})
          refute Keyword.has_key?(without, :api_key)
          assert without[:model] == "claude-opus-5-5"
        end

        custom = read_runtime(env, %{"ANTHROPIC_MODEL" => "claude-other"})
        assert custom[:model] == "claude-other"
      end
    end

    test "the base config defaults the key to nil and the model to claude-opus-5-5" do
      base = Config.Reader.read!("config/config.exs", env: :dev)[:cash_lens][AnthropicClient]
      assert Keyword.fetch!(base, :api_key) == nil
      assert base[:model] == "claude-opus-5-5"
    end

    test "requests go to api.anthropic.com unless configured otherwise" do
      test_pid = self()
      config = Application.get_env(:cash_lens, @config_key)
      Application.put_env(:cash_lens, @config_key, Keyword.delete(config, :base_url))

      Req.Test.stub(AnthropicClient, fn conn ->
        send(test_pid, {:host, conn.host, conn.scheme})
        ok_response(conn)
      end)

      assert {:ok, _} = AnthropicClient.create_message(@params, [])
      assert_received {:host, "api.anthropic.com", :https}
    end
  end

  test "200 returns the decoded body and sends model, key and version headers" do
    test_pid = self()

    Req.Test.stub(AnthropicClient, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:request, conn, Jason.decode!(body)})
      ok_response(conn)
    end)

    params =
      Map.put(@params, :system, [
        %{type: "text", text: "sys", cache_control: %{type: "ephemeral"}}
      ])

    assert {:ok, %{"id" => "msg_1", "stop_reason" => "end_turn"}} =
             AnthropicClient.create_message(params, [])

    assert_received {:request, conn, body}
    assert conn.method == "POST"
    assert conn.request_path == "/v1/messages"
    assert Plug.Conn.get_req_header(conn, "x-api-key") == [@fake_key]
    assert Plug.Conn.get_req_header(conn, "anthropic-version") == ["2023-06-01"]
    assert body["model"] == "claude-opus-5-5"
    assert body["max_tokens"] == 64
    assert body["messages"] == [%{"role" => "user", "content" => "hello"}]
    assert [%{"cache_control" => %{"type" => "ephemeral"}}] = body["system"]
  end

  test "a caller-supplied model is kept" do
    test_pid = self()

    Req.Test.stub(AnthropicClient, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test_pid, {:body, Jason.decode!(body)})
      ok_response(conn)
    end)

    assert {:ok, _} = AnthropicClient.create_message(Map.put(@params, :model, "claude-x"), [])
    assert_received {:body, %{"model" => "claude-x"}}

    assert {:ok, _} =
             AnthropicClient.create_message(%{"model" => "claude-y", "max_tokens" => 1}, [])

    assert_received {:body, %{"model" => "claude-y"}}
  end

  test "insufficient credit balance returns :no_credits without retry" do
    cases = [
      error(
        400,
        "invalid_request_error",
        "Your Credit Balance is too low to access the Anthropic API."
      ),
      error(402, "payment_required", "Payment required"),
      error(400, "billing_error", "Billing issue"),
      error(403, "billing_error", "Billing issue")
    ]

    for respond <- cases do
      calls = stub_responses([respond])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :no_credits}
      end)

      assert calls.() == 1
    end

    assert sleeps() == []
  end

  describe "429" do
    test "429 waits retry-after and returns :rate_limited after the retry limit" do
      put_config(max_rate_limit_retries: 3)

      calls =
        stub_responses([
          error(429, "rate_limit_error", "slow down", [{"retry-after", "2"}]),
          error(429, "rate_limit_error", "slow down", [{"retry-after", "5"}]),
          error(429, "rate_limit_error", "slow down", [{"retry-after", "1"}]),
          error(429, "rate_limit_error", "slow down", [{"retry-after", "1"}])
        ])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :rate_limited}
      end)

      assert calls.() == 4
      assert sleeps() == [2000, 5000, 1000]
    end

    test "a later 200 within the limit returns {:ok, _}" do
      calls =
        stub_responses([
          error(429, "rate_limit_error", "slow down", [{"retry-after", "3"}]),
          &ok_response/1
        ])

      assert {:ok, %{"id" => "msg_1"}} = AnthropicClient.create_message(@params, [])
      assert calls.() == 2
      assert sleeps() == [3000]
    end

    test "without retry-after it backs off exponentially" do
      put_config(max_rate_limit_retries: 2, backoff_base_ms: 100)
      calls = stub_responses([error(429, "rate_limit_error", "slow down")])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :rate_limited}
      end)

      assert calls.() == 3
      assert sleeps() == [100, 200]
    end

    test "a retry-after above the cap gives up after one call" do
      put_config(retry_after_cap_ms: 30_000)

      calls =
        stub_responses([error(429, "rate_limit_error", "slow down", [{"retry-after", "31"}])])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :rate_limited}
      end)

      assert calls.() == 1
      assert sleeps() == []
    end
  end

  test "529 and 5xx back off exponentially then return :unavailable" do
    put_config(max_unavailable_retries: 2, backoff_base_ms: 1000)

    for respond <- [
          error(529, "overloaded_error", "Overloaded"),
          error(500, "api_error", "boom"),
          error(503, "api_error", "boom")
        ] do
      calls = stub_responses([respond])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :unavailable}
      end)

      assert calls.() == 3
      assert sleeps() == [1000, 2000]
    end
  end

  test "401 and 403 return :auth" do
    for {status, type} <- [{401, "authentication_error"}, {403, "permission_error"}] do
      calls = stub_responses([error(status, type, "nope")])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :auth}
      end)

      assert calls.() == 1
    end
  end

  test "transport errors return :timeout" do
    for reason <- [:timeout, :econnrefused] do
      calls = stub_responses([&Req.Test.transport_error(&1, reason)])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :timeout}
      end)

      assert calls.() == 1
    end
  end

  test "other 400s return :invalid_request" do
    calls = stub_responses([error(400, "invalid_request_error", "messages: field required")])

    capture_log(fn ->
      assert AnthropicClient.create_message(@params, []) == {:error, :invalid_request}
    end)

    assert calls.() == 1
  end

  test "other 4xx and undecodable bodies return :unexpected" do
    responses = [
      error(404, "not_found_error", "nope"),
      error(413, "request_too_large", "big"),
      fn conn -> Plug.Conn.send_resp(conn, 200, "not json") end,
      fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(200, "{broken")
      end
    ]

    for respond <- responses do
      calls = stub_responses([respond])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, :unexpected}
      end)

      assert calls.() == 1
    end
  end

  test "failure logs carry type and request-id but no key or content" do
    marker = "SECRET-FINANCIAL-MARKER-42"

    params = %{
      max_tokens: 10,
      system: "system #{marker}",
      messages: [%{role: "user", content: "my balance #{marker}"}]
    }

    stub_responses([
      error(401, "authentication_error", "invalid x-api-key #{marker}")
    ])

    log =
      capture_log([level: :warning], fn ->
        assert AnthropicClient.create_message(params, []) == {:error, :auth}
      end)

    assert log =~ "[warning]"
    assert log =~ "auth"
    assert log =~ "authentication_error"
    assert log =~ "req_test_123"
    assert log =~ "401"
    refute log =~ @fake_key
    refute log =~ marker
    refute log =~ "invalid x-api-key"
  end

  test "only unexpected failures reach Sentry" do
    # Other tests in this module report the same events; Sentry would drop
    # these as duplicates within its dedup window.
    dedup = Sentry.Config.dedup_events?()
    Sentry.put_config(:dedup_events, false)
    on_exit(fn -> Sentry.put_config(:dedup_events, dedup) end)

    start_collecting_sentry_reports()

    reasons = [
      {error(401, "authentication_error", "nope"), :auth},
      {error(404, "not_found_error", "nope"), :unexpected},
      {error(400, "invalid_request_error", "bad"), :invalid_request},
      {error(402, "billing_error", "pay"), :no_credits},
      {error(429, "rate_limit_error", "slow", [{"retry-after", "1"}]), :rate_limited},
      {error(529, "overloaded_error", "busy"), :unavailable},
      {&Req.Test.transport_error(&1, :timeout), :timeout}
    ]

    for {respond, reason} <- reasons do
      stub_responses([respond])

      capture_log(fn ->
        assert AnthropicClient.create_message(@params, []) == {:error, reason}
      end)
    end

    put_config(api_key: nil)
    assert AnthropicClient.create_message(@params, []) == {:error, :disabled}

    reports = pop_sentry_reports()
    assert length(reports) == 3

    reported = Enum.map(reports, & &1.extra.reason) |> Enum.sort()
    assert reported == Enum.sort(["auth", "unexpected", "invalid_request"])

    for event <- reports do
      assert event.extra.request_id == "req_test_123"
      assert is_integer(event.extra.status)
      assert is_binary(event.extra.error_type)
      refute inspect(event) =~ @fake_key
      refute inspect(event) =~ "hello"
    end
  end
end
