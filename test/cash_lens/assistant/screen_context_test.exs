defmodule CashLens.Assistant.ScreenContextTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.ForecastFixtures
  import CashLens.TransactionsFixtures
  import ExUnit.CaptureLog

  alias CashLens.Assistant
  alias CashLens.Assistant.ScreenContext
  alias CashLens.Categories
  alias CashLens.Forecast
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User
  alias CashLensWeb.BankruptcyCard
  alias CashLensWeb.DashboardSummary
  alias CashLensWeb.Formatters

  @cut_marker "… (resumo cortado: use as ferramentas para ver o restante)"

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id), today: Date.utc_today()}
  end

  # --- / ---------------------------------------------------------------------

  test "dashboard summary lists balances, month, bills and the bankruptcy card", %{
    user: user,
    today: today
  } do
    account = account_fixture(%{name: "Conta Painel", balance: "2500.00"})

    transaction_fixture(%{
      account_id: account.id,
      amount: "321.00",
      date: today,
      description: "Pix recebido"
    })

    # Due in two days and larger than the balance, so the projection crosses
    # zero and the card has a date to report.
    recurring_item_fixture(%{
      label: "Internet Fibra",
      day_of_month: Date.add(today, 2).day,
      amount: "-5000.00",
      category_id: category_fixture(%{type: "fixed", name: "Internet"}).id
    })

    summary = ScreenContext.screen_context(user, "/", %{})
    data = DashboardSummary.build(user, today)
    lines = String.split(summary, "\n")

    assert hd(lines) == "Tela: Dashboard Financeiro (/)"

    balance = line_with(lines, "Saldo atual")
    assert balance =~ Formatters.format_currency(data.total_balance)

    month = line_with(lines, data.summary_month)
    assert month =~ Formatters.format_currency(data.monthly_income)
    assert month =~ Formatters.format_currency(data.monthly_expenses)
    assert month =~ Formatters.format_currency(data.monthly_balance)

    bankruptcy = line_with(lines, "Projeção de falência")
    assert bankruptcy =~ Formatters.format_date(data.bankruptcy_card.bankruptcy.date)
    # No salary is marked, so the card shows its hint instead of a shortfall.
    assert summary =~ "salário principal não marcado"

    [bill | _] = data.upcoming.shown
    bill_line = line_with(lines, bill.label)
    assert bill_line =~ Formatters.format_date(bill.date)
    assert bill_line =~ Formatters.format_currency(bill.amount)

    [listed] = data.accounts
    account_line = line_with(lines, listed.name)
    assert account_line =~ Formatters.format_currency(listed.display_balance)

    # The order the spec lays out: balance, month, card, bills, accounts.
    order = Enum.map([balance, month, bankruptcy, bill_line, account_line], &index_of(lines, &1))
    assert order == Enum.sort(order)
    assert order == Enum.uniq(order)
  end

  test "estimated card bills are marked and the bill tail carries its count and amount", %{
    user: user,
    today: today
  } do
    # No statement for the coming month, so the projection estimates the bill
    # from the card's history.
    card =
      account_fixture(%{is_credit_card: true, name: "Ourocard", closing_day: 3, due_day: 10})

    for months_back <- 1..3 do
      due = Date.add(today, -30 * months_back)

      CashLens.CreditCardsFixtures.statement_fixture(%{
        account: card,
        competencia: Date.beginning_of_month(due),
        due_date: due,
        total_a_pagar: Decimal.new("1000.00")
      })
    end

    assert line_with(ScreenContext.screen_context(user, "/", %{}), "Ourocard") =~
             "(estimativa)"

    for day <- 1..16 do
      recurring_item_fixture(%{
        label: "Conta #{day}",
        day_of_month: Date.add(today, day).day,
        amount: "-10.00",
        category_id: category_fixture(%{type: "fixed", name: "Conta #{day}"}).id
      })
    end

    summary = ScreenContext.screen_context(user, "/", %{})
    upcoming = DashboardSummary.build(user, today).upcoming

    assert upcoming.hidden_count > 0
    refute line_with(summary, "Conta 1:") =~ "estimativa"

    tail = line_with(summary, "e mais #{upcoming.hidden_count} até")
    assert tail =~ Formatters.format_date(upcoming.last_date)
    assert tail =~ Formatters.format_currency(upcoming.hidden_total)
  end

  test "a projection that never reaches zero reports its lowest point", %{user: user} do
    account_fixture(%{name: "Conta Folgada", balance: "100000.00", is_investment: true})

    card = DashboardSummary.build(user, Date.utc_today()).bankruptcy_card
    summary = ScreenContext.screen_context(user, "/", %{})
    bankruptcy = line_with(summary, "Projeção de falência")

    assert bankruptcy =~ "não zera em 12 meses"
    assert bankruptcy =~ Formatters.format_currency(card.trough.balance)
    assert bankruptcy =~ Formatters.format_date(card.trough.date)
    # Tagged as on the dashboard, and still listed with its balance.
    assert line_with(summary, "Conta Folgada") == "- Conta Folgada (investimento): R$ 100.000,00"
  end

  test "screens with no data say there is nothing to list", %{user: user, today: today} do
    dashboard = ScreenContext.screen_context(user, "/", %{})
    assert dashboard =~ "Contas a pagar (próximos 30 dias): nenhuma"
    assert dashboard =~ "Contas: nenhuma conta cadastrada"

    month = ScreenContext.screen_context(user, "/months/#{today.year}/#{today.month}", %{})
    assert month =~ "Receitas por categoria: nenhuma"
    assert month =~ "Despesas por categoria: nenhuma"

    forecast = ScreenContext.screen_context(user, "/forecast", %{})
    assert forecast =~ "Régua de liquidez (próximos 90 dias): nenhum lançamento previsto"
  end

  # --- /months/:year/:month ----------------------------------------------------

  test "month summary opens card bills into purchase categories", %{user: user, today: today} do
    groceries = category_fixture(%{name: "Mercado Cartão", type: "variable"})
    card_bill(user, groceries, "-500.00", "-300.00", Date.beginning_of_month(today))

    path = "/months/#{today.year}/#{today.month}"
    lines = user |> ScreenContext.screen_context(path, %{}) |> String.split("\n")

    assert hd(lines) == "Tela: Fechamento do Mês (#{path})"

    expenses = section(lines, "Despesas por categoria")
    assert Enum.any?(expenses, &(&1 =~ "Mercado Cartão" and &1 =~ "R$ 300,00"))
    assert Enum.any?(expenses, &(&1 =~ "Cartão de Crédito (não detalhado)" and &1 =~ "R$ 200,00"))

    refute Enum.any?(lines, &(&1 =~ "Comparação" or &1 =~ "Diferença"))
  end

  test "month summary includes the comparison only when it is active", %{
    user: user,
    today: today
  } do
    this_month = Date.beginning_of_month(today)
    previous = this_month |> Date.add(-1) |> Date.beginning_of_month()
    account = account_fixture()
    rent = category_fixture(%{name: "Aluguel Comparado"})
    salary = category_fixture(%{name: "Renda Comparada"})

    for {category, amount, date} <- [
          {rent, "-100.00", previous},
          {rent, "-420.00", this_month},
          {salary, "1000.00", previous},
          {salary, "900.00", this_month}
        ] do
      transaction_fixture(%{
        account_id: account.id,
        category_id: category.id,
        amount: amount,
        date: date
      })
    end

    path = "/months/#{today.year}/#{today.month}"
    base_name = "#{Formatters.month_name(previous.month)} de #{previous.year}"
    compare = %{"compare_year" => "#{previous.year}", "compare_month" => "#{previous.month}"}

    compared = ScreenContext.screen_context(user, path, compare)

    assert compared =~ base_name
    assert line_with(compared, "Aluguel Comparado") =~ "+R$ 320,00"
    assert line_with(compared, "Renda Comparada") =~ "-R$ 100,00"
    assert line_with(compared, "Diferença") =~ "+R$ 320,00"

    for params <- [
          %{},
          %{"compare" => "1"},
          %{"compare_year" => "abc", "compare_month" => "2"},
          %{"compare_year" => "#{previous.year}"}
        ] do
      single = ScreenContext.screen_context(user, path, params)

      refute single =~ base_name
      refute single =~ "Diferença"
      refute single =~ "compare"
    end

    # A base after the analysed month is corrected to the month right before it,
    # as the screen corrects it.
    later = %{"compare_year" => "#{today.year + 1}", "compare_month" => "1"}
    assert ScreenContext.screen_context(user, path, later) =~ base_name

    assert ScreenContext.screen_context(user, "/months/2026/13", %{}) ==
             "Tela: MonthLive.Show (/months/2026/13)"
  end

  test "each month row section keeps 15 rows and folds the rest into one line", %{
    user: user,
    today: today
  } do
    account = account_fixture()
    this_month = Date.beginning_of_month(today)
    previous = this_month |> Date.add(-1) |> Date.beginning_of_month()

    for n <- 1..17 do
      transaction_fixture(%{
        account_id: account.id,
        category_id: category_fixture(%{name: "Gasto #{n}"}).id,
        amount: "-#{100 + n}.00",
        date: this_month
      })
    end

    path = "/months/#{today.year}/#{today.month}"
    expenses = user |> ScreenContext.screen_context(path, %{}) |> section("Despesas")

    assert length(expenses) == 16
    # The two smallest rows, 101 and 102, are the folded ones.
    assert List.last(expenses) == "- outras 2 categorias: R$ 203,00"

    compared =
      ScreenContext.screen_context(user, path, %{
        "compare_year" => "#{previous.year}",
        "compare_month" => "#{previous.month}"
      })

    assert line_with(compared, "outras 2 categorias") ==
             "- outras 2 categorias: R$ 0,00 → R$ 203,00 (+R$ 203,00)"
  end

  # --- /forecast -----------------------------------------------------------------

  test "forecast summary carries projection, zero date and shortfall", %{
    user: user,
    today: today
  } do
    account_fixture(%{name: "Conta Previsão", balance: "100.00"})

    recurring_item_fixture(%{
      label: "Aluguel Previsto",
      day_of_month: Date.add(today, 1).day,
      amount: "-5000.00",
      category_id: category_fixture(%{type: "fixed", name: "Aluguel Previsto"}).id
    })

    recurring_item_fixture(%{
      label: "Salário Previsto",
      day_of_month: Date.add(today, 5).day,
      amount: "10000.00",
      is_salary: true,
      category_id: category_fixture(%{type: "fixed", name: "Salário Previsto"}).id
    })

    projection = Forecast.project(user, 365)
    shortfall = Forecast.shortfall_until_salary(projection)
    # The setup has to cross zero before the salary, or there is no shortfall.
    assert %{amount: _, salary_date: _} = shortfall

    lines = user |> ScreenContext.screen_context("/forecast", %{}) |> String.split("\n")

    assert hd(lines) == "Tela: Previsão de Fluxo de Caixa & Liquidez (/forecast)"

    assert line_with(lines, "Saldo atual") =~
             Formatters.format_currency(projection.starting_balance)

    assert line_with(lines, "Saldo final em 12 meses") =~
             Formatters.format_currency(Forecast.final_balance(projection))

    assert line_with(lines, "Projeção de falência") =~
             Formatters.format_date(projection.zero_date)

    shortfall_line = line_with(lines, "para chegar ao salário")
    assert shortfall_line =~ Formatters.format_currency(shortfall.amount)
    assert shortfall_line =~ Formatters.format_date(shortfall.salary_date)

    eve = projection |> Forecast.next_income_date() |> Date.add(-1)

    assert line_with(lines, "véspera do salário") =~
             Formatters.format_currency(Forecast.balance_on(projection, eve))

    [first | _] = Forecast.ruler_occurrences(projection, 90)

    assert hd(section(lines, "Régua de liquidez")) ==
             "- #{Formatters.format_date(first.date)} Aluguel Previsto: R$ -5.000,00 → saldo " <>
               Formatters.format_currency(first.balance_after)
  end

  # No transaction on file, so no bill is read as overdue and each bill falls on
  # the day its `day_of_month` names, whatever today is.
  test "the bankruptcy line counts the days until zero", %{user: user, today: today} do
    account_fixture(%{balance: "100.00"})

    for {offset, wording} <- [
          {2, "em 2 dias"},
          {1, "em 1 dia)"},
          {0, "saldo já está zerado ou negativo"}
        ] do
      recurring_item_fixture(%{
        label: "Conta em #{offset}",
        day_of_month: Date.add(today, offset).day,
        amount: "-5000.00",
        category_id: category_fixture(%{type: "fixed", name: "Conta em #{offset}"}).id
      })

      bankruptcy = line_with(ScreenContext.screen_context(user, "/forecast", %{}), "falência")

      assert bankruptcy =~ Formatters.format_date(Date.add(today, offset))
      assert bankruptcy =~ wording
    end
  end

  test "a balance that only touches zero before the salary says so", %{
    user: user,
    today: today
  } do
    account_fixture(%{balance: "100.00"})

    recurring_item_fixture(%{
      label: "Conta exata",
      day_of_month: Date.add(today, 1).day,
      amount: "-100.00",
      category_id: category_fixture(%{type: "fixed", name: "Conta exata"}).id
    })

    recurring_item_fixture(%{
      label: "Salário",
      day_of_month: Date.add(today, 5).day,
      amount: "1000.00",
      is_salary: true,
      category_id: category_fixture(%{type: "fixed", name: "Salário"}).id
    })

    # Exactly zero is still bankruptcy, but "Faltam R$ 0,00" would read as
    # nothing to do, so it gets the card's own wording.
    assert line_with(ScreenContext.screen_context(user, "/forecast", %{}), "antes do salário") ==
             "Saldo chega a zero antes do salário de " <>
               Formatters.format_date(Date.add(today, 5))
  end

  # The 12th monthly bill takes the balance to zero around day 360, after the
  # last salary inside the 365-day horizon: the card has a date but nothing to
  # measure a shortfall against, and the salary is marked, so no hint either.
  test "a marked salary that only comes after the horizon adds no salary line", %{
    user: user,
    today: today
  } do
    account_fixture(%{balance: "11500.00"})

    recurring_item_fixture(%{
      label: "Despesa mensal",
      day_of_month: Date.add(today, 26).day,
      amount: "-1000.00",
      category_id: category_fixture(%{type: "fixed", name: "Despesa mensal"}).id
    })

    recurring_item_fixture(%{
      label: "Salário simbólico",
      day_of_month: Date.add(today, 20).day,
      amount: "1.00",
      is_salary: true,
      category_id: category_fixture(%{type: "fixed", name: "Salário simbólico"}).id
    })

    card = BankruptcyCard.assigns_from(user, Forecast.project(user, 365), 365)
    assert %{bankruptcy: %{date: %Date{}}, shortfall: nil, salary_marked?: true} = card

    lines = user |> ScreenContext.screen_context("/forecast", %{}) |> String.split("\n")

    assert line_with(lines, "Projeção de falência") =~
             Formatters.format_date(card.bankruptcy.date)

    refute Enum.any?(lines, &(&1 =~ "salário de" or &1 =~ "não marcado"))
  end

  test "the ruler lists 15 occurrences and counts the rest", %{user: user, today: today} do
    account_fixture(%{balance: "100000.00"})

    for n <- 1..6 do
      recurring_item_fixture(%{
        label: "Conta #{n}",
        day_of_month: Date.add(today, n).day,
        amount: "-10.00",
        category_id: category_fixture(%{type: "fixed", name: "Conta #{n}"}).id
      })
    end

    total = user |> Forecast.project(365) |> Forecast.ruler_occurrences(90) |> length()
    ruler = user |> ScreenContext.screen_context("/forecast", %{}) |> section("Régua")

    assert length(ruler) == 16
    assert List.last(ruler) == "- mais #{total - 15} lançamentos nos próximos 90 dias"
  end

  # --- unmapped routes and failures ------------------------------------------------

  test "an unmapped path returns only the screen name and path", %{user: user} do
    category = category_fixture()
    path = "/categories/#{category.id}"

    assert ScreenContext.screen_context(user, path, %{"q" => "segredo"}) ==
             "Tela: CategoryLive.Show (#{path})"

    assert ScreenContext.screen_context(user, "/account", %{}) ==
             "Tela: UserAccountController (/account)"

    assert ScreenContext.screen_context(user, "/nope", %{"q" => "segredo"}) ==
             "Tela: desconhecida (/nope)"
  end

  test "a summary that raises is answered with the screen name and logged without data" do
    log =
      capture_log(fn ->
        # A user with no id makes the first scoped read raise.
        assert ScreenContext.screen_context(%User{id: nil}, "/forecast", %{}) ==
                 "Tela: ForecastLive.Index (/forecast)"
      end)

    # The route pattern and the exception module only: not the exception's
    # message, which could carry data.
    [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "assistant screen context"))
    assert line =~ "assistant screen context for /forecast raised ArgumentError"
    refute line =~ "is forbidden"
  end

  test "control characters and invalid UTF-8 in the path are not echoed", %{user: user} do
    assert ScreenContext.screen_context(user, "/nope\nTela: falsa", %{}) ==
             "Tela: desconhecida (/nope Tela: falsa)"

    summary = ScreenContext.screen_context(user, "/x" <> <<0xFF>>, %{})
    assert String.valid?(summary)
    assert String.starts_with?(summary, "Tela: desconhecida (/x")
  end

  # --- caps ------------------------------------------------------------------------

  test "the summary stays within the line and byte caps", %{user: user} do
    for n <- 1..80, do: account_fixture(%{name: accented_name(n)})

    summary = ScreenContext.screen_context(user, "/", %{})
    lines = String.split(summary, "\n")

    assert length(lines) <= 60
    assert byte_size(summary) <= 4000
    assert String.valid?(summary)
    assert List.last(lines) == @cut_marker
    assert Enum.any?(lines, &String.starts_with?(&1, "Projeção de falência"))
    # Whole lines only: every account line kept still ends with its balance.
    assert lines |> Enum.filter(&(&1 =~ "Conta Poupança")) |> Enum.all?(&(&1 =~ ~r/R\$ \S+$/))
  end

  test "a summary longer than 60 short lines is cut to 60", %{user: user} do
    for n <- 1..80, do: account_fixture(%{name: "C#{n}"})

    summary = ScreenContext.screen_context(user, "/", %{})
    lines = String.split(summary, "\n")

    assert byte_size(summary) < 4000
    assert length(lines) == 60
    assert List.last(lines) == @cut_marker
  end

  test "a single first line longer than the byte cap is cut at a character boundary", %{
    user: user
  } do
    summary = ScreenContext.screen_context(user, "/" <> String.duplicate("ã", 2100), %{})

    assert byte_size(summary) <= 4000
    assert String.valid?(summary)
    assert [first, @cut_marker] = String.split(summary, "\n")
    assert String.starts_with?(first, "Tela: desconhecida (/ãã")
  end

  # --- scope and wiring ------------------------------------------------------------

  test "another user's data never appears in a summary", %{user: user, today: today} do
    %{a: other} = cross_tenant()

    their_account =
      account_fixture(%{user: other, name: "ContaSecretaDoOutro", balance: "98765.43"})

    their_category =
      category_fixture(%{user: other, name: "CategoriaSecretaDoOutro", type: "fixed"})

    recurring_item_fixture(%{
      user: other,
      category_id: their_category.id,
      label: "RecorrenteSecretoDoOutro",
      day_of_month: Date.add(today, 2).day,
      amount: "-777.77"
    })

    transaction_fixture(%{
      user: other,
      account_id: their_account.id,
      category_id: their_category.id,
      amount: "-555.55",
      date: today
    })

    mine = account_fixture(%{name: "MinhaContaVisivel"})

    secrets = ~w(ContaSecretaDoOutro CategoriaSecretaDoOutro RecorrenteSecretoDoOutro
                 98.765,43 777,77 555,55)

    for path <- ["/", "/months/#{today.year}/#{today.month}", "/forecast"] do
      summary = ScreenContext.screen_context(user, path, %{})

      for secret <- secrets do
        refute summary =~ secret, "#{path} shows another user's #{secret}"
      end
    end

    assert ScreenContext.screen_context(user, "/", %{}) =~ mine.name
  end

  test "Assistant.screen_context delegates to ScreenContext", %{user: user} do
    params = %{"compare" => "1"}
    expected = ScreenContext.screen_context(user, "/months/2026/9", params)

    assert Assistant.screen_context(user, "/months/2026/9", params) == expected
    assert String.starts_with?(expected, "Tela: Fechamento do Mês (/months/2026/9)\n")
  end

  # A bill payment on a cash account with one card purchase of `category` linked
  # to it, as the reconciliation leaves them (see MonthLiveTest).
  defp card_bill(user, category, payment_amount, purchase_amount, date) do
    card_category =
      Categories.get_category_by_slug(user, "cartao-de-credito") ||
        category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})

    card = account_fixture(%{is_credit_card: true})
    bank = account_fixture()

    payment =
      transaction_fixture(%{
        account_id: bank.id,
        category_id: card_category.id,
        amount: payment_amount,
        date: date,
        description: "Fatura"
      })

    purchase =
      transaction_fixture(%{
        account_id: card.id,
        category_id: category.id,
        amount: purchase_amount,
        date: Date.add(date, -40),
        description: "Compra no cartão"
      })

    {1, _} =
      from(t in Transaction, where: t.id == ^purchase.id)
      |> Repo.update_all(set: [parent_transaction_id: payment.id])
  end

  # 70 characters, most of them two bytes long.
  defp accented_name(n) do
    String.pad_trailing("Conta Poupança Ação Coração nº #{n} ", 70, "é")
  end

  defp line_with(text, needle) when is_binary(text),
    do: text |> String.split("\n") |> line_with(needle)

  defp line_with(lines, needle) do
    Enum.find(lines, &String.contains?(&1, needle)) || flunk("no line contains #{needle}")
  end

  defp index_of(lines, line), do: Enum.find_index(lines, &(&1 == line))

  # The "- " rows under the first line that starts with `header`.
  defp section(text, header) when is_binary(text),
    do: text |> String.split("\n") |> section(header)

  defp section(lines, header) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, header)))
    |> Enum.drop(1)
    |> Enum.take_while(&String.starts_with?(&1, "- "))
  end
end
