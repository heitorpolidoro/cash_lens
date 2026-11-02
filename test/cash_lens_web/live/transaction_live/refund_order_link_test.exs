defmodule CashLensWeb.TransactionLive.RefundOrderLinkTest do
  use CashLensWeb.ConnCase, async: false

  import Ecto.Query
  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.MercadoLivre.Refunds
  alias CashLens.MercadoLivre.RejectedRefundOrderPair
  alias CashLens.Transactions

  @refund_desc "Pix-Envio devolvido - MERCADO PAGO INSTITUICAO D"

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())

  setup do
    bank = account_fixture(%{name: "Conta Corrente", bank: "Bradesco"})

    ledger =
      account_fixture(%{
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        accepts_import: false,
        balance: "0"
      })

    casa = category_fixture(%{name: "Casa"})
    compras = category_fixture(%{name: "Compras"})

    refund =
      transaction_fixture(%{
        account_id: bank.id,
        description: @refund_desc,
        amount: "1588.90",
        date: ~D[2025-02-06],
        category_id: compras.id
      })

    order =
      transaction_fixture(%{
        account_id: ledger.id,
        description: "Cadeira de escritorio",
        amount: "-1588.90",
        date: ~D[2025-01-28],
        category_id: casa.id
      })

    %{bank: bank, ledger: ledger, refund: refund, order: order, casa: casa}
  end

  defp open_modal(view, refund) do
    view
    |> element("button[phx-click='open_refund_order_link'][phx-value-id='#{refund.id}']")
    |> render_click()
  end

  defp modal(view), do: view |> element("#refund-order-link-modal") |> render()

  test "the row action shows on credits off the ledger only", %{
    conn: conn,
    refund: refund,
    order: order
  } do
    {:ok, view, _html} = live(conn, ~p"/transactions")

    assert has_element?(
             view,
             "button[phx-click='open_refund_order_link'][phx-value-id='#{refund.id}']"
           )

    refute has_element?(
             view,
             "button[phx-click='open_refund_order_link'][phx-value-id='#{order.id}']"
           )
  end

  test "accept a suggestion, then unlink", %{conn: conn, refund: refund, order: order, casa: casa} do
    {:ok, view, _html} = live(conn, ~p"/transactions")

    open_modal(view, refund)
    html = modal(view)
    assert html =~ "Pedido Mercado Livre"
    assert html =~ "Sugestões"
    assert html =~ "Cadeira de escritorio"

    view
    |> element(
      "#refund-order-link-modal [data-role='suggestion'] button[phx-click='link_order'][phx-value-order-id='#{order.id}']"
    )
    |> render_click()

    linked = Transactions.get_transaction!(user(), refund.id)
    assert linked.refunded_order_id == order.id
    assert linked.category_id == casa.id

    assert render(view) =~ "Estorno vinculado ao pedido."

    assert has_element?(
             view,
             "button[data-role='refund-order-badge'][phx-value-id='#{refund.id}']"
           )

    # the modal now shows the linked order
    assert modal(view) =~ "Desvincular"

    view
    |> element("#refund-order-link-modal button[phx-click='unlink_order']")
    |> render_click()

    unlinked = Transactions.get_transaction!(user(), refund.id)
    assert unlinked.refunded_order_id == nil
    assert unlinked.category_id == casa.id
    assert render(view) =~ "Vínculo removido."

    refute has_element?(
             view,
             "button[data-role='refund-order-badge'][phx-value-id='#{refund.id}']"
           )

    refute has_element?(view, "#refund-order-link-modal-modal")
  end

  test "the badge reopens the modal on the linked order", %{
    conn: conn,
    refund: refund,
    order: order
  } do
    {:ok, _} = Refunds.link(user(), refund.id, order.id)
    {:ok, view, _html} = live(conn, ~p"/transactions")

    view
    |> element("button[data-role='refund-order-badge'][phx-value-id='#{refund.id}']")
    |> render_click()

    html = modal(view)
    assert html =~ "Estorno do pedido"
    assert html =~ "Cadeira de escritorio"
    assert html =~ "Desvincular"
  end

  test "link by hand through the search", %{conn: conn, bank: bank, ledger: ledger} do
    salary =
      transaction_fixture(%{account_id: bank.id, description: "Salario", amount: "50.00"})

    other =
      transaction_fixture(%{
        account_id: ledger.id,
        description: "Fone bluetooth",
        amount: "-80.00",
        date: ~D[2025-02-02]
      })

    {:ok, view, _html} = live(conn, ~p"/transactions")
    open_modal(view, salary)

    assert modal(view) =~ "Nenhuma sugestão para este crédito."

    view
    |> element("#refund-order-link-modal input[phx-keyup='order_search']")
    |> render_keyup(%{"value" => "fone"})

    html = modal(view)
    assert html =~ "Fone bluetooth"
    refute html =~ "Cadeira de escritorio"

    view
    |> element(
      "#refund-order-link-modal [data-role='search-result'] button[phx-value-order-id='#{other.id}']"
    )
    |> render_click()

    assert Transactions.get_transaction!(user(), salary.id).refunded_order_id == other.id
    assert modal(view) =~ "Estorno do pedido"
  end

  test "a search with no order shows the empty state", %{conn: conn, refund: refund} do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    open_modal(view, refund)

    view
    |> element("#refund-order-link-modal input[phx-keyup='order_search']")
    |> render_keyup(%{"value" => "nada disso"})

    assert modal(view) =~ "Nenhum pedido com valor restante suficiente."
  end

  test "reject a suggestion", %{conn: conn, refund: refund, order: order} do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    open_modal(view, refund)

    view
    |> element(
      "#refund-order-link-modal button[phx-click='reject_order'][phx-value-order-id='#{order.id}']"
    )
    |> render_click()

    refute has_element?(view, "#refund-order-link-modal [data-role='suggestion']")
    assert modal(view) =~ "Nenhuma sugestão para este crédito."
    assert render(view) =~ "Sugestão rejeitada"

    assert CashLens.Repo.exists?(
             from p in RejectedRefundOrderPair,
               where: p.refund_id == ^refund.id and p.order_id == ^order.id
           )
  end

  test "a refused link shows an error and keeps the modal open", %{
    conn: conn,
    bank: bank,
    refund: refund,
    order: order
  } do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    open_modal(view, refund)

    # another refund takes the whole order in the meantime
    other =
      transaction_fixture(%{account_id: bank.id, description: "Estorno", amount: "1588.90"})

    {:ok, _} = Refunds.link(user(), other.id, order.id)

    view
    |> element(
      "#refund-order-link-modal [data-role='suggestion'] button[phx-click='link_order'][phx-value-order-id='#{order.id}']"
    )
    |> render_click()

    assert render(view) =~ "O estorno excede o valor restante do pedido."
    assert has_element?(view, "#refund-order-link-modal-modal")
    assert Transactions.get_transaction!(user(), refund.id).refunded_order_id == nil
  end

  test "close the modal", %{conn: conn, refund: refund} do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    open_modal(view, refund)
    assert has_element?(view, "#refund-order-link-modal-modal")

    render_click(view, "close_modal", %{})
    refute has_element?(view, "#refund-order-link-modal-modal")
  end

  test "opening for another user's transaction does nothing", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/transactions")
    render_click(view, "open_refund_order_link", %{"id" => Ecto.UUID.generate()})
    assert render(view) =~ "Transação não encontrada."
    refute has_element?(view, "#refund-order-link-modal-modal")
  end
end
