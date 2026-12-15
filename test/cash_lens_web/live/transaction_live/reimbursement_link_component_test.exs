defmodule CashLensWeb.TransactionLive.ReimbursementLinkComponentTest do
  use CashLensWeb.ConnCase, async: false

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())
  import Phoenix.LiveViewTest
  import CashLens.TransactionsFixtures
  import CashLens.CategoriesFixtures

  alias CashLens.Transactions

  test "linking a reimbursement", %{conn: conn} do
    credit = transaction_fixture(amount: "100.00", description: "Credit")
    expense = transaction_fixture(amount: "-100.00", description: "Expense")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")

    # Open modal
    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})
    assert render(index_live) =~ "Vincular Reembolso"
    assert render(index_live) =~ "Expense"

    # Link it
    index_live
    |> element("button[phx-click='link_reimbursement'][phx-value-expense-id='#{expense.id}']")
    |> render_click()

    assert render(index_live) =~ "Reembolso vinculado"

    updated_credit = Transactions.get_transaction!(user(), credit.id)
    updated_expense = Transactions.get_transaction!(user(), expense.id)

    assert updated_credit.reimbursement_status == "paid"
    assert updated_expense.reimbursement_status == "paid"
    assert updated_credit.reimbursement_link_key == updated_expense.reimbursement_link_key
  end

  test "search in reimbursement modal", %{conn: conn} do
    credit = transaction_fixture(amount: "100.00")
    _expense1 = transaction_fixture(amount: "-100.00", description: "Match")
    _expense2 = transaction_fixture(amount: "-100.00", description: "Hidden")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})

    # Search for "Match"
    index_live
    |> element("input[phx-keyup='reimbursement_search_change']")
    |> render_keyup(%{"value" => "Match"})

    assert render(index_live) =~ "Match"

    # Check that "Hidden" is not in the modal content
    refute index_live |> element("#reimbursement-link-modal") |> render() =~ "Hidden"
  end

  test "empty search results", %{conn: conn} do
    credit = transaction_fixture(amount: "100.00")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})

    index_live
    |> element("input[phx-keyup='reimbursement_search_change']")
    |> render_keyup(%{"value" => "non-existent"})

    assert render(index_live) =~ "Nenhuma despesa pendente de reembolso encontrada"
  end

  test "linking with category carry over", %{conn: conn} do
    cat = category_fixture()
    credit = transaction_fixture(amount: "100.00")
    expense = transaction_fixture(amount: "-100.00", category_id: cat.id)

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})

    index_live
    |> element("button[phx-click='link_reimbursement'][phx-value-expense-id='#{expense.id}']")
    |> render_click()

    assert Transactions.get_transaction!(user(), credit.id).category_id == cat.id
  end

  test "filters out positive transactions from candidates list", %{conn: conn} do
    credit = transaction_fixture(amount: "100.00", description: "Credit Origin")
    _expense = transaction_fixture(amount: "-100.00", description: "Expense Candidate")
    _other_credit = transaction_fixture(amount: "100.00", description: "Positive Candidate")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")

    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})
    modal_content = index_live |> element("#reimbursement-link-modal") |> render()

    assert modal_content =~ "Expense Candidate"
    refute modal_content =~ "Positive Candidate"
  end

  test "lists exact-amount -100.00 expense first for a 100.00 credit (CL-114)", %{conn: conn} do
    credit = transaction_fixture(amount: "100.00", description: "Reembolso 100")

    _other_expense =
      transaction_fixture(
        amount: "-250.00",
        description: "Outra Despesa",
        date: ~D[2026-05-10]
      )

    _exact_expense =
      transaction_fixture(
        amount: "-100.00",
        description: "Despesa Exata 100",
        date: ~D[2026-05-01]
      )

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_reimbursement_link", %{"id" => credit.id})

    modal_content = index_live |> element("#reimbursement-link-modal") |> render()
    {exact_pos, _} = :binary.match(modal_content, "Despesa Exata 100")
    {other_pos, _} = :binary.match(modal_content, "Outra Despesa")

    assert exact_pos < other_pos
  end
end
