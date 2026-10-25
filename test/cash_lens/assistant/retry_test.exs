defmodule CashLens.Assistant.RetryTest do
  use CashLens.DataCase, async: true

  import CashLens.UsersFixtures
  import Mox

  alias CashLens.Assistant
  alias CashLens.Assistant.ClientMock
  alias CashLens.Assistant.Message

  setup :verify_on_exit!

  setup %{current_user_id: user_id} do
    stub(ClientMock, :enabled?, fn -> true end)

    user = Repo.get!(CashLens.Users.User, user_id)
    {:ok, conversation} = Assistant.start_conversation(user)
    %{user: user, conversation: conversation}
  end

  defp text_block(text), do: %{"type" => "text", "text" => text}

  defp final(text) do
    {:ok, %{"role" => "assistant", "content" => [text_block(text)], "stop_reason" => "end_turn"}}
  end

  describe "retry/2" do
    test "re-runs the saved history without saving another user message", %{
      user: user,
      conversation: conversation
    } do
      expect(ClientMock, :create_message, fn _, _ -> {:error, :unavailable} end)
      assert {:error, :unavailable} = Assistant.ask(user, conversation, "Oi", "Rota: /")

      test_pid = self()

      expect(ClientMock, :create_message, fn params, _ ->
        send(test_pid, {:request, params})
        final("Olá!")
      end)

      assert {:ok, %Message{role: "assistant"}} = Assistant.retry(user, conversation)

      assert_received {:request, params}

      # The request is the saved history unchanged: one user turn with its
      # original <tela_atual> block.
      assert [%{"role" => "user", "content" => [first, second]}] = params["messages"]
      assert first == text_block("Oi")
      assert second["text"] =~ "<tela_atual>"

      assert [%Message{role: "user"}, %Message{role: "assistant"}] =
               Assistant.list_messages(user, conversation)
    end

    test "a conversation ending in an assistant message has nothing to retry", %{
      user: user,
      conversation: conversation
    } do
      expect(ClientMock, :create_message, fn _, _ -> final("Olá!") end)
      assert {:ok, _} = Assistant.ask(user, conversation, "Oi")

      expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
      assert Assistant.retry(user, conversation) == {:error, :nothing_to_retry}
    end

    test "an empty conversation has nothing to retry", %{user: user, conversation: conversation} do
      expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
      assert Assistant.retry(user, conversation) == {:error, :nothing_to_retry}
    end

    test "a disabled client sends nothing", %{user: user, conversation: conversation} do
      {:ok, _} =
        Assistant.append_message(user, conversation, %{role: "user", content: [text_block("Oi")]})

      stub(ClientMock, :enabled?, fn -> false end)
      expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
      assert Assistant.retry(user, conversation) == {:error, :disabled}
    end

    test "another user's conversation returns :not_found", %{user: user} do
      other = user_fixture()

      theirs =
        Repo.with_user(other.id, fn ->
          {:ok, conversation} = Assistant.start_conversation(other)

          {:ok, _} =
            Assistant.append_message(other, conversation, %{
              role: "user",
              content: [text_block("Oi")]
            })

          conversation
        end)

      expect(ClientMock, :create_message, 0, fn _, _ -> flunk("no request") end)
      assert Assistant.retry(user, theirs) == {:error, :not_found}
    end
  end

  describe "screen_context/3" do
    # The summary itself is covered by CashLens.Assistant.ScreenContextTest.
    test "returns the text summary of the screen, without echoing the params", %{user: user} do
      summary = Assistant.screen_context(user, "/months/2026/9", %{"compare" => "1"})

      assert String.starts_with?(summary, "Tela: Fechamento do Mês (/months/2026/9)\n")
      refute summary =~ "compare"
    end

    test "a path that is not absolute or is too long yields nil", %{user: user} do
      assert Assistant.screen_context(user, "months/2026/9", %{}) == nil
      assert Assistant.screen_context(user, "https://evil.example/", %{}) == nil
      assert Assistant.screen_context(user, "/" <> String.duplicate("a", 2048), %{}) == nil
      assert Assistant.screen_context(user, nil, %{}) == nil
    end
  end
end
