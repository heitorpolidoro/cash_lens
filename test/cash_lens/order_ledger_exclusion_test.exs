defmodule CashLens.OrderLedgerExclusionTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.CreditCardsFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Accounting.Balance
  alias CashLens.Accounts
  alias CashLens.CreditCards
  alias CashLens.CreditCards.Matcher
  alias CashLens.Forecast
  alias CashLens.MercadoLivre
  alias CashLens.Ownership
  alias CashLens.Transactions
  alias CashLens.Users.User
  alias CashLensWeb.DashboardSummary
  alias CashLensWeb.MonthLive.MonthData

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id)}
  end

  defp write_orders_fixture! do
    path =
      Path.join(
        System.tmp_dir!(),
        "ml_exclusion_#{System.unique_integer([:positive])}.json"
      )

    entries = [
      %{
        "orderId" => "200001001",
        "title" => "Pedido Grande",
        "priceStr" => "100,00",
        "dateStr" => "15 de junho de 2026"
      },
      %{
        "orderId" => "200001002",
        "title" => "Pedido Menor",
        "priceStr" => "250,00",
        "dateStr" => "10 de junho de 2026"
      }
    ]

    File.write!(path, Jason.encode!(entries))
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "importing orders leaves every cash aggregate unchanged and creates no Balance row for the ledger account",
       %{user: user} do
    today = ~D[2026-06-20]

    bank =
      account_fixture(%{
        user: user,
        name: "Conta Corrente",
        bank: "Banco Itaú",
        balance: "1000.00",
        is_credit_card: false
      })

    card =
      account_fixture(%{
        user: user,
        name: "Cartão Itaú",
        bank: "Banco Itaú",
        balance: "0.00",
        is_credit_card: true,
        closing_day: 5,
        due_day: 15
      })

    cc_category =
      category_fixture(%{
        user: user,
        name: "Cartão de Crédito",
        slug: "cartao-de-credito",
        type: "variable"
      })

    salary_cat =
      category_fixture(%{
        user: user,
        name: "Salário",
        slug: "salario",
        type: "fixed"
      })

    food_cat =
      category_fixture(%{
        user: user,
        name: "Alimentação",
        slug: "alimentacao",
        type: "variable"
      })

    # Seed cash and card transactions in June 2026
    transaction_fixture(%{
      user: user,
      account_id: bank.id,
      category_id: salary_cat.id,
      date: ~D[2026-06-05],
      amount: "5000.00",
      description: "Salário Mensal"
    })

    transaction_fixture(%{
      user: user,
      account_id: bank.id,
      category_id: food_cat.id,
      date: ~D[2026-06-08],
      amount: "-200.00",
      description: "Supermercado"
    })

    bank_payment =
      transaction_fixture(%{
        user: user,
        account_id: bank.id,
        category_id: cc_category.id,
        date: ~D[2026-06-15],
        amount: "-100.00",
        description: "PAGAMENTO FATURA"
      })

    transaction_fixture(%{
      user: user,
      account_id: card.id,
      category_id: food_cat.id,
      date: ~D[2026-06-02],
      amount: "-100.00",
      description: "Restaurante no Cartão"
    })

    statement =
      statement_fixture(%{
        user: user,
        account: card,
        competencia: ~D[2026-06-01],
        due_date: ~D[2026-06-15],
        total_a_pagar: Decimal.new("100.00")
      })

    Accounting.rebuild_account_balances(user, bank.id)
    Accounting.rebuild_account_balances(user, card.id)

    # Capture pre-import aggregates
    monthly_before = Transactions.get_monthly_summary(user, today)
    historical_before = Transactions.get_historical_summary(user)
    filtered_before = Transactions.get_filtered_summary(user)
    dash_before = DashboardSummary.build(user, today)
    month_before = MonthData.build_single(user, {2026, 6})
    forecast_before = Forecast.project(user, 30, today)
    bank_accounts_before = Accounts.list_bank_accounts(user)
    link_candidates_before = Accounts.link_candidates(user, bank)
    payment_candidates_before = CreditCards.payment_candidates(user, statement)

    # Import Mercado Livre orders (including one for -100.00 on 2026-06-15, matching the statement!)
    path = write_orders_fixture!()

    assert {:ok, %{imported: 2, existing: 0, skipped: 0, account_created: true}} =
             MercadoLivre.import_orders(user, path, reference_date: today)

    ledger_account =
      Repo.one!(
        from a in Ownership.scope(Accounts.Account, user),
          where: a.is_order_ledger == true
      )

    # Even if someone categorizes the ledger order as cartao-de-credito, Matcher must ignore it
    ledger_tx_100 =
      Repo.one!(
        from t in Ownership.scope(Transactions.Transaction, user),
          where: t.account_id == ^ledger_account.id and t.external_id == "200001001"
      )

    {:ok, _} =
      Transactions.update_transaction(user, ledger_tx_100, %{category_id: cc_category.id})

    # Run full balance recalculation and healing
    Accounting.heal_active_balances(user)
    Accounting.rebuild_account_balances(user, ledger_account.id)
    Accounting.calculate_monthly_balance(user, ledger_account.id, 2026, 6)
    Accounting.recalculate_all_balances(user)

    # 1. No Balance row exists for the ledger account
    assert Repo.all(
             from b in Ownership.scope(Balance, user),
               where: b.account_id == ^ledger_account.id
           ) == []

    # 2. All cash aggregates and lists equal their pre-import values
    assert Transactions.get_monthly_summary(user, today) == monthly_before
    assert Transactions.get_historical_summary(user) == historical_before
    assert Transactions.get_filtered_summary(user) == filtered_before

    dash_after = DashboardSummary.build(user, today)
    assert Decimal.equal?(dash_after.total_balance, dash_before.total_balance)
    assert Enum.map(dash_after.accounts, & &1.id) == Enum.map(dash_before.accounts, & &1.id)

    month_after = MonthData.build_single(user, {2026, 6})
    assert Decimal.equal?(month_after.opening_balance, month_before.opening_balance)
    assert Decimal.equal?(month_after.final_balance, month_before.final_balance)
    assert Decimal.equal?(month_after.income_total, month_before.income_total)
    assert Decimal.equal?(month_after.expense_total, month_before.expense_total)

    forecast_after = Forecast.project(user, 30, today)
    assert Decimal.equal?(forecast_after.starting_balance, forecast_before.starting_balance)

    assert Enum.map(Accounts.list_bank_accounts(user), & &1.id) ==
             Enum.map(bank_accounts_before, & &1.id)

    assert Enum.map(Accounts.link_candidates(user, bank), & &1.id) ==
             Enum.map(link_candidates_before, & &1.id)

    assert Enum.map(CreditCards.payment_candidates(user, statement), & &1.id) ==
             Enum.map(payment_candidates_before, & &1.id)

    # Matcher auto_link links the real bank payment (not made ambiguous by the -100.00 ledger order)
    assert {:linked, linked_payment} =
             Matcher.auto_link(user, statement, statement.total_a_pagar)

    assert linked_payment.id == bank_payment.id
  end
end
