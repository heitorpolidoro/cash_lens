defmodule CashLens.AssistantTest do
  use CashLens.DataCase, async: true

  import CashLens.UsersFixtures

  alias CashLens.Assistant
  alias CashLens.Assistant.Conversation
  alias CashLens.Assistant.Message

  setup %{current_user_id: user_id} do
    user = Repo.get!(CashLens.Users.User, user_id)
    other = user_fixture()
    %{user: user, other: other}
  end

  # Creates a conversation owned by `user`, acting as that user.
  defp conversation_for(user, attrs \\ %{}) do
    Repo.with_user(user.id, fn ->
      {:ok, conversation} = Assistant.create_conversation(user, attrs)
      conversation
    end)
  end

  defp text(value), do: [%{"type" => "text", "text" => value}]

  test "create_conversation and list_conversations are scoped to the user", %{
    user: user,
    other: other
  } do
    assert {:ok, %Conversation{} = mine} = Assistant.create_conversation(user, %{title: "Mine"})
    assert mine.user_id == user.id
    assert mine.title == "Mine"

    {:ok, untitled} = Assistant.create_conversation(user)
    assert untitled.title == nil

    theirs = conversation_for(other, %{title: "Theirs"})

    ids = user |> Assistant.list_conversations() |> Enum.map(& &1.id)
    assert Enum.sort(ids) == Enum.sort([mine.id, untitled.id])
    refute theirs.id in ids

    # Even with B's id in user_id, create_conversation keeps the given owner.
    {:ok, forced} = Assistant.create_conversation(user, %{user_id: other.id})
    assert forced.user_id == user.id

    Repo.with_user(other.id, fn ->
      assert [%Conversation{id: id}] = Assistant.list_conversations(other)
      assert id == theirs.id
    end)
  end

  test "list_conversations returns the most recently updated first", %{user: user} do
    {:ok, older} = Assistant.create_conversation(user, %{title: "Older"})
    {:ok, newer} = Assistant.create_conversation(user, %{title: "Newer"})

    Repo.update_all(from(c in Conversation, where: c.id == ^older.id),
      set: [updated_at: ~U[2026-01-01 00:00:00Z]]
    )

    assert [first, second] = Assistant.list_conversations(user)
    assert first.id == newer.id
    assert second.id == older.id
  end

  test "append_message stores content blocks unchanged and list_messages returns them in insertion order",
       %{user: user} do
    {:ok, conversation} = Assistant.create_conversation(user)

    tool_use = [
      %{"type" => "text", "text" => "Let me look."},
      %{
        "type" => "tool_use",
        "id" => "toolu_01",
        "name" => "list_transactions",
        "input" => %{"month" => "2026-10", "limit" => 5, "nested" => %{"a" => [1, 2.5, nil]}}
      }
    ]

    tool_result = [
      %{
        "type" => "tool_result",
        "tool_use_id" => "toolu_01",
        "content" => [%{"type" => "text", "text" => "[]"}],
        "is_error" => false
      }
    ]

    turns = [
      {"user", text("How much did I spend?"), nil},
      {"assistant", tool_use, "tool_use"},
      {"user", tool_result, nil},
      {"assistant", text("Nothing yet."), "end_turn"}
    ]

    for {role, content, stop_reason} <- turns do
      assert {:ok, %Message{}} =
               Assistant.append_message(user, conversation, %{
                 role: role,
                 content: content,
                 stop_reason: stop_reason
               })
    end

    messages = Assistant.list_messages(user, conversation)

    assert Enum.map(messages, &{&1.role, &1.content, &1.stop_reason}) == turns
    assert Enum.all?(messages, &(&1.user_id == user.id))
    assert Enum.all?(messages, &(&1.conversation_id == conversation.id))
    seqs = Enum.map(messages, & &1.seq)
    assert seqs == Enum.sort(seqs)
    assert length(Enum.uniq(seqs)) == 4
  end

  test "append_message bumps the conversation's updated_at", %{user: user} do
    {:ok, conversation} = Assistant.create_conversation(user)
    old = ~U[2026-01-01 00:00:00Z]

    Repo.update_all(from(c in Conversation, where: c.id == ^conversation.id),
      set: [updated_at: old]
    )

    {:ok, _} = Assistant.append_message(user, conversation, %{role: "user", content: text("hi")})

    {:ok, reloaded} = Assistant.get_conversation(user, conversation.id)
    assert DateTime.compare(reloaded.updated_at, old) == :gt
  end

  test "list_messages for another user's conversation returns []", %{user: user, other: other} do
    theirs = conversation_for(other)

    Repo.with_user(other.id, fn ->
      {:ok, _} = Assistant.append_message(other, theirs, %{role: "user", content: text("secret")})
    end)

    assert Assistant.list_messages(user, theirs) == []

    # Also when acting as the owner at the database level: the app filter holds.
    Repo.with_user(other.id, fn ->
      assert Assistant.list_messages(user, theirs) == []
      assert [_] = Assistant.list_messages(other, theirs)
    end)
  end

  test "append_message to another user's conversation is rejected and inserts nothing", %{
    user: user,
    other: other
  } do
    theirs = conversation_for(other)

    assert {:error, %Ecto.Changeset{} = changeset} =
             Assistant.append_message(user, theirs, %{role: "user", content: text("hi")})

    assert %{conversation_id: ["does not exist"]} = errors_on(changeset)

    assert Repo.aggregate(Message, :count) == 0

    Repo.with_user(other.id, fn ->
      assert Repo.aggregate(Message, :count) == 0
      assert Assistant.list_messages(other, theirs) == []
    end)
  end

  test "get_conversation returns :not_found for another user's or a malformed id", %{
    user: user,
    other: other
  } do
    {:ok, mine} = Assistant.create_conversation(user)
    theirs = conversation_for(other)

    assert {:ok, %Conversation{id: id}} = Assistant.get_conversation(user, mine.id)
    assert id == mine.id
    assert Assistant.get_conversation(user, theirs.id) == {:error, :not_found}
    assert Assistant.get_conversation(user, "not-a-uuid") == {:error, :not_found}
    assert Assistant.get_conversation(user, Ecto.UUID.generate()) == {:error, :not_found}
  end

  test "append_message rejects an unknown role and empty content", %{user: user} do
    {:ok, conversation} = Assistant.create_conversation(user)

    assert {:error, changeset} =
             Assistant.append_message(user, conversation, %{role: "system", content: text("x")})

    assert %{role: ["is invalid"]} = errors_on(changeset)

    assert {:error, changeset} =
             Assistant.append_message(user, conversation, %{role: "user", content: []})

    assert %{content: [_]} = errors_on(changeset)

    assert {:error, changeset} = Assistant.append_message(user, conversation, %{role: "user"})
    assert %{content: ["can't be blank"]} = errors_on(changeset)

    assert Assistant.list_messages(user, conversation) == []
  end
end
