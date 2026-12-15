defmodule CashLensWeb.TransactionLive.TransferLinkComponentTest do
  use CashLensWeb.ConnCase, async: false

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())
  import Phoenix.LiveViewTest
  import CashLens.TransactionsFixtures
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures

  alias CashLens.Transactions

  test "linking a transfer", %{conn: conn} do
    acc1 = account_fixture()
    acc2 = account_fixture()
    tx1 = transaction_fixture(account_id: acc1.id, amount: "100.00")
    tx2 = transaction_fixture(account_id: acc2.id, amount: "-100.00")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")

    index_live |> render_click("open_transfer_link", %{"id" => tx1.id})
    assert render(index_live) =~ "Vincular Transferência"

    index_live
    |> element("button[phx-click='link_transfer'][phx-value-pair-id='#{tx2.id}']")
    |> render_click()

    assert render(index_live) =~ "Transferência vinculada com sucesso!"

    assert Transactions.get_transaction!(user(), tx1.id).transfer_key != nil

    assert Transactions.get_transaction!(user(), tx1.id).transfer_key ==
             Transactions.get_transaction!(user(), tx2.id).transfer_key
  end

  test "quick transfer creation", %{conn: conn} do
    acc1 = account_fixture()
    acc2 = account_fixture()
    # Slug will be "transfer"
    category_fixture(name: "transfer")
    tx1 = transaction_fixture(account_id: acc1.id, amount: "100.00", description: "From acc1")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")

    index_live |> render_click("open_transfer_link", %{"id" => tx1.id})
    index_live |> element("button[phx-click='open_quick_transfer']") |> render_click()

    assert render(index_live) =~ "Criar Par de Transferência"

    index_live
    |> element("#quick-transfer-form")
    |> render_submit(%{
      "account_id" => acc2.id,
      "description" => "To acc2",
      "date" => tx1.date,
      "amount" => "-100.00"
    })

    assert render(index_live) =~ "Par de transferência criado e vinculado!"

    # Verify new transaction
    txs = Transactions.list_transactions(user(), %{"account_id" => acc2.id})
    assert Enum.any?(txs, fn tx -> tx.description == "To acc2" and tx.transfer_key != nil end)
  end

  test "quick transfer amount is a signed read-only masked input (CL-114)", %{conn: conn} do
    acc1 = account_fixture()
    acc2 = account_fixture()
    category_fixture(name: "transfer")
    tx1 = transaction_fixture(account_id: acc1.id, amount: "123.45", description: "Origin")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")

    index_live |> render_click("open_transfer_link", %{"id" => tx1.id})
    index_live |> element("button[phx-click='open_quick_transfer']") |> render_click()

    amount = ~s(#quick-transfer-form input[name="amount"])
    assert has_element?(index_live, amount <> ~s([phx-hook="MoneyMask"][type="text"][readonly]))
    assert has_element?(index_live, amount <> ~s([inputmode="decimal"][value="-123,45"]))
    refute has_element?(index_live, amount <> "[data-unsigned]")

    index_live
    |> element("#quick-transfer-form")
    |> render_submit(%{
      "account_id" => acc2.id,
      "description" => "Pair",
      "date" => tx1.date,
      "amount" => "-123,45"
    })

    assert [pair] = Transactions.list_transactions(user(), %{"account_id" => acc2.id})
    assert Decimal.equal?(pair.amount, Decimal.new("-123.45"))
    assert pair.transfer_key != nil
  end

  test "close_modal dismisses the transfer modal", %{conn: conn} do
    tx = transaction_fixture(amount: "100.00")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_transfer_link", %{"id" => tx.id})

    assert has_element?(index_live, "#transfer-modal")

    # Click the close button on the modal which triggers close_modal event on the component
    index_live |> element("#transfer-modal button[aria-label='close']") |> render_click()

    refute has_element?(index_live, "#transfer-modal")
  end

  test "empty pending transfers", %{conn: conn} do
    tx = transaction_fixture(amount: "100.00")

    {:ok, index_live, _html} = live(conn, ~p"/transactions")
    index_live |> render_click("open_transfer_link", %{"id" => tx.id})

    assert render(index_live) =~ "Nenhum par correspondente encontrado para esta transferência."
  end
end
