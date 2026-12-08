defmodule CashLensWeb.AccountLinksLiveTest do
  use CashLensWeb.ConnCase, async: false

  import CashLens.AccountingFixtures
  import CashLens.AccountsFixtures
  import Phoenix.LiveViewTest

  alias CashLens.Accounts

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())

  defp linked_pair(main_attrs) do
    main = account_fixture(Map.merge(%{name: "Corrente BB"}, main_attrs))
    member = account_fixture(%{name: "Rende Facil"})
    {:ok, member} = Accounts.update_account(user(), member, %{linked_to_account_id: main.id})
    {main, member}
  end

  defp balance(account, final) do
    today = Date.utc_today()

    balance_fixture(%{
      account_id: account.id,
      year: today.year,
      month: today.month,
      initial_balance: "0",
      income: "0",
      expenses: "0",
      final_balance: final
    })
  end

  defp find(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.to_list()
  defp text(doc, selector), do: doc |> LazyHTML.query(selector) |> LazyHTML.text()

  describe "dashboard" do
    test "shows a group row with the sum and indented members", %{conn: conn} do
      {main, member} = linked_pair(%{})
      balance(main, "100.00")
      balance(member, "50.00")

      html = conn |> get(~p"/") |> html_response(200)
      doc = LazyHTML.from_document(html)

      assert [_] = find(doc, "#account-group-row-#{main.id}")
      assert text(doc, "#account-group-row-#{main.id}") =~ "Corrente BB"
      assert text(doc, "#account-group-row-#{main.id}") =~ "R$ 150,00"
      assert [_] = find(doc, "#account-group-#{main.id} #account-row-#{member.id}")
      assert [_] = find(doc, "#account-group-#{main.id} #account-row-#{main.id}")
      # Totals are not doubled.
      assert text(doc, "#kpi-saldo-atual") =~ "R$ 150,00"
    end

    test "uses group_name when set", %{conn: conn} do
      {main, member} = linked_pair(%{group_name: "Banco do Brasil"})
      balance(main, "1.00")
      balance(member, "2.00")

      doc = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()
      assert text(doc, "#account-group-row-#{main.id}") =~ "Banco do Brasil"
    end

    test "a group with one visible account renders as a normal row", %{conn: conn} do
      {main, member} = linked_pair(%{})
      # Closing requires a zero balance (CL-119): zero it in the same update.
      {:ok, _} = Accounts.update_account(user(), member, %{balance: "0", is_closed: true})

      doc = conn |> get(~p"/") |> html_response(200) |> LazyHTML.from_document()
      assert [] = find(doc, "#account-group-#{main.id}")
      assert [_] = find(doc, "#account-row-#{main.id}")
    end
  end

  describe "balances" do
    test "groups each month with summed columns, no adjust button on the group", %{conn: conn} do
      {main, member} = linked_pair(%{})
      b1 = balance(main, "100.00")
      b2 = balance(member, "50.00")
      today = Date.utc_today()

      {:ok, view, _} = live(conn, ~p"/balances")

      gid = "#balances-group-#{main.id}-#{today.year}-#{today.month}"
      assert has_element?(view, gid, "Corrente BB")
      assert has_element?(view, gid, "R$ 150,00")
      refute has_element?(view, "#{gid} button")
      assert has_element?(view, "#balances-#{b1.id} button")
      assert has_element?(view, "#balances-#{b2.id} button")
      # TOTAL EM CONTAS still counts each account once.
      assert has_element?(view, "#balances-totals-cash", "2 contas")
      assert has_element?(view, "#balances-totals-cash", "R$ 150,00")
    end

    test "filtering to one account shows a plain row", %{conn: conn} do
      {main, member} = linked_pair(%{})
      balance(main, "100.00")
      balance(member, "50.00")

      {:ok, view, _} = live(conn, ~p"/balances")
      render_change(view, "filter", %{"account_id" => member.id, "month" => "", "year" => ""})
      refute has_element?(view, "[id^=balances-group-]")
    end
  end

  describe "account form" do
    test "persists the link and group name", %{conn: conn} do
      main = account_fixture(%{name: "Principal"})
      other = account_fixture(%{name: "Secundaria"})

      {:ok, view, _} = live(conn, ~p"/accounts/#{other.id}/edit")
      assert has_element?(view, "#account-link-fields")

      view
      |> form("#account-form", account: %{linked_to_account_id: main.id})
      |> render_submit()

      assert Accounts.get_account!(user(), other.id).linked_to_account_id == main.id

      {:ok, view, _} = live(conn, ~p"/accounts/#{main.id}/edit")

      view
      |> form("#account-form", account: %{group_name: "Meu Grupo"})
      |> render_submit()

      assert Accounts.get_account!(user(), main.id).group_name == "Meu Grupo"
    end
  end
end
