defmodule CashLensWeb.TransactionLive.PayloadSizeTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  describe "GET /transactions dead render payload and shared category picker markup" do
    test "renders 50 categorized rows under 400 KB with one shared category picker outside the filter form",
         %{conn: conn} do
      account = account_fixture()

      categories =
        for i <- 1..70 do
          category_fixture(%{
            name: "Categoria #{String.pad_leading(Integer.to_string(i), 2, "0")}"
          })
        end

      transactions =
        for i <- 1..50 do
          cat = Enum.at(categories, rem(i - 1, length(categories)))

          transaction_fixture(%{
            account_id: account.id,
            category_id: cat.id,
            description: "Compra #{i}",
            amount: "-#{i}.00",
            date: Date.add(~D[2026-02-23], -rem(i, 20))
          })
        end

      html =
        conn
        |> get(~p"/transactions")
        |> html_response(200)

      assert byte_size(html) < 400_000

      doc = LazyHTML.from_document(html)
      tbody = LazyHTML.query(doc, "tbody#transactions")

      assert Enum.count(tbody) == 1
      assert Enum.empty?(LazyHTML.query(tbody, "[data-categories]"))
      assert Enum.empty?(LazyHTML.query(tbody, ~s([phx-hook="CategoryAutocomplete"])))
      assert Enum.empty?(LazyHTML.query(tbody, ~s([id^="cat-options-"])))
      assert Enum.empty?(LazyHTML.query(tbody, ~s([id^="cat-select-"])))

      triggers = LazyHTML.query(tbody, "button[data-category-trigger][data-transaction-id]")
      assert Enum.count(triggers) == 50

      trigger_tx_ids =
        triggers
        |> LazyHTML.attribute("data-transaction-id")
        |> MapSet.new()

      expected_tx_ids = MapSet.new(transactions, & &1.id)
      assert trigger_tx_ids == expected_tx_ids

      data_categories_els = LazyHTML.query(doc, "[data-categories]")
      assert Enum.count(data_categories_els) == 1

      picker = LazyHTML.query(doc, "#shared-category-picker")
      assert Enum.count(picker) == 1
      assert LazyHTML.attribute(picker, "id") == ["shared-category-picker"]
      assert LazyHTML.attribute(picker, "phx-hook") == ["SharedCategoryPicker"]

      assert Enum.empty?(LazyHTML.query(doc, "form#transaction-filters #shared-category-picker"))

      options_list =
        LazyHTML.query(picker, ~s(ul#category-options-list[phx-update="ignore"]))

      assert Enum.count(options_list) == 1
      assert Enum.count(LazyHTML.query(options_list, ".new-option")) == 1

      [raw_json] = LazyHTML.attribute(picker, "data-categories")
      decoded_ids = raw_json |> Jason.decode!() |> MapSet.new(& &1["id"])
      expected_cat_ids = MapSet.new(categories, & &1.id)
      assert MapSet.subset?(expected_cat_ids, decoded_ids)
    end

    test "renders trigger label and warning style for pending vs categorized rows", %{conn: conn} do
      account = account_fixture()
      cat = category_fixture(%{name: "Alimentação"})

      categorized_tx =
        transaction_fixture(%{
          account_id: account.id,
          category_id: cat.id,
          description: "Supermercado",
          amount: "-50.00"
        })

      pending_tx =
        transaction_fixture(%{
          account_id: account.id,
          category_id: nil,
          description: "Sem Categoria",
          amount: "-30.00"
        })

      html =
        conn
        |> get(~p"/transactions")
        |> html_response(200)

      doc = LazyHTML.from_document(html)

      cat_btn =
        LazyHTML.query(
          doc,
          ~s(tbody#transactions button[data-category-trigger][data-transaction-id="#{categorized_tx.id}"])
        )

      assert Enum.count(cat_btn) == 1
      assert String.trim(LazyHTML.text(cat_btn)) == "Alimentação"
      [cat_class] = LazyHTML.attribute(cat_btn, "class")
      refute cat_class =~ "bg-warning"

      pending_btn =
        LazyHTML.query(
          doc,
          ~s(tbody#transactions button[data-category-trigger][data-transaction-id="#{pending_tx.id}"])
        )

      assert Enum.count(pending_btn) == 1
      assert String.trim(LazyHTML.text(pending_btn)) == "Pendente"
      [pending_class] = LazyHTML.attribute(pending_btn, "class")
      assert pending_class =~ "bg-warning"
      assert pending_class =~ "text-warning-content"
      assert pending_class =~ "border-warning/50"
    end

    test "update_category and open_quick_category events from SharedCategoryPicker update row label and open modal",
         %{conn: conn} do
      account = account_fixture()
      cat = category_fixture(%{name: "Transporte"})

      tx =
        transaction_fixture(%{
          account_id: account.id,
          category_id: nil,
          description: "Uber Viagem",
          amount: "-25.00"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions")

      assert has_element?(
               view,
               ~s(tbody#transactions button[data-category-trigger][data-transaction-id="#{tx.id}"]),
               "Pendente"
             )

      view
      |> element("#shared-category-picker")
      |> render_hook("update_category", %{
        "transaction_id" => tx.id,
        "category_id" => cat.id
      })

      assert has_element?(
               view,
               ~s(tbody#transactions button[data-category-trigger][data-transaction-id="#{tx.id}"]),
               "Transporte"
             )

      view
      |> element("#shared-category-picker")
      |> render_hook("open_quick_category", %{
        "id" => tx.id,
        "name" => "Foo"
      })

      assert has_element?(view, "#quick-category-modal-modal")

      assert has_element?(
               view,
               ~s(#quick-category-form input[name="category[name]"][value="Foo"])
             )
    end
  end
end
