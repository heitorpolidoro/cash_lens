defmodule CashLens.Assistant.ClientTest do
  use ExUnit.Case, async: true

  import Mox

  alias CashLens.Assistant.Client
  alias CashLens.Assistant.ClientMock

  setup :verify_on_exit!

  test "the test config routes the facade to the Mox mock" do
    assert Application.get_env(:cash_lens, :assistant_client) == ClientMock
  end

  test "the base config uses the Anthropic client" do
    base = Config.Reader.read!("config/config.exs", env: :dev)
    assert base[:cash_lens][:assistant_client] == CashLens.Assistant.AnthropicClient
  end

  test "the test config routes Anthropic HTTP to a Req.Test stub" do
    config = Application.fetch_env!(:cash_lens, CashLens.Assistant.AnthropicClient)

    assert config[:req_options][:plug] ==
             {Req.Test, CashLens.Assistant.AnthropicClient}
  end

  test "enabled?/0 dispatches to the configured implementation" do
    expect(ClientMock, :enabled?, fn -> true end)
    assert Client.enabled?()
  end

  test "create_message/2 dispatches params and opts" do
    expect(ClientMock, :create_message, fn %{max_tokens: 1}, [receive_timeout: 5] ->
      {:error, :rate_limited}
    end)

    assert Client.create_message(%{max_tokens: 1}, receive_timeout: 5) ==
             {:error, :rate_limited}
  end

  test "create_message/1 defaults opts to []" do
    expect(ClientMock, :create_message, fn %{}, [] -> {:ok, %{"id" => "m"}} end)
    assert Client.create_message(%{}) == {:ok, %{"id" => "m"}}
  end
end
