defmodule Mix.Tasks.CashLens.Assistant.AskTest do
  # Not async, like the other mix task tests: the task pins the operator user
  # for the process it runs in.
  use CashLens.DataCase, async: false

  import ExUnit.CaptureIO
  import Mox

  alias CashLens.Assistant
  alias CashLens.Assistant.ClientMock
  alias CashLens.Assistant.Conversation
  alias CashLens.Tenancy
  alias Mix.Tasks.CashLens.Assistant.Ask

  setup :verify_on_exit!

  setup %{current_user_id: user_id} do
    stub(ClientMock, :enabled?, fn -> true end)
    %{user: Repo.get!(CashLens.Users.User, user_id)}
  end

  defp text_block(text), do: %{"type" => "text", "text" => text}

  defp expect_answer(content) do
    expect(ClientMock, :create_message, fn _params, _opts ->
      {:ok, %{"role" => "assistant", "content" => content, "stop_reason" => "end_turn"}}
    end)
  end

  defp run_task(args) do
    capture_io(fn ->
      ExUnit.CaptureLog.capture_log(fn -> Ask.run(args) end)
    end)
  end

  defp conversations(user), do: Tenancy.acting_as(user, fn -> Repo.all(Conversation) end)

  test "prints the assistant's answer", %{user: user} do
    expect_answer([
      text_block("Primeira parte."),
      %{"type" => "tool_use", "id" => "x", "name" => "ignored", "input" => %{}},
      text_block("Segunda parte.")
    ])

    # A tool_use block in a final reply is not text: only text blocks print.
    output = run_task(["--user", user.email, "Onde", "posso", "economizar?"])

    assert output =~ ~r/Primeira parte\.\s+Segunda parte\./
    refute output =~ "ignored"

    assert [conversation] = conversations(user)

    assert [%{content: [%{"text" => "Onde posso economizar?"}]}, _answer] =
             Tenancy.acting_as(user, fn -> Assistant.list_messages(user, conversation) end)
  end

  test "raises naming the reason when the assistant is disabled", %{user: user} do
    stub(ClientMock, :enabled?, fn -> false end)
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    error = assert_raise Mix.Error, fn -> run_task(["--user", user.email, "Oi"]) end
    assert error.message =~ "disabled"
    assert error.message =~ "ANTHROPIC_API_KEY"
  end

  test "raises naming the reason on a client error", %{user: user} do
    expect(ClientMock, :create_message, fn _, _ -> {:error, :no_credits} end)

    error = assert_raise Mix.Error, fn -> run_task(["--user", user.email, "Oi"]) end
    assert error.message =~ "no_credits"
    refute error.message =~ "ANTHROPIC_API_KEY"
  end

  test "uses the user given by --user" do
    %{a: a, b: b} = cross_tenant()
    expect_answer([text_block("ok")])

    run_task(["--user", b.email, "Oi"])

    assert [%Conversation{user_id: user_id}] = conversations(b)
    assert user_id == b.id
    assert conversations(a) == []
  end

  test "raises the usage without a question", %{user: user} do
    expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)

    for args <- [["--user", user.email], ["--user", user.email, "  ", ""]] do
      error = assert_raise Mix.Error, fn -> run_task(args) end
      assert error.message =~ "mix cash_lens.assistant.ask"
    end

    assert conversations(user) == []
  end
end
