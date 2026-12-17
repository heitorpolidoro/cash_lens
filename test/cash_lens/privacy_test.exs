defmodule CashLens.PrivacyTest do
  use CashLens.DataCase, async: true

  import CashLens.UsersFixtures
  alias CashLens.Audit
  alias CashLens.Audit.LoginAttempt
  alias CashLens.Privacy
  alias CashLens.Users
  alias CashLens.Users.User
  alias CashLens.Users.UserToken

  setup do
    user = user_fixture()
    other = user_fixture()
    Audit.record_login_attempt(user, user.email, true, "1.1.1.1")
    Audit.record_login_attempt(other, other.email, true, "2.2.2.2")
    Users.deliver_reset_password_instructions(user, &("http://x/" <> &1))
    Users.deliver_reset_password_instructions(other, &("http://x/" <> &1))
    %{user: user, other: other}
  end

  test "export holds only the user's rows and no secrets", %{user: user, other: other} do
    data = Privacy.export(user)
    json = Jason.encode!(data)

    assert [%{"email" => email}] = data["users"]
    assert email == user.email
    assert length(data["user_tokens"]) == 1
    assert [%{"ip" => "1.1.1.1"}] = data["login_attempts"]
    refute json =~ other.email
    refute json =~ "hashed_password"
    refute json =~ user.hashed_password
    refute json =~ user.session_nonce
    refute json =~ "\"token\""
  end

  test "delete_account/2 with the right password removes every owned row", %{
    user: user,
    other: other
  } do
    assert {:ok, _} = Privacy.delete_account(user, valid_user_password())
    refute Repo.get(User, user.id)
    assert Repo.all(from t in UserToken, where: t.user_id == ^user.id) == []
    assert Repo.all(from a in LoginAttempt, where: a.email == ^user.email) == []
    assert Repo.get(User, other.id)
    assert Repo.aggregate(UserToken, :count) == 1
    assert Repo.aggregate(LoginAttempt, :count) == 1
  end

  test "delete_account/2 with a wrong password changes nothing", %{user: user} do
    assert Privacy.delete_account(user, "wrong") == {:error, :invalid_password}
    assert Repo.get(User, user.id)
    assert Repo.aggregate(UserToken, :count) == 2
  end

  test "registry lists the owned schemas" do
    assert User in Privacy.owned_schemas()
  end

  describe "domain data" do
    setup %{user: user, other: other} do
      CashLens.Ownership.put_user_id(user.id)
      mine = CashLens.CategoriesFixtures.category_fixture(%{name: "Mine cat"})
      account = CashLens.AccountsFixtures.account_fixture()
      {my_conversation, my_message} = conversation_with_message(user, "mine")
      my_item = item_for_user(user, account, mine, "My item")
      CashLens.Ownership.put_user_id(other.id)
      theirs = CashLens.CategoriesFixtures.category_fixture(%{name: "Theirs cat"})
      other_account = CashLens.AccountsFixtures.account_fixture(%{user: other})
      {their_conversation, their_message} = conversation_with_message(other, "theirs")
      their_item = item_for_user(other, other_account, theirs, "Their item")

      %{
        mine: mine,
        theirs: theirs,
        account: account,
        my_conversation: my_conversation,
        my_message: my_message,
        their_conversation: their_conversation,
        their_message: their_message,
        my_item: my_item,
        their_item: their_item
      }
    end

    defp item_for_user(user, account, category, description) do
      Repo.with_user(user.id, fn ->
        tx =
          CashLens.TransactionsFixtures.transaction_fixture(%{
            user: user,
            account_id: account.id,
            amount: "-100.00"
          })

        CashLens.TransactionsFixtures.transaction_item_fixture(%{
          user: user,
          transaction: tx,
          category_id: category.id,
          description: description,
          amount: "-40.00"
        })
      end)
    end

    defp conversation_with_message(user, text) do
      Repo.with_user(user.id, fn ->
        {:ok, conversation} = CashLens.Assistant.create_conversation(user, %{title: text})

        {:ok, message} =
          CashLens.Assistant.append_message(user, conversation, %{
            role: "user",
            content: [%{"type" => "text", "text" => text}]
          })

        {conversation, message}
      end)
    end

    test "export includes the user's assistant conversations and messages only", %{
      user: user,
      my_conversation: my_conversation,
      my_message: my_message,
      their_conversation: their_conversation,
      their_message: their_message
    } do
      data = Privacy.export(user)

      conversation_ids = Enum.map(data["assistant_conversations"], & &1["id"])
      assert my_conversation.id in conversation_ids
      refute their_conversation.id in conversation_ids

      assert [exported] = data["assistant_messages"]
      assert exported["id"] == my_message.id
      refute exported["id"] == their_message.id
      assert exported["content"] == [%{"type" => "text", "text" => "mine"}]
      assert Jason.encode!(data) =~ "mine"
    end

    test "delete_account removes assistant conversations and messages", %{
      user: user,
      other: other,
      their_conversation: their_conversation,
      their_message: their_message
    } do
      assert {:ok, _} = Privacy.delete_account(user, valid_user_password())

      Repo.with_user(user.id, fn ->
        assert Repo.aggregate(CashLens.Assistant.Conversation, :count) == 0
        assert Repo.aggregate(CashLens.Assistant.Message, :count) == 0
      end)

      Repo.with_user(other.id, fn ->
        assert Repo.get(CashLens.Assistant.Conversation, their_conversation.id)
        assert Repo.get(CashLens.Assistant.Message, their_message.id)
      end)
    end

    test "export includes the user's transaction_items only", %{
      user: user,
      my_item: my_item,
      their_item: their_item
    } do
      data = Privacy.export(user)

      assert [exported] = data["transaction_items"]
      assert exported["id"] == my_item.id
      assert exported["description"] == "My item"
      refute exported["id"] == their_item.id
    end

    test "delete_account removes transaction_items and keeps others", %{
      user: user,
      other: other,
      their_item: their_item
    } do
      assert {:ok, _} = Privacy.delete_account(user, valid_user_password())

      Repo.with_user(user.id, fn ->
        assert Repo.aggregate(CashLens.Transactions.TransactionItem, :count) == 0
      end)

      Repo.with_user(other.id, fn ->
        assert Repo.get(CashLens.Transactions.TransactionItem, their_item.id)
      end)
    end

    test "registry includes every domain schema" do
      for schema <- CashLens.Ownership.domain_schemas() do
        assert schema in Privacy.owned_schemas()
      end
    end

    test "exchange rates are owned data: exported and deleted with the account", %{user: user} do
      assert CashLens.ExchangeRates.ExchangeRate in Privacy.owned_schemas()

      Repo.with_user(user.id, fn ->
        {:ok, _} =
          CashLens.ExchangeRates.upsert_rate(user, "USD", %{
            rate: Decimal.new("5.00"),
            quoted_on: ~D[2026-11-27]
          })
      end)

      assert [%{"currency" => "USD"}] = Privacy.export(user)["exchange_rates"]
      assert {:ok, _} = Privacy.delete_account(user, valid_user_password())

      Repo.with_user(user.id, fn ->
        assert Repo.aggregate(CashLens.ExchangeRates.ExchangeRate, :count) == 0
      end)
    end

    test "export holds the user's domain rows only", %{user: user, mine: mine, theirs: theirs} do
      data = Privacy.export(user)
      ids = Enum.map(data["categories"], & &1["id"])
      assert mine.id in ids
      refute theirs.id in ids
      assert length(data["accounts"]) == 1
    end

    test "delete_account removes domain rows and keeps others", %{
      user: user,
      other: other,
      mine: mine,
      theirs: theirs
    } do
      assert {:ok, _} = Privacy.delete_account(user, valid_user_password())

      # Row-level security: look at each owner's rows as that owner.
      Repo.with_user(user.id, fn ->
        refute Repo.get(CashLens.Categories.Category, mine.id)
        assert Repo.aggregate(CashLens.Accounts.Account, :count) == 0
      end)

      Repo.with_user(other.id, fn ->
        assert Repo.get(CashLens.Categories.Category, theirs.id)
      end)
    end
  end
end
