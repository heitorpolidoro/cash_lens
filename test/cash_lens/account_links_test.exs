defmodule CashLens.AccountLinksTest do
  use CashLens.DataCase, async: false

  import CashLens.AccountsFixtures

  alias CashLens.Accounts
  alias CashLens.Accounts.Account
  alias CashLens.Tenancy

  setup %{current_user_id: user_id} do
    {:ok, user: CashLens.Repo.get!(CashLens.Users.User, user_id)}
  end

  describe "link validation" do
    test "accepts a valid link and persists the group name", %{user: user} do
      main = account_fixture()
      other = account_fixture()

      assert {:ok, linked} =
               Accounts.update_account(user, other, %{linked_to_account_id: main.id})

      assert linked.linked_to_account_id == main.id
      assert {:ok, %{group_name: "BB"}} = Accounts.update_account(user, main, %{group_name: "BB"})
    end

    test "rejects a link to another user's account", %{user: user} do
      %{b: b} = Tenancy.cross_tenant()
      foreign = account_fixture(%{user: b})
      mine = account_fixture()

      assert {:error, cs} =
               Accounts.update_account(user, mine, %{linked_to_account_id: foreign.id})

      assert %{linked_to_account_id: [_]} = errors_on(cs)
    end

    test "rejects a link to itself", %{user: user} do
      mine = account_fixture()
      assert {:error, cs} = Accounts.update_account(user, mine, %{linked_to_account_id: mine.id})
      assert %{linked_to_account_id: ["não pode ser a própria conta"]} = errors_on(cs)
    end

    test "rejects a link to an already-linked account", %{user: user} do
      main = account_fixture()
      member = account_fixture()
      third = account_fixture()
      {:ok, _} = Accounts.update_account(user, member, %{linked_to_account_id: main.id})

      assert {:error, cs} =
               Accounts.update_account(user, third, %{linked_to_account_id: member.id})

      assert %{linked_to_account_id: [_]} = errors_on(cs)
    end

    test "rejects linking an account that already has members", %{user: user} do
      main = account_fixture()
      member = account_fixture()
      other_main = account_fixture()
      {:ok, _} = Accounts.update_account(user, member, %{linked_to_account_id: main.id})

      assert {:error, cs} =
               Accounts.update_account(user, main, %{linked_to_account_id: other_main.id})

      assert %{linked_to_account_id: [_]} = errors_on(cs)
    end

    test "rejects any link involving a credit card", %{user: user} do
      card = account_fixture(%{is_credit_card: true})
      bank = account_fixture()
      other = account_fixture(%{is_credit_card: true})

      assert {:error, _} = Accounts.update_account(user, bank, %{linked_to_account_id: card.id})
      assert {:error, _} = Accounts.update_account(user, other, %{linked_to_account_id: bank.id})
    end

    test "deleting the main unlinks its members", %{user: user} do
      main = account_fixture()
      member = account_fixture()
      {:ok, _} = Accounts.update_account(user, member, %{linked_to_account_id: main.id})
      {:ok, _} = Accounts.delete_account(user, main)

      assert Accounts.get_account!(user, member.id).linked_to_account_id == nil
    end
  end

  describe "link_candidates/2" do
    test "lists unlinked, non-card accounts other than the account", %{user: user} do
      a = account_fixture()
      b = account_fixture()
      c = account_fixture()
      _card = account_fixture(%{is_credit_card: true})
      {:ok, _} = Accounts.update_account(user, c, %{linked_to_account_id: b.id})

      assert Accounts.link_candidates(user, a) |> Enum.map(& &1.id) == [b.id]
      assert Accounts.link_candidates(user, b) == []
      assert Accounts.link_candidates(user, %Account{}) |> length() == 2
    end
  end

  describe "group_rows/3" do
    defp acc(attrs), do: struct(Account, Map.merge(%{id: Ecto.UUID.generate(), name: "x"}, attrs))

    test "names the group by group_name, else the main account's name" do
      main = acc(%{name: "Corrente"})
      member = acc(%{name: "Rende", linked_to_account_id: main.id})

      assert [{:group, %{name: "Corrente", main: ^main, members: [^main, ^member]}}] =
               Accounts.group_rows([member, main], & &1)

      named = %{main | group_name: " Banco do Brasil "}

      assert [{:group, %{name: "Banco do Brasil"}}] =
               Accounts.group_rows([named, member], & &1)

      blank = %{main | group_name: "  "}
      assert [{:group, %{name: "Corrente"}}] = Accounts.group_rows([blank, member], & &1)
    end

    test "a lone visible member, or one whose main is absent, stays single" do
      main = acc(%{})
      member = acc(%{linked_to_account_id: main.id})
      plain = acc(%{})

      assert [{:single, ^member}, {:single, ^plain}] = Accounts.group_rows([member, plain], & &1)
      assert [{:single, ^main}] = Accounts.group_rows([main], & &1)
    end

    test "groups per period" do
      main = acc(%{})
      member = acc(%{linked_to_account_id: main.id})
      items = [{main, 1}, {member, 1}, {main, 2}]

      assert [{:group, _}, {:single, {^main, 2}}] =
               Accounts.group_rows(items, &elem(&1, 0), &elem(&1, 1))
    end
  end
end
