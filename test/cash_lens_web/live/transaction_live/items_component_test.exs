defmodule CashLensWeb.TransactionLive.ItemsComponentTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import CashLens.UsersFixtures

  alias CashLens.Categories
  alias CashLens.Repo
  alias CashLens.Tenancy
  alias CashLens.Transactions.Items

  defp current_user do
    Repo.get!(CashLens.Users.User, Repo.current_user_id())
  end

  setup do
    user = current_user()
    cat_eletronicos = category_fixture(%{user: user, name: "Eletrônicos"})
    cat_higiene = category_fixture(%{user: user, name: "Higiene"})

    tx =
      transaction_fixture(%{
        user: user,
        amount: "-300.00",
        description: "MERCADOLIVRE*3PRODUTOS"
      })

    %{user: user, tx: tx, cat_eletronicos: cat_eletronicos, cat_higiene: cat_higiene}
  end

  test "renders empty state with no totals when transaction has no items", %{conn: conn, tx: tx} do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    assert has_element?(view, "#transaction-show-modal")
    assert has_element?(view, "#transaction-items[data-status='empty']")
    assert has_element?(view, "#add-transaction-item", "Adicionar item")

    assert render(view) =~ "Nenhum item registrado. Detalhe o que esta transação pagou."
    refute has_element?(view, "#transaction-items-sum")
    refute has_element?(view, "#transaction-items-remaining")
    refute has_element?(view, "#transaction-items-status")
  end

  test "item amount input carries the MoneyMask cents hook (CL-94)", %{conn: conn, tx: tx} do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    view |> element("#add-transaction-item") |> render_click()

    assert has_element?(view, "#item-amount-input[phx-hook='MoneyMask']")
  end

  test "adds items, pre-filling remaining amount, transitioning from partial to complete to over",
       %{conn: conn, tx: tx, cat_eletronicos: cat_eletronicos} do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    # Open add form on empty: amount is pre-filled with -300,00 and add button is hidden.
    view |> element("#add-transaction-item") |> render_click()
    refute has_element?(view, "#add-transaction-item")
    assert has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#item-amount-input[value='-300,00']")
    assert has_element?(view, "#item-amount-hint", "Despesa (Saída)")

    # Save first item (-180,00 with category).
    view
    |> form("#transaction-item-form",
      item: %{
        description: "Fone Bluetooth",
        amount: "-180,00",
        category_id: cat_eletronicos.id
      }
    )
    |> render_submit()

    refute has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#add-transaction-item")
    assert has_element?(view, "#transaction-items[data-status='partial']")
    assert has_element?(view, "#transaction-items-sum", "R$ -180,00")
    assert has_element?(view, "#transaction-items-remaining", "R$ -120,00")
    assert has_element?(view, "#transaction-items-status", "Falta detalhar")

    [item1] = Items.list_items(current_user(), tx)
    assert has_element?(view, "#transaction-item-#{item1.id}", "Fone Bluetooth")
    assert has_element?(view, "#transaction-item-#{item1.id}", "Eletrônicos")
    assert has_element?(view, "#transaction-item-#{item1.id}", "R$ -180,00")

    # Open add form on partial: amount is pre-filled with remaining -120,00.
    view |> element("#add-transaction-item") |> render_click()
    assert has_element?(view, "#item-amount-input[value='-120,00']")

    # Save second item without category using the pre-filled amount -> complete.
    view
    |> form("#transaction-item-form",
      item: %{
        description: "Shampoo",
        amount: "-120,00",
        category_id: ""
      }
    )
    |> render_submit()

    assert has_element?(view, "#transaction-items[data-status='complete']")
    assert has_element?(view, "#transaction-items-sum", "R$ -300,00")
    assert has_element?(view, "#transaction-items-remaining", "R$ 0,00")
    assert has_element?(view, "#transaction-items-status", "Totalmente detalhada")

    [_item1, item2] = Items.list_items(current_user(), tx)
    assert has_element?(view, "#transaction-item-#{item2.id}", "Sem categoria")

    # Open add form on complete: amount starts blank.
    view |> element("#add-transaction-item") |> render_click()
    assert has_element?(view, "#item-amount-input[value='']")

    # Save a third item (-20,00) -> over by R$ 20,00.
    view
    |> form("#transaction-item-form",
      item: %{
        description: "Cabo extra",
        amount: "-20,00",
        category_id: ""
      }
    )
    |> render_submit()

    assert has_element?(view, "#transaction-items[data-status='over']")
    assert has_element?(view, "#transaction-items-sum", "R$ -320,00")
    assert has_element?(view, "#transaction-items-remaining", "R$ 20,00")

    assert has_element?(
             view,
             "#transaction-items-status",
             "Itens excedem a transação em R$ 20,00"
           )
  end

  test "works with positive items on an income transaction", %{conn: conn, user: user} do
    inc_tx =
      transaction_fixture(%{
        user: user,
        amount: "150.00",
        description: "PIX RECEBIDO"
      })

    {:ok, view, _html} = live(conn, ~p"/transactions/#{inc_tx}")

    view |> element("#add-transaction-item") |> render_click()
    assert has_element?(view, "#item-amount-input[value='150,00']")
    assert has_element?(view, "#item-amount-hint", "Receita (Entrada)")

    view
    |> form("#transaction-item-form",
      item: %{description: "Cadeira usada", amount: "100,00", category_id: ""}
    )
    |> render_submit()

    assert has_element?(view, "#transaction-items[data-status='partial']")
    assert has_element?(view, "#transaction-items-sum", "R$ 100,00")
    assert has_element?(view, "#transaction-items-remaining", "R$ 50,00")
  end

  test "edits an item in place, supports cancel, and removes items back to empty", %{
    conn: conn,
    user: user,
    tx: tx,
    cat_eletronicos: cat_eletronicos,
    cat_higiene: cat_higiene
  } do
    item =
      transaction_item_fixture(%{
        user: user,
        transaction: tx,
        description: "Fone Bluetooth",
        amount: "-180.00",
        category_id: cat_eletronicos.id
      })

    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")
    assert has_element?(view, "#transaction-item-#{item.id}", "Fone Bluetooth")

    # Click edit: row is replaced by the form with the item's values.
    view |> element("#edit-transaction-item-#{item.id}") |> render_click()
    refute has_element?(view, "#transaction-item-#{item.id}")
    assert has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#item-amount-input[value='-180,00']")

    # Cancel restores the row without changes.
    view |> element("#transaction-item-form button[phx-click='cancel_item']") |> render_click()
    refute has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#transaction-item-#{item.id}", "Fone Bluetooth")

    # Edit and save new values.
    view |> element("#edit-transaction-item-#{item.id}") |> render_click()

    view
    |> form("#transaction-item-form",
      item: %{
        description: "Shampoo (2 un.)",
        amount: "-60,00",
        category_id: cat_higiene.id
      }
    )
    |> render_submit()

    refute has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#transaction-item-#{item.id}", "Shampoo (2 un.)")
    assert has_element?(view, "#transaction-item-#{item.id}", "Higiene")
    assert has_element?(view, "#transaction-item-#{item.id}", "R$ -60,00")
    assert has_element?(view, "#transaction-items-sum", "R$ -60,00")
    assert has_element?(view, "#transaction-items-remaining", "R$ -240,00")

    # Remove button carries confirmation attribute and deletes the item, returning to empty.
    assert has_element?(
             view,
             "#delete-transaction-item-#{item.id}[data-confirm='Remover este item?']"
           )

    view |> element("#delete-transaction-item-#{item.id}") |> render_click()

    refute has_element?(view, "#transaction-item-#{item.id}")
    assert has_element?(view, "#transaction-items[data-status='empty']")
    refute has_element?(view, "#transaction-items-sum")
    assert Items.list_items(user, tx) == []
  end

  test "shows validation errors for blank description, 0 and unparseable amount without saving",
       %{conn: conn, user: user, tx: tx} do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    view |> element("#add-transaction-item") |> render_click()

    # Blank description and zero amount.
    html =
      view
      |> form("#transaction-item-form", item: %{description: "   ", amount: "0,00"})
      |> render_submit()

    assert html =~ "can&#39;t be blank"
    assert html =~ "must be not equal to 0"
    assert has_element?(view, "#transaction-item-form")
    assert Items.list_items(user, tx) == []

    # Unparseable amount ("abc").
    html =
      view
      |> form("#transaction-item-form", item: %{description: "Item válido", amount: "abc"})
      |> render_submit()

    assert html =~ "Valor inválido"
    assert has_element?(view, "#transaction-item-form")
    assert Items.list_items(user, tx) == []
  end

  test "keeps an open form and typed values when parent re-renders on category creation", %{
    conn: conn,
    user: user,
    tx: tx
  } do
    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    view |> element("#add-transaction-item") |> render_click()

    view
    |> form("#transaction-item-form",
      item: %{description: "Digitando item", amount: "-99,90"}
    )
    |> render_change()

    {:ok, new_cat} =
      Categories.create_category(user, %{name: "Nova Cat Ao Vivo", type: "variable"})

    html = render(view)
    assert has_element?(view, "#transaction-item-form")
    assert has_element?(view, "#item-amount-input[value='-99,90']")
    assert html =~ "Digitando item"
    assert html =~ new_cat.name
  end

  test "rejects a forged item id belonging to another user with an error flash and changes nothing",
       %{conn: conn, tx: tx} do
    other = user_fixture()

    other_item =
      Tenancy.acting_as(other, fn ->
        other_tx = transaction_fixture(%{user: other, amount: "-100.00"})

        transaction_item_fixture(%{
          user: other,
          transaction: other_tx,
          description: "Other secret item",
          amount: "-40.00"
        })
      end)

    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    # Send a forged delete_item event targeting the component.
    view
    |> with_target("#transaction-items")
    |> render_click("delete_item", %{"id" => other_item.id})

    assert render(view) =~ "Item não encontrado."

    assert Tenancy.acting_as(other, fn ->
             Items.get_item(other, other_item.id) != nil
           end)

    # Send a forged edit_item event targeting the component.
    view
    |> with_target("#transaction-items")
    |> render_click("edit_item", %{"id" => other_item.id})

    refute has_element?(view, "#transaction-item-form")
    refute render(view) =~ "Other secret item"
  end

  test "handles neutral hint, edit validation errors, and stale item or transaction on save", %{
    conn: conn,
    user: user,
    tx: tx,
    cat_eletronicos: cat_eletronicos
  } do
    item =
      transaction_item_fixture(%{
        user: user,
        transaction: tx,
        description: "Item 1",
        amount: "-100.00",
        category_id: cat_eletronicos.id
      })

    {:ok, view, _html} = live(conn, ~p"/transactions/#{tx}")

    # If the category was removed from the list/DB, the item renders Sem categoria.
    {:ok, _} = Categories.delete_category(user, cat_eletronicos)
    assert has_element?(view, "#transaction-item-#{item.id}", "Sem categoria")

    # Edit item: test neutral hint when amount is cleared, and validation error on save.
    view |> element("#edit-transaction-item-#{item.id}") |> render_click()

    view
    |> form("#transaction-item-form", item: %{description: "Item 1", amount: ""})
    |> render_change()

    assert has_element?(view, "#item-amount-hint", "Informe o valor com sinal")

    html =
      view
      |> form("#transaction-item-form", item: %{description: "", amount: "-50,00"})
      |> render_submit()

    assert html =~ "can&#39;t be blank"

    # If the item is deleted concurrently while being edited, saving shows Item não encontrado.
    {:ok, _} = Items.delete_item(user, item)

    view
    |> form("#transaction-item-form", item: %{description: "Item 1", amount: "-50,00"})
    |> render_submit()

    assert render(view) =~ "Item não encontrado."
  end
end
