defmodule CashLensWeb.MercadoLivreLinkComponentTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import CashLens.UsersFixtures

  alias CashLens.MercadoLivre
  alias CashLens.Repo
  alias CashLens.Tenancy
  alias CashLens.Transactions.Transaction

  defp current_user do
    Repo.get!(CashLens.Users.User, Repo.current_user_id())
  end

  defp ledger_fixture(user) do
    account_fixture(%{
      user: user,
      name: "Mercado Livre",
      bank: "Mercado Livre",
      is_order_ledger: true,
      is_credit_card: false,
      accepts_import: false,
      balance: Decimal.new("0")
    })
  end

  defp order(user, ledger, amount, date, description) do
    transaction_fixture(%{
      user: user,
      account_id: ledger.id,
      amount: amount,
      date: date,
      description: description,
      source: "file"
    })
  end

  defp parent_id(order), do: Repo.get!(Transaction, order.id).parent_transaction_id

  setup do
    user = current_user()
    ledger = ledger_fixture(user)

    card =
      account_fixture(%{user: user, name: "Nubank", is_credit_card: true, is_order_ledger: false})

    line =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-319.70",
        date: ~D[2026-09-13],
        description: "MERCADO*MERCADOLIVRE"
      })

    fone = order(user, ledger, "-249.90", ~D[2026-09-12], "Fone Bluetooth JBL (#2000011)")
    capa = order(user, ledger, "-39.90", ~D[2026-09-12], "Capa silicone (#2000012)")
    cabo = order(user, ledger, "-29.90", ~D[2026-09-10], "Cabo USB-C (#2000009)")
    far = order(user, ledger, "-89.80", ~D[2026-10-14], "Kit chaves (#2000140)")

    %{
      user: user,
      card: card,
      ledger: ledger,
      paying_line: line,
      fone: fone,
      capa: capa,
      cabo: cabo,
      far: far
    }
  end

  test "shows candidate orders for a paying line", %{conn: conn, paying_line: line} = ctx do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    assert has_element?(view, "#transaction-show-modal #ml-link-section")
    assert has_element?(view, "#ml-remainder", "R$ -319,70")
    assert has_element?(view, "#ml-linked-orders", "Nenhum pedido vinculado.")

    for o <- [ctx.fone, ctx.capa, ctx.cabo] do
      assert has_element?(view, "#ml-candidate-orders #ml-candidate-#{o.id}")
    end

    refute has_element?(view, "#ml-candidate-#{ctx.far.id}")
    assert has_element?(view, "#ml-link-btn[disabled]")
  end

  test "shows the empty state when no order is near the line", %{
    conn: conn,
    user: user,
    card: card
  } do
    lonely =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-150.00",
        date: ~D[2026-12-20],
        description: "MERCADOLIVRE*COMPRA"
      })

    {:ok, view, _html} = live(conn, ~p"/transactions/#{lonely}")

    assert has_element?(
             view,
             "#ml-candidate-orders",
             "Nenhum pedido sem vínculo perto desta data."
           )
  end

  test "links one order", %{conn: conn, user: user, card: card, fone: fone} do
    line =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-249.90",
        date: ~D[2026-09-12],
        description: "MERCADOLIVRE*FONE"
      })

    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    view |> form("#ml-link-form", %{order_ids: [fone.id]}) |> render_change()
    refute has_element?(view, "#ml-link-btn[disabled]")
    assert has_element?(view, "#ml-selected-total", "R$ -249,90")

    view |> form("#ml-link-form", %{order_ids: [fone.id]}) |> render_submit()

    assert parent_id(fone) == line.id
    assert has_element?(view, "#ml-linked-orders #ml-linked-#{fone.id}")

    assert has_element?(
             view,
             "#ml-candidate-orders",
             "Todos os pedidos desta linha já estão vinculados."
           )

    assert render(view) =~ "Pedidos vinculados."
  end

  test "links several orders that sum to the line", %{conn: conn, paying_line: line} = ctx do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    ids = [ctx.fone.id, ctx.capa.id, ctx.cabo.id]
    view |> form("#ml-link-form", %{order_ids: ids}) |> render_change()
    view |> form("#ml-link-form", %{order_ids: ids}) |> render_submit()

    for o <- [ctx.fone, ctx.capa, ctx.cabo] do
      assert parent_id(o) == line.id
      assert has_element?(view, "#ml-linked-orders #ml-linked-#{o.id}")
    end

    assert has_element?(view, "#ml-remainder", "R$ 0,00")
    refute has_element?(view, "#ml-link-error")
  end

  test "mismatched selection shows an error", %{conn: conn, paying_line: line} = ctx do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    ids = [ctx.fone.id, ctx.capa.id]
    view |> form("#ml-link-form", %{order_ids: ids}) |> render_change()
    view |> form("#ml-link-form", %{order_ids: ids}) |> render_submit()

    assert has_element?(view, "#transaction-show-modal #ml-link-error", "R$ -289,80")
    assert has_element?(view, "#ml-link-error", "R$ -319,70")
    assert has_element?(view, "#ml-candidate-#{ctx.fone.id}[checked]")

    for o <- [ctx.fone, ctx.capa, ctx.cabo], do: assert(parent_id(o) == nil)

    # Changing the ticks clears the error.
    view |> form("#ml-link-form", %{order_ids: [ctx.fone.id]}) |> render_change()
    refute has_element?(view, "#ml-link-error")
  end

  test "an id the user does not own shows the generic error", %{conn: conn, paying_line: line} do
    other = user_fixture()

    theirs =
      Tenancy.acting_as(other, fn ->
        order(other, ledger_fixture(other), "-319.70", ~D[2026-09-13], "Secret (#9)")
      end)

    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    view
    |> with_target("#ml-link-section")
    |> render_submit("link", %{"order_ids" => [theirs.id]})

    assert has_element?(view, "#ml-link-error", "Não foi possível vincular os pedidos.")

    view
    |> with_target("#ml-link-section")
    |> render_click("unlink", %{"id" => theirs.id})

    assert has_element?(view, "#ml-link-error", "Não foi possível desvincular o pedido.")
    assert Tenancy.acting_as(other, fn -> parent_id(theirs) end) == nil
  end

  test "submitting with nothing ticked does nothing", %{conn: conn, paying_line: line} do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")

    view |> with_target("#ml-link-section") |> render_submit("link", %{})
    refute has_element?(view, "#ml-link-error")
  end

  test "unlink returns the order to the candidates",
       %{conn: conn, user: user, paying_line: line} = ctx do
    {:ok, _} = MercadoLivre.link_orders(user, line.id, [ctx.fone.id, ctx.capa.id, ctx.cabo.id])

    {:ok, view, _html} = live(conn, ~p"/transactions/#{line}")
    assert has_element?(view, "#ml-linked-#{ctx.fone.id}")

    view |> element("#ml-unlink-#{ctx.fone.id}") |> render_click()

    assert parent_id(ctx.fone) == nil
    assert has_element?(view, "#ml-candidate-orders #ml-candidate-#{ctx.fone.id}")
    refute has_element?(view, "#ml-linked-#{ctx.fone.id}")
    assert render(view) =~ "Pedido desvinculado."
  end

  test "no section for other transactions", %{conn: conn, user: user, card: card} = ctx do
    supermarket =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-152.37",
        description: "SUPERMERCADO DIA"
      })

    transfer =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-100.00",
        description: "MERCADO PAGO TRANSF",
        transfer_key: Ecto.UUID.generate()
      })

    credit =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "100.00",
        description: "MERCADOLIVRE*ESTORNO"
      })

    bill_category =
      category_fixture(%{user: user, name: "Cartão de Crédito", slug: "cartao-de-credito"})

    bill =
      transaction_fixture(%{
        user: user,
        account_id: card.id,
        amount: "-100.00",
        description: "MERCADO PAGO FATURA",
        category_id: bill_category.id
      })

    for tx <- [supermarket, transfer, credit, bill, ctx.fone] do
      {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")
      assert has_element?(view, "#transaction-show-modal")
      refute has_element?(view, "#ml-link-section"), tx.description
    end
  end

  test "never lists another user's orders", %{conn: conn, paying_line: line} do
    other = user_fixture()

    theirs =
      Tenancy.acting_as(other, fn ->
        order(other, ledger_fixture(other), "-319.70", ~D[2026-09-13], "Pedido de B (#777)")
      end)

    {:ok, view, html} = live(conn, ~p"/transactions/#{line}")

    assert has_element?(view, "#ml-candidate-orders")
    refute has_element?(view, "#ml-candidate-#{theirs.id}")
    refute html =~ "Pedido de B"
  end
end
