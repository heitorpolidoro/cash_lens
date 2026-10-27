defmodule CashLens.TransactionItemsTotalsTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Transactions
  alias CashLens.Transactions.Items

  @date ~D[2026-10-15]

  test "adding, editing and removing items leaves balances, monthly summary, category breakdown and filtered summary unchanged" do
    user = Repo.get!(CashLens.Users.User, Repo.current_user_id())
    account = account_fixture(%{user: user, balance: "1000.00", is_credit_card: false})

    cat_compras = category_fixture(%{user: user, name: "Compras"})
    cat_mercado = category_fixture(%{user: user, name: "Mercado"})
    cat_eletronicos = category_fixture(%{user: user, name: "Eletrônicos"})
    cat_higiene = category_fixture(%{user: user, name: "Higiene"})
    cat_salario = category_fixture(%{user: user, name: "Salário"})

    _income =
      transaction_fixture(%{
        user: user,
        account_id: account.id,
        category_id: cat_salario.id,
        date: @date,
        amount: "5000.00",
        description: "SALARIO"
      })

    tx_ml =
      transaction_fixture(%{
        user: user,
        account_id: account.id,
        category_id: cat_compras.id,
        date: @date,
        amount: "-300.00",
        description: "MERCADOLIVRE"
      })

    _tx_food =
      transaction_fixture(%{
        user: user,
        account_id: account.id,
        category_id: cat_mercado.id,
        date: @date,
        amount: "-150.00",
        description: "SUPERMERCADO"
      })

    capture = fn ->
      balances =
        user
        |> Accounting.list_balances(%{"account_id" => account.id})
        |> Enum.map(fn b ->
          {b.id, b.year, b.month, b.initial_balance, b.income, b.expenses, b.transfers_in,
           b.transfers_out, b.balance, b.final_balance}
        end)

      %{
        balances: balances,
        monthly_summary: Transactions.get_monthly_summary(user, @date),
        category_breakdown: Transactions.get_month_category_breakdown(user, 2026, 10),
        filtered_summary:
          Transactions.get_filtered_summary(user, %{"year" => "2026", "month" => "10"})
      }
    end

    baseline = capture.()
    assert baseline.balances != []

    # 1. Add an item with a category different from its transaction's.
    assert {:ok, item1} =
             Items.create_item(user, tx_ml, %{
               description: "Fone Bluetooth",
               amount: "-180.00",
               category_id: cat_eletronicos.id
             })

    assert capture.() == baseline

    # 2. Add an item without a category.
    assert {:ok, item2} =
             Items.create_item(user, tx_ml, %{
               description: "Cabo USB-C",
               amount: "-60.00",
               category_id: nil
             })

    assert capture.() == baseline

    # 3. Edit an item (amount and category).
    assert {:ok, _updated} =
             Items.update_item(user, item2, %{
               description: "Shampoo",
               amount: "-120.00",
               category_id: cat_higiene.id
             })

    assert capture.() == baseline

    # 4. Remove an item.
    assert {:ok, _deleted} = Items.delete_item(user, item1)
    assert capture.() == baseline
  end
end
