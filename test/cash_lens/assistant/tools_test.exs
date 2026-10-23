defmodule CashLens.Assistant.ToolsTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.ForecastFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Assistant.Tools
  alias CashLens.CreditCards
  alias CashLens.CreditCardsFixtures
  alias CashLens.Installments
  alias CashLens.Ownership
  alias CashLens.Tenancy

  @tool_names ~w(search_transactions category_history month_breakdown recurring_items
                 installments forecast list_accounts)

  # Valid input for every tool, used where a test runs the whole catalogue.
  @valid_inputs [
    {"search_transactions", %{}},
    {"category_history", %{"months" => 24}},
    {"month_breakdown", %{"year" => 2026, "month" => 2}},
    {"recurring_items", %{}},
    {"installments", %{}},
    {"forecast", %{"horizon_days" => 60}},
    {"list_accounts", %{}}
  ]

  setup do
    cross_tenant()
  end

  # --- Seeds ---------------------------------------------------------------

  defp seed_a(a) do
    Tenancy.acting_as(a, fn ->
      checking =
        account_fixture(%{
          user: a,
          name: "Conta Alfa",
          bank: "Banco Sigiloso Alfa",
          balance: "100"
        })

      food = category_fixture(%{user: a, name: "Mercado Alfa"})
      transport = category_fixture(%{user: a, name: "Transporte Alfa"})

      transaction_fixture(%{
        user: a,
        account_id: checking.id,
        category_id: food.id,
        description: "PADARIA ALFA",
        amount: "-40.00",
        date: ~D[2026-02-05]
      })

      transaction_fixture(%{
        user: a,
        account_id: checking.id,
        category_id: transport.id,
        description: "UBER ALFA",
        amount: "-25.00",
        date: ~D[2026-01-15]
      })

      transaction_fixture(%{
        user: a,
        account_id: checking.id,
        description: "SALARIO ALFA",
        amount: "3000.00",
        date: ~D[2026-02-01]
      })

      %{checking: checking, food: food, transport: transport}
    end)
  end

  defp seed_b(b) do
    Tenancy.acting_as(b, fn ->
      account = account_fixture(%{user: b, name: "Conta Bete", bank: "Banco Bete"})
      category = category_fixture(%{user: b, name: "Categoria Bete"})

      transaction_fixture(%{
        user: b,
        account_id: account.id,
        category_id: category.id,
        description: "COMPRA BETE",
        amount: "-777.77",
        date: ~D[2026-02-07]
      })

      recurring_item_fixture(%{
        user: b,
        category_id: category.id,
        label: "Assinatura Bete",
        amount: "-66.66",
        day_of_month: 3
      })

      {:ok, _} =
        Installments.create_installment_group(b, %{
          description_pattern: "PARCELA BETE",
          installments: 3,
          start_date: Date.beginning_of_month(Date.utc_today()),
          total_amount: "999.99"
        })

      Accounting.create_balance(b, %{
        account_id: account.id,
        year: 2026,
        month: 1,
        balance: "5555.55",
        final_balance: "5555.55",
        initial_balance: "0",
        income: "0",
        expenses: "0"
      })

      %{account: account, category: category}
    end)
  end

  defp run(user, name, input, opts \\ []), do: Tools.execute(user, name, input, opts)

  defp ok!(user, name, input, opts \\ []) do
    assert {:ok, result} = run(user, name, input, opts)
    Jason.encode!(result)
    result
  end

  # --- definitions/0 -------------------------------------------------------

  test "definitions/0 lists the seven tools with a name, description and object input schema" do
    definitions = Tools.definitions()

    assert Enum.map(definitions, & &1["name"]) == @tool_names
    assert Tools.definitions() == definitions

    for definition <- definitions do
      assert Map.keys(definition) |> Enum.sort() == ["description", "input_schema", "name"]
      assert is_binary(definition["description"]) and definition["description"] != ""

      schema = definition["input_schema"]
      assert schema["type"] == "object"
      assert schema["additionalProperties"] == false
      assert is_map(schema["properties"])
      assert is_list(schema["required"])
      assert Enum.all?(schema["required"], &Map.has_key?(schema["properties"], &1))
    end

    Jason.encode!(definitions)
  end

  # --- One test per tool ---------------------------------------------------

  test "search_transactions returns the transactions, total count and cash/cards summary", %{
    a: a
  } do
    seed_a(a)

    result = ok!(a, "search_transactions", %{"limit" => 2})

    assert result["total_count"] == 3
    assert [first, second] = result["transactions"]

    assert first == %{
             "date" => "2026-02-05",
             "description" => "PADARIA ALFA",
             "amount" => "-40.00",
             "account" => "Conta Alfa",
             "category" => "Mercado Alfa"
           }

    assert second["description"] == "SALARIO ALFA"
    assert second["category"] == nil

    assert %{"cash" => cash, "cards" => cards} = result["summary"]
    assert cash == %{"income" => "3000.00", "expenses" => "65.00", "count" => 3}
    assert cards == %{"income" => "0", "expenses" => "0", "count" => 0}
  end

  test "search_transactions filters by date range, description, category and account name", %{
    a: a
  } do
    seeds = seed_a(a)

    other =
      Tenancy.acting_as(a, fn -> account_fixture(%{user: a, name: "Poupança Alfa"}) end)

    Tenancy.acting_as(a, fn ->
      transaction_fixture(%{
        user: a,
        account_id: other.id,
        category_id: seeds.food.id,
        description: "FEIRA ALFA",
        amount: "-10.00",
        date: ~D[2026-02-06]
      })
    end)

    descriptions = fn input ->
      a
      |> ok!("search_transactions", input)
      |> Map.fetch!("transactions")
      |> Enum.map(& &1["description"])
    end

    assert descriptions.(%{"date_from" => "2026-02-01", "date_to" => "2026-02-05"}) ==
             ["PADARIA ALFA", "SALARIO ALFA"]

    assert descriptions.(%{"date_from" => "2026-02-02"}) == ["FEIRA ALFA", "PADARIA ALFA"]
    assert descriptions.(%{"date_to" => "2026-01-31"}) == ["UBER ALFA"]
    assert descriptions.(%{"search" => "padaria"}) == ["PADARIA ALFA"]
    assert descriptions.(%{"category" => "mercado alfa"}) == ["FEIRA ALFA", "PADARIA ALFA"]
    assert descriptions.(%{"account" => "Poupança Alfa"}) == ["FEIRA ALFA"]
    assert descriptions.(%{"type" => "income"}) == ["SALARIO ALFA"]

    assert descriptions.(%{"type" => "expense", "account" => "Conta Alfa"}) ==
             ["PADARIA ALFA", "UBER ALFA"]

    result = ok!(a, "search_transactions", %{"category" => "Mercado Alfa"})
    assert result["total_count"] == 2
    assert result["summary"]["cash"]["expenses"] == "50.00"
  end

  test "category_history returns each month's category expense totals", %{a: a} do
    seed_a(a)

    assert %{"months" => months} = ok!(a, "category_history", %{"months" => 24})

    assert months == [
             %{
               "year" => 2026,
               "month" => 1,
               "categories" => [%{"name" => "Transporte Alfa", "total" => "25.00"}]
             },
             %{
               "year" => 2026,
               "month" => 2,
               "categories" => [%{"name" => "Mercado Alfa", "total" => "40.00"}]
             }
           ]

    assert %{"months" => [%{"month" => 2}]} = ok!(a, "category_history", %{"months" => 1})
    assert %{"months" => [_, _]} = ok!(a, "category_history", %{})
  end

  test "month_breakdown returns category rows with name, type and total", %{a: a} do
    seed_a(a)

    assert %{"year" => 2026, "month" => 2, "categories" => rows} =
             ok!(a, "month_breakdown", %{"year" => 2026, "month" => 2})

    assert rows == [%{"name" => "Mercado Alfa", "type" => "variable", "total" => "40.00"}]

    assert %{"categories" => []} = ok!(a, "month_breakdown", %{"year" => 2025, "month" => 2})
  end

  test "month_breakdown opens a reconciled card bill into purchase categories", %{a: a} do
    %{checking: checking, food: food, transport: transport} = seed_a(a)

    Tenancy.acting_as(a, fn ->
      category_fixture(%{user: a, name: "Cartão de Crédito", slug: "cartao-de-credito"})
      card = account_fixture(%{user: a, name: "Cartão Alfa", is_credit_card: true})

      statement =
        CreditCardsFixtures.statement_fixture(%{
          user: a,
          account: card,
          total_a_pagar: Decimal.new("1000.00")
        })

      for {category, amount} <- [{food, "-600.00"}, {transport, "-300.00"}] do
        transaction_fixture(%{
          user: a,
          account_id: card.id,
          category_id: category.id,
          amount: amount,
          date: ~D[2026-01-20],
          import_batch_id: statement.id
        })
      end

      payment =
        transaction_fixture(%{
          user: a,
          account_id: checking.id,
          description: "PAGTO FATURA",
          amount: "-1000.00",
          date: ~D[2026-02-10]
        })

      {:ok, _} = CreditCards.link_payment(a, statement, payment.id)
    end)

    %{"categories" => rows} = ok!(a, "month_breakdown", %{"year" => 2026, "month" => 2})
    totals = Map.new(rows, &{&1["name"], &1["total"]})

    # 40 cash + 600 from the bill
    assert totals["Mercado Alfa"] == "640.00"
    assert totals["Transporte Alfa"] == "300.00"
    assert totals["Cartão de Crédito (não detalhado)"] == "100.00"
    assert map_size(totals) == 3
  end

  test "recurring_items returns label, day, amount, flags and category name", %{a: a} do
    category = Tenancy.acting_as(a, fn -> category_fixture(%{user: a, name: "Moradia Alfa"}) end)

    recurring_item_fixture(%{
      user: a,
      category_id: category.id,
      label: "Aluguel Alfa",
      day_of_month: 10,
      amount: "-1500.00"
    })

    assert %{"items" => [item]} = ok!(a, "recurring_items", %{})

    assert item == %{
             "label" => "Aluguel Alfa",
             "day_of_month" => 10,
             "amount" => "-1500.00",
             "active" => true,
             "is_salary" => false,
             "category" => "Moradia Alfa"
           }
  end

  test "installments returns the plan, parcels left, debt left and interest rate", %{a: a} do
    month = Date.beginning_of_month(Date.utc_today())

    Tenancy.acting_as(a, fn ->
      {:ok, _} =
        Installments.create_installment_group(a, %{
          description_pattern: "GELADEIRA ALFA",
          installments: 4,
          start_date: month,
          total_amount: "400.00",
          commitment_type: "financing",
          institution: "Financeira Sigilosa",
          interest_rate: "1.5"
        })

      {:ok, _} =
        Installments.create_installment_group(a, %{
          description_pattern: "TV ALFA",
          installments: 2,
          start_date: Date.shift(month, month: -1),
          total_amount: "200.00"
        })
    end)

    assert %{"groups" => groups} = ok!(a, "installments", %{})
    by_pattern = Map.new(groups, &{&1["description_pattern"], &1})

    assert by_pattern["GELADEIRA ALFA"] == %{
             "description_pattern" => "GELADEIRA ALFA",
             "commitment_type" => "financing",
             "installments" => 4,
             "total_amount" => "400.00",
             "parcel_value" => "100.00",
             "remaining_parcels" => 4,
             "remaining_debt" => "400.00",
             "interest_rate" => "1.5000",
             "start_date" => Date.to_iso8601(month),
             "last_installment_date" => month |> Date.shift(month: 3) |> Date.to_iso8601()
           }

    tv = by_pattern["TV ALFA"]
    assert tv["commitment_type"] == "credit_card"
    assert tv["remaining_parcels"] == 1
    assert tv["remaining_debt"] == "100.00"
    assert tv["interest_rate"] == nil
    refute inspect(groups) =~ "Financeira Sigilosa"
  end

  test "forecast returns the starting balance and the occurrences with balance after", %{a: a} do
    today = Date.utc_today()

    Tenancy.acting_as(a, fn ->
      account_fixture(%{user: a, name: "Conta Alfa", balance: "1000"})
    end)

    recurring_item_fixture(%{
      user: a,
      label: "Academia Alfa",
      day_of_month: today.day,
      amount: "-100.00"
    })

    result = ok!(a, "forecast", %{"horizon_days" => 40}, today: today)

    assert result["starting_balance"] == "1000"
    assert result["zero_date"] == nil
    assert result["shortfall_until_salary"] == nil

    assert [first | _] = result["occurrences"]

    assert first == %{
             "date" => Date.to_iso8601(today),
             "label" => "Academia Alfa",
             "amount" => "-100.00",
             "balance_after" => "900.00"
           }

    assert length(result["occurrences"]) == 2

    # The default horizon is the forecast's own, longer than any request.
    default = ok!(a, "forecast", %{}, today: today)
    assert length(default["occurrences"]) > 2
    assert length(default["occurrences"]) <= 100
  end

  test "forecast reports zero_date and shortfall_until_salary", %{a: a} do
    today = Date.utc_today()
    salary_day = if today.day == 1, do: 2, else: 1

    Tenancy.acting_as(a, fn -> account_fixture(%{user: a, name: "Conta Alfa", balance: "100"}) end)

    recurring_item_fixture(%{
      user: a,
      label: "Aluguel Alfa",
      day_of_month: today.day,
      amount: "-500.00"
    })

    salary =
      recurring_item_fixture(%{
        user: a,
        label: "Salario Alfa",
        day_of_month: salary_day,
        amount: "3000.00"
      })

    {:ok, _} = Tenancy.acting_as(a, fn -> CashLens.Forecast.set_as_salary(a, salary) end)

    result = ok!(a, "forecast", %{"horizon_days" => 60}, today: today)

    assert result["zero_date"] == Date.to_iso8601(today)

    assert %{"amount" => "400.00", "salary_date" => salary_date, "low_date" => low_date} =
             result["shortfall_until_salary"]

    assert low_date == Date.to_iso8601(today)
    assert Date.compare(Date.from_iso8601!(salary_date), today) == :gt
  end

  test "list_accounts returns each open account's name and latest balance", %{a: a} do
    Tenancy.acting_as(a, fn ->
      with_balance = account_fixture(%{user: a, name: "Conta Alfa"})
      account_fixture(%{user: a, name: "Sem Saldo Alfa"})
      account_fixture(%{user: a, name: "Fechada Alfa", is_closed: true})

      for {month, final} <- [{1, "10.00"}, {2, "250.00"}] do
        Accounting.create_balance(a, %{
          account_id: with_balance.id,
          year: 2026,
          month: month,
          balance: final,
          final_balance: final,
          initial_balance: "0",
          income: "0",
          expenses: "0"
        })
      end
    end)

    assert %{"accounts" => accounts} = ok!(a, "list_accounts", %{})

    assert Enum.sort_by(accounts, & &1["name"]) == [
             %{"name" => "Conta Alfa", "balance" => "250.00"},
             %{"name" => "Sem Saldo Alfa", "balance" => nil}
           ]
  end

  # --- Cross-cutting guarantees -------------------------------------------

  test "every tool scopes to the calling user", %{a: a, b: b} do
    seed_a(a)
    %{account: b_account, category: b_category} = seed_b(b)

    # Run while the process is pinned to B: the tool still acts only for A.
    Tenancy.acting_as(b, fn ->
      for {name, input} <- @valid_inputs do
        encoded = a |> ok!(name, input) |> Jason.encode!()

        for marker <- ["Bete", "BETE", "777.77", "66.66", "999.99", "5555.55"] do
          refute encoded =~ marker, "#{name} leaked #{marker}: #{encoded}"
        end
      end
    end)

    assert {:error, %{"error" => _}} =
             run(a, "search_transactions", %{"account" => b_account.name})

    assert {:error, %{"error" => _}} =
             run(a, "search_transactions", %{"category" => b_category.name})

    # B still sees its own data.
    assert %{"total_count" => 1} = ok!(b, "search_transactions", %{})
  end

  test "invalid tool calls return an error map instead of raising", %{a: a} do
    invalid = [
      {"drop_tables", %{}},
      {"month_breakdown", "year=2026"},
      {"month_breakdown", nil},
      {"month_breakdown", %{"month" => 2}},
      {"month_breakdown", %{"year" => 2026, "month" => 2, "sql" => "DELETE FROM accounts"}},
      {"month_breakdown", %{"year" => 2026, "month" => 13}},
      {"month_breakdown", %{"year" => "2026", "month" => 2}},
      {"search_transactions", %{"date_from" => "yesterday"}},
      {"search_transactions", %{"date_to" => 20_260_101}},
      {"search_transactions", %{"limit" => 0}},
      {"search_transactions", %{"limit" => 101}},
      {"search_transactions", %{"type" => "transfer"}},
      {"search_transactions", %{"search" => 42}},
      {"search_transactions", %{"sort_order" => "asc"}},
      {"search_transactions", %{"category" => "No Such Category"}},
      {"category_history", %{"months" => 25}},
      {"forecast", %{"horizon_days" => 121}},
      {"list_accounts", %{"bank" => true}},
      {nil, %{}}
    ]

    for {name, input} <- invalid do
      assert {:error, %{"error" => message}} = run(a, name, input),
             "expected an error for #{inspect({name, input})}"

      assert is_binary(message) and message != ""
    end

    assert {:error, %{"error" => message}} = run(a, "month_breakdown", %{"month" => 2})
    assert message =~ "year"
  end

  @tag :capture_log
  test "an exception inside a context function becomes an error map", %{a: a} do
    # Valid input never makes a context function raise, so force a raise with a
    # user map the context functions reject (they match on %User{}).
    assert {:error, %{"error" => message}} =
             Tools.execute(%{id: a.id}, "list_accounts", %{})

    assert message =~ "list_accounts"
  end

  test "running every tool writes nothing", %{a: a} do
    seed_a(a)

    # An open account with no balance row for the current month: healing would
    # rebuild it.
    Tenancy.acting_as(a, fn -> account_fixture(%{user: a, name: "Sem Saldo Alfa"}) end)

    counts = fn ->
      Tenancy.acting_as(a, fn ->
        Map.new(Ownership.domain_schemas(), &{&1, Repo.aggregate(&1, :count)})
      end)
    end

    before = counts.()

    for {name, input} <- @valid_inputs, do: ok!(a, name, input)

    assert counts.() == before

    # The scenario is real: a healing read would have written balance rows.
    Tenancy.acting_as(a, fn -> Accounting.list_latest_balances(a) end)
    assert counts.()[CashLens.Accounting.Balance] > before[CashLens.Accounting.Balance]

    # No tool takes SQL or any free-form query key.
    for %{"input_schema" => %{"properties" => properties}} <- Tools.definitions(),
        key <- Map.keys(properties) do
      refute key in ["sql", "query", "where", "order_by", "sort_order", "fragment"]
    end
  end

  test "list_accounts returns only name and balance", %{a: a} do
    seed_a(a)

    assert %{"accounts" => [account]} = ok!(a, "list_accounts", %{})
    assert Map.keys(account) |> Enum.sort() == ["balance", "name"]

    for {name, input} <- @valid_inputs do
      encoded = a |> ok!(name, input) |> Jason.encode!()
      refute encoded =~ "Banco Sigiloso", "#{name} leaked the bank name"
      refute encoded =~ "account_id"
      refute encoded =~ "user_id"
      refute encoded =~ "some color"
      refute encoded =~ "some icon"
    end
  end
end
