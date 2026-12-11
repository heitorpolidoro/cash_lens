defmodule CashLensWeb.DashboardQueryBudgetTest do
  @moduledoc """
  A query budget for `GET /`.

  The dashboard's cost is not a secret anybody keeps — it is simply that no test
  noticed it. This module notices. It builds a fixture set rich enough that
  every query group `CashLensWeb.PageController.home/2` has is actually
  exercised, renders the page, and asserts the number of queries that took, in
  total and per source table.

  The ceilings are a **measured baseline, not a target**: whatever today's code
  does is what is written down, so the module is green on arrival and
  `docs/tasks/CL-38-measurements.md` can say where each number comes from. Only
  a rise fails it. Bringing one down is the follow-up tasks' job, and each of
  them names the ceiling it has to reach.
  """
  # Never async. The counter filters by process, but a shared sandbox plus a
  # fixed numeric budget is no place to also be racing other tests.
  use CashLensWeb.ConnCase, async: false

  defp user, do: CashLens.Tenancy.current_user()

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.CreditCardsFixtures
  import CashLens.ForecastFixtures
  import CashLens.TransactionsFixtures
  import Ecto.Query, only: [from: 2]

  alias CashLens.Accounting
  alias CashLens.Accounting.Balance
  alias CashLens.Installments
  alias CashLens.QueryCounter
  alias CashLens.Repo

  # ---------------------------------------------------------------------------
  # The shape of the fixture set, as the ceilings' derivation needs it named.
  # ---------------------------------------------------------------------------

  # `Forecast.card_occurrences/2` walks 12 or 13 due-dates per card depending on
  # where today falls relative to `due_day`.
  #
  # The calendar no longer moves any ceiling: `Forecast.card_occurrences/2`
  # reads each card's statements, estimate sample and installment groups once
  # per card, not once per due-month, so an extra due-month costs no query.
  @statements_delta 0
  @installment_groups_delta 0
  # The session's user lookup (CL-49) is one `users` query on every request.
  @users_delta 1
  @total_delta 0 + @users_delta

  # ---------------------------------------------------------------------------
  # The ceilings. Every one is `measured_fixture_count + delta`, measured on the
  # fixture set below. The measured column is the fixture set's number, not the
  # real database's — `docs/tasks/CL-38-measurements.md` records both and says
  # which is which.
  # ---------------------------------------------------------------------------

  # 59 = 283 - 174 - 42 - 8: the 283 measured before CL-39, less the 174
  # `installment_groups` (177 -> 3) and 42 `credit_card_statements` (47 -> 5)
  # queries it removed, less the 8 `categories` queries CL-42 removed (the
  # excluded-ids resolution runs once per request, not on each of three reads).
  # The 283rd was `spend_rate/4`'s covered-days probe.
  @total_ceiling 283 - 174 - 42 - 8 + @total_delta

  # 3 = one `Installments.list_account_groups/1` per card (2) plus 1 for
  # `list_off_card_groups/0`.
  @installment_groups_ceiling 3 + @installment_groups_delta

  # 5 = two reads per card (the walked months' statements and the estimate
  # sample) plus 1 for `CreditCards.closed_without_statement/0`.
  @credit_card_statements_ceiling 5 + @statements_delta

  # 9 measured + 0: 1 for `Forecast.monthly_volatility/0`'s grouped read of
  # its 12-month window (was 12, one per month, before CL-41), 2 for
  # `get_monthly_summary/0` (the latest-date probe and the aggregate), 2
  # for `get_historical_summary/1` (controller and `spend_rate/4`), 2 for
  # `overdue_occurrences/1` (the latest-date probe and `settled_categories/2`),
  # 1 for `variable_spending_total/2` and 1 for `spend_rate/4`'s own
  # covered-days probe — the last movement dated on or before today, which
  # cannot ride on the summary aggregate because that one excludes transfers
  # and a transfer still marks how far the ledger reaches. Nothing here is
  # driven by the due-month calendar — every fixture statement carries a
  # `total_a_pagar`, so no bill falls back to
  # `CreditCards.statement_transactions/1`, and an extra due-month is always an
  # estimate, which reads no transaction.
  @transactions_ceiling 9 + 0

  # 3 = the healing probe's single set-based query (it runs once, whatever the
  # number of open accounts), the one `list_latest_balances/1` result and the
  # one `get_historical_balances/1`, which skips the probe the controller
  # already ran. Was 15 before CL-40.
  @balances_ceiling 3 + 0

  # 4 = the probe's open-account lookup, one `Accounts.list_accounts/0` (the
  # controller reads it once and hands it to `Forecast.project/3` and
  # `list_latest_balances/1`, so there is no `:account` preload either), and 1
  # for `CreditCards.closed_without_statement/0`. Was 9 before CL-40.
  @accounts_ceiling 4 + 0

  # 2 measured + 0. `Forecast.list_recurring_items/0`, once in `project/2` and
  # once in `overdue_occurrences/1`.
  @recurring_items_ceiling 2 + 0

  # 5 = the 4 queries of one `Transactions.summary_excluded_category_ids/0`
  # resolution (two slug lookups, two recursive CTEs), which the controller runs
  # once and hands to every summary read (was 12 across three reads), plus the
  # fixed-category lookup behind the variable baseline.
  @categories_ceiling 5 + 0

  setup do
    # Every date is derived from today. A fixture pinned to a literal year
    # stops reaching the 365-day horizon and the 12-month windows as the clock
    # moves, and the ceiling quietly stops measuring anything.
    today = Date.utc_today()
    this_month = Date.beginning_of_month(today)

    categories = build_categories()
    accounts = build_accounts()

    build_transactions(accounts, categories, today, this_month)
    build_statements(accounts, this_month)
    build_installment_groups(accounts, today, this_month)
    build_recurring_items(categories, today)
    Accounting.rebuild_account_balances(user(), accounts.closed.id)

    # The balances are not written by hand: `Transactions.create_transaction/1`
    # recalculates the account's chain up to the current month, which is how
    # they appear in the real database too. What matters to the budget is that
    # every non-order-ledger account (open or closed) ends up with a balance
    # for the current month, because `Accounting.heal_active_balances/1`
    # rebuilds the whole chain of any account missing one — self-healing work
    # the dashboard does not normally do, and which would drown the cost this
    # budget measures. So it is checked rather than assumed.
    assert_current_month_balances(accounts, this_month)

    %{today: today}
  end

  test "GET / stays inside its query budget", %{conn: conn} do
    {conn, counts} = QueryCounter.count(fn -> get(conn, ~p"/") end)

    assert html_response(conn, 200) =~ "Dashboard Financeiro"

    # Per table first: a regression that names the table it grew in is a
    # regression somebody can act on.
    assert_table(counts, "installment_groups", @installment_groups_ceiling)
    assert_table(counts, "credit_card_statements", @credit_card_statements_ceiling)
    assert_table(counts, "transactions", @transactions_ceiling)
    assert_table(counts, "balances", @balances_ceiling)
    assert_table(counts, "accounts", @accounts_ceiling)
    assert_table(counts, "recurring_items", @recurring_items_ceiling)
    assert_table(counts, "categories", @categories_ceiling)

    assert counts.total <= @total_ceiling,
           "GET / issued #{counts.total} queries, over the ceiling of #{@total_ceiling}. " <>
             "Per table: #{inspect(counts.by_table)}"
  end

  # Two-sided, and the lower bound is the load-bearing half. The tally is keyed
  # by source table, so a table the fixture set never reaches is absent from it
  # and a lone `0 <= ceiling` would pass while asserting nothing — the fixture
  # gap that caused it going green instead of red. `>= 1` is what makes "the
  # fixture set exercises every query group" a checked property; it is not a
  # second measured number, because only the upper bound is a budget.
  defp assert_table(counts, table, ceiling) do
    count = QueryCounter.for_table(counts, table)

    assert count >= 1,
           "GET / issued no query against #{table}: the fixture set no longer " <>
             "exercises that query group, so its ceiling asserts nothing."

    assert count <= ceiling,
           "GET / issued #{count} queries against #{table}, over the ceiling of #{ceiling}."
  end

  # ---------------------------------------------------------------------------
  # Fixtures
  # ---------------------------------------------------------------------------

  defp build_categories do
    %{
      # The dashboard's summaries exclude these two subtrees by slug, so their
      # presence is what makes `excluded_cash_summary_category_ids/0` run its
      # recursive CTE rather than stopping at a miss — as it does on real data.
      transfer: category_fixture(%{name: "Transferência", slug: "transfer", type: "variable"}),
      initial_value:
        category_fixture(%{name: "Saldo Inicial", slug: "initial_value", type: "variable"}),
      rent: category_fixture(%{name: "Aluguel", type: "fixed"}),
      gas: category_fixture(%{name: "Gás", type: "fixed"}),
      salary: category_fixture(%{name: "Salário", type: "fixed"}),
      groceries: category_fixture(%{name: "Mercado", type: "variable"})
    }
  end

  defp build_accounts do
    %{
      # Two open cards with a full cycle. Different `due_day`s so the two walk
      # different due-month calendars.
      card_a:
        account_fixture(%{
          name: "Cartão A",
          is_credit_card: true,
          closing_day: 5,
          due_day: 15
        }),
      card_b:
        account_fixture(%{
          name: "Cartão B",
          is_credit_card: true,
          closing_day: 10,
          due_day: 20
        }),
      cash_a: account_fixture(%{name: "Conta Corrente", balance: "2500.00"}),
      cash_b: account_fixture(%{name: "Investimentos", balance: "900.00", is_investment: true}),
      # A closed account: left out of "Minhas Contas" while keeping a
      # current-month balance row so totals stay aligned without triggering
      # self-healing on steady-state renders.
      closed: account_fixture(%{name: "Conta Encerrada", is_closed: true})
    }
  end

  defp assert_current_month_balances(accounts, this_month) do
    for account <- [
          accounts.card_a,
          accounts.card_b,
          accounts.cash_a,
          accounts.cash_b,
          accounts.closed
        ] do
      assert Repo.exists?(
               from(b in Balance,
                 where:
                   b.account_id == ^account.id and b.year == ^this_month.year and
                     b.month == ^this_month.month
               )
             ),
             "#{account.name} has no balance for the current month, so rendering / " <>
               "would rebuild its whole chain and the budget would measure the rebuild."
    end
  end

  # Thirteen months of movement on every open account. The cash accounts feed
  # the KPIs, the chart, the 12-month history table and
  # `Forecast.monthly_volatility/0` — which reads its whole window in one
  # grouped query and returns `nil` when every net is zero, taking the volatility
  # warning off the bankruptcy card. The amounts differ month to month so the
  # spread it measures is real.
  #
  # The cards get movement too, which is what gives them a balance chain and so
  # keeps the self-healing rebuild out of the render.
  defp build_transactions(accounts, categories, today, this_month) do
    for offset <- 0..12 do
      month = Installments.add_months(this_month, -offset)
      day = Date.new!(month.year, month.month, min(8, Date.days_in_month(month)))

      transaction_fixture(%{
        account_id: accounts.cash_a.id,
        amount: "#{3000 + offset * 37}.00",
        date: day,
        description: "Salário #{offset}",
        category_id: categories.salary.id
      })

      transaction_fixture(%{
        account_id: accounts.cash_a.id,
        amount: "-#{1500 + offset * 53}.00",
        date: day,
        description: "Aluguel #{offset}",
        category_id: categories.rent.id
      })

      transaction_fixture(%{
        account_id: accounts.cash_b.id,
        amount: "-#{200 + offset * 11}.00",
        date: day,
        description: "Mercado #{offset}",
        category_id: categories.groceries.id
      })

      for {card, label} <- [{accounts.card_a, "Cartão A"}, {accounts.card_b, "Cartão B"}] do
        transaction_fixture(%{
          account_id: card.id,
          amount: "-#{120 + offset * 7}.00",
          date: day,
          description: "Compra #{label} #{offset}",
          category_id: categories.groceries.id
        })
      end
    end

    # Dated today, so `Forecast.overdue_occurrences/1` has a ledger that
    # reaches past this month's due days and is allowed to call a bill unpaid.
    transaction_fixture(%{
      account_id: accounts.cash_a.id,
      amount: "-75.00",
      date: today,
      description: "Mercado hoje",
      category_id: categories.groceries.id
    })
  end

  # Six consecutive statements per card, current month back through five months
  # ago. Six is `Forecast`'s `@estimate_sample`, and five months back is well
  # inside the 180-day window `estimate_for_month/2` reads, so the sample is a
  # full six on every calendar day rather than drifting between five and six.
  # Some are paid and some are not: a paid statement produces no occurrence at
  # all, an unpaid one produces a `:boleto` instead of an estimate.
  defp build_statements(accounts, this_month) do
    for card <- [accounts.card_a, accounts.card_b], offset <- 0..5 do
      competencia = Installments.add_months(this_month, -offset)
      # The card's own `due_day`, read off the account rather than repeated, so
      # the statements cannot drift out of step with the cycle they belong to.
      due_date = Date.new!(competencia.year, competencia.month, card.due_day)

      payment =
        if offset in [1, 3] do
          transaction_fixture(%{
            account_id: accounts.cash_a.id,
            amount: "-#{900 + offset * 15}.00",
            date: due_date,
            description: "Pagamento #{card.name} #{offset}"
          }).id
        end

      # `account:`, not `account_id:` — `statement_fixture/1` creates a card of
      # its own for the former's default, and that stray open account would be
      # rebuilt by the self-healing probe on every render.
      statement_fixture(%{
        account: card,
        competencia: competencia,
        due_date: due_date,
        total_a_pagar: Decimal.new("#{900 + offset * 15}.00"),
        payment_transaction_id: payment
      })
    end
  end

  # One group on a card and one off it, because the two leave by different
  # doors: an on-card group is folded into the bill estimate by
  # `Installments.account_installment_total/2`, an off-card one becomes its own
  # occurrence through `Installments.list_off_card_groups/0`.
  defp build_installment_groups(accounts, today, this_month) do
    on_card = installment_group("GELADEIRA", Installments.add_months(this_month, -2), 12)

    transaction_fixture(%{
      account_id: accounts.card_a.id,
      amount: "-250.00",
      date: today,
      description: "GELADEIRA PARC 03/12",
      installment_group_id: on_card.id,
      installment_number: 3
    })

    off_card = installment_group("FINANCIAMENTO", Installments.add_months(this_month, -4), 24)

    transaction_fixture(%{
      account_id: accounts.cash_a.id,
      amount: "-480.00",
      date: today,
      description: "FINANCIAMENTO PARC 05/24",
      installment_group_id: off_card.id,
      installment_number: 5
    })
  end

  defp installment_group(pattern, start_date, installments) do
    {:ok, group} =
      Installments.create_installment_group(user(), %{
        description_pattern: pattern,
        total_amount: "#{installments * 250}.00",
        installments: installments,
        start_date: start_date
      })

    group
  end

  # One salary, one ordinary bill, and one whose day has already passed with
  # nothing on its category this month — the overdue branch. On the 1st of a
  # month no day can have passed yet, so that branch has nothing to project;
  # it costs the same queries either way, which is what this budget measures.
  defp build_recurring_items(categories, today) do
    recurring_item_fixture(%{
      category_id: categories.salary.id,
      label: "Salário",
      day_of_month: 5,
      amount: "5000.00",
      is_salary: true
    })

    recurring_item_fixture(%{
      category_id: categories.rent.id,
      label: "Aluguel",
      day_of_month: 10,
      amount: "-1500.00"
    })

    recurring_item_fixture(%{
      category_id: categories.gas.id,
      label: "Gás",
      day_of_month: max(1, today.day - 1),
      amount: "-180.00"
    })
  end
end
