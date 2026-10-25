defmodule CashLens.Assistant.ScreenContextScreensTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountingFixtures
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.CreditCardsFixtures
  import CashLens.ForecastFixtures
  import CashLens.TransactionsFixtures
  import ExUnit.CaptureLog

  alias CashLens.Accounting.Balance
  alias CashLens.Assistant.ScreenContext
  alias CashLens.CreditCards
  alias CashLens.CreditCards.Statement
  alias CashLens.Forecast
  alias CashLens.Installments
  alias CashLens.Tenancy
  alias CashLens.Transactions
  alias CashLens.Users.User
  alias CashLensWeb.BalanceLive.BalanceData
  alias CashLensWeb.Formatters
  alias CashLensWeb.InstallmentLive.InstallmentData

  @cut_marker "… (resumo cortado: use as ferramentas para ver o restante)"

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id), today: Date.utc_today()}
  end

  # --- /categories/:id -----------------------------------------------------------

  test "category summary carries the name and its monthly history", %{user: user, today: today} do
    parent = category_fixture(%{name: "Moradia", keywords: "aluguel, condominio"})
    child = category_fixture(%{name: "Condomínio", parent_id: parent.id})
    bank = account_fixture(%{name: "Conta da Casa"})
    card = account_fixture(%{name: "Cartão da Casa", is_credit_card: true})
    this_month = month_start(today, 0)
    two_months_ago = month_start(today, -2)

    for {account, category, amount, date} <- [
          {bank, parent, "-100.00", this_month},
          {bank, child, "-50.00", this_month},
          {bank, parent, "30.00", this_month},
          {card, child, "-70.00", this_month},
          {card, child, "-200.00", Date.add(two_months_ago, 9)},
          # Another category's expense never counts.
          {bank, category_fixture(%{name: "Lazer"}), "-999.00", this_month}
        ] do
      transaction_fixture(%{
        account_id: account.id,
        category_id: category.id,
        amount: amount,
        date: date,
        description: "Lançamento #{amount}"
      })
    end

    path = "/categories/#{parent.id}"
    lines = user |> ScreenContext.screen_context(path, %{}) |> String.split("\n")

    assert Enum.take(lines, 4) == [
             "Tela: Categoria (#{path})",
             "Nome: Moradia",
             "Categoria pai: Principal",
             "Palavras-chave: aluguel, condominio"
           ]

    # Newest first; the subcategory counts, and the empty month in between is
    # left out.
    assert section(lines, "Histórico mensal (últimos 12 meses, inclui subcategorias):") == [
             "- #{month_year(this_month)}: contas saídas R$ 150,00, entradas R$ 30,00; " <>
               "cartões gastos R$ 70,00, créditos R$ 0,00",
             "- #{month_year(two_months_ago)}: cartões gastos R$ 200,00, créditos R$ 0,00"
           ]

    refute Enum.any?(lines, &(&1 =~ month_year(month_start(today, -1))))

    # Those are the figures get_filtered_summary/2 returns for the month.
    figures =
      Transactions.get_filtered_summary(user, %{
        "category_id" => parent.id,
        "date_from" => Date.to_iso8601(this_month),
        "date_to" => Date.to_iso8601(Date.end_of_month(this_month))
      })

    assert {money(figures.cash.expenses), money(figures.cash.income)} == {"R$ 150,00", "R$ 30,00"}
    assert {money(figures.cards.expenses), money(figures.cards.income)} == {"R$ 70,00", "R$ 0,00"}

    child_lines =
      user |> ScreenContext.screen_context("/categories/#{child.id}", %{}) |> String.split("\n")

    assert Enum.slice(child_lines, 1..3) == [
             "Nome: Moradia > Condomínio",
             "Categoria pai: Moradia",
             "Palavras-chave: nenhuma"
           ]

    quiet = category_fixture(%{name: "Sem Uso", keywords: String.duplicate("palavra ", 40)})
    assert String.length(quiet.keywords) > 200

    quiet_lines =
      user |> ScreenContext.screen_context("/categories/#{quiet.id}", %{}) |> String.split("\n")

    assert line_with(quiet_lines, "Palavras-chave:") ==
             "Palavras-chave: " <> String.slice(quiet.keywords, 0, 200)

    assert Enum.take(quiet_lines, -2) == [
             "Histórico mensal (últimos 12 meses, inclui subcategorias):",
             "Sem lançamentos nos últimos 12 meses"
           ]
  end

  # --- /accounts/:id -------------------------------------------------------------

  test "account summary carries the name and latest balance without the bank", %{user: user} do
    account =
      account_fixture(%{
        name: "Conta Salário",
        bank: "BancoMuitoDistinto",
        balance: "1500.00",
        is_investment: true,
        color: "#a1b2c3",
        icon: "icone-distinto",
        parser_type: "bb_csv"
      })

    balance_fixture(%{account_id: account.id, year: 2025, month: 1, final_balance: "10.00"})
    balance_fixture(%{account_id: account.id, year: 2026, month: 3, final_balance: "4321.09"})

    # Another account's newer balance is not this account's latest.
    balance_fixture(%{
      account_id: account_fixture().id,
      year: 2026,
      month: 9,
      final_balance: "777.00"
    })

    path = "/accounts/#{account.id}"
    [first | body] = user |> ScreenContext.screen_context(path, %{}) |> String.split("\n")

    assert first == "Tela: Detalhes da Conta (#{path})"

    assert body == [
             "Nome: Conta Salário",
             "Tipo: conta, investimento",
             "Saldo inicial cadastrado: R$ 1.500,00",
             "Saldo mais recente: R$ 4.321,09 (Março 2026)"
           ]

    text = Enum.join(body, "\n")

    for secret <- ["BancoMuitoDistinto", "a1b2c3", "icone-distinto", "bb_csv", "Banco do Brasil"] do
      refute text =~ secret
    end

    refute text =~ account.id

    card = account_fixture(%{name: "Cartão Antigo", is_credit_card: true, is_closed: true})

    [_first | card_body] =
      user |> ScreenContext.screen_context("/accounts/#{card.id}", %{}) |> String.split("\n")

    assert card_body == [
             "Nome: Cartão Antigo",
             "Tipo: cartão de crédito",
             "Situação: encerrada",
             "Saldo inicial cadastrado: R$ 120,50",
             "Saldo mais recente: nenhum saldo registrado"
           ]

    assert ScreenContext.screen_context(user, "/accounts/abc", %{}) ==
             "Tela: AccountLive.Show (/accounts/abc)"
  end

  # --- /recurring_items ----------------------------------------------------------

  test "recurring items summary lists capped items and the monthly total", %{
    user: user,
    today: today
  } do
    for n <- 1..30 do
      recurring_item_fixture(%{
        label: "Conta Fixa #{n}",
        day_of_month: n,
        amount: if(n == 1, do: "5000.00", else: "-#{n}.00"),
        is_salary: n == 1,
        active: n != 2,
        manually_edited: n == 3,
        category_id: category_fixture(%{type: "fixed", name: "Fixa #{n}"}).id
      })
    end

    for n <- 1..12 do
      {:ok, _group} =
        Installments.create_installment_group(user, %{
          description_pattern: "FINANCIAMENTO #{n}",
          commitment_type: Enum.at(~w(financing consorcio emprestimo), rem(n, 3)),
          installments: 24,
          start_date: month_start(today, -1),
          total_amount: "2400.00"
        })
    end

    items = Forecast.list_recurring_items_with_category(user)
    rows = Forecast.list_commitment_rows(user)
    lines = user |> ScreenContext.screen_context("/recurring_items", %{}) |> String.split("\n")

    assert Enum.take(lines, 3) == [
             "Tela: Contas Recorrentes (/recurring_items)",
             "Comprometido por mês: #{money(Forecast.monthly_committed_total(items))}",
             "Contas (30):"
           ]

    # The active expenses only: 3 + 4 + ... + 30, without the salary or #2.
    assert Forecast.monthly_committed_total(items) == Decimal.new("462.00")

    accounts = section(lines, "Contas (30):")
    assert length(accounts) == 25
    assert line_after(lines, "Contas (30):") == "… mais 5 contas recorrentes"

    assert Enum.take(accounts, 3) == [
             "- Conta Fixa 1 · Fixa 1 · dia 1 · R$ 5.000,00 · salário · detectada",
             "- Conta Fixa 2 · Fixa 2 · dia 2 · R$ -2,00 · desativada · detectada",
             "- Conta Fixa 3 · Fixa 3 · dia 3 · R$ -3,00 · manual"
           ]

    # In the screen's order.
    assert Enum.map(accounts, &label_of/1) == items |> Enum.take(25) |> Enum.map(& &1.label)

    commitments = section(lines, "Parcelados (12):")
    assert length(commitments) == 10
    assert line_after(lines, "Parcelados (12):") == "… mais 2 parcelados"

    [first_row | _] = rows

    assert hd(commitments) ==
             "- #{first_row.label} · #{type_name(first_row.commitment_type)} · " <>
               "dia #{first_row.day_of_month} · #{money(first_row.amount)} · " <>
               "parcela #{first_row.position} de 24 · " <>
               "termina #{Calendar.strftime(first_row.end_date, "%m/%Y")}"

    assert first_row.position == 2

    new = user |> ScreenContext.screen_context("/recurring_items/new", %{}) |> String.split("\n")

    assert Enum.take(new, 3) == [
             "Tela: Contas Recorrentes (/recurring_items/new)",
             "Formulário de nova conta recorrente aberto",
             "Comprometido por mês: R$ 462,00"
           ]

    edited = Enum.find(items, &(&1.label == "Conta Fixa 3"))
    edit_path = "/recurring_items/#{edited.id}/edit"
    edit = user |> ScreenContext.screen_context(edit_path, %{}) |> String.split("\n")

    assert Enum.take(edit, 3) == [
             "Tela: Contas Recorrentes (#{edit_path})",
             "Editando: Conta Fixa 3 · Fixa 3 · dia 3 · R$ -3,00 · manual",
             "Comprometido por mês: R$ 462,00"
           ]

    for id <- ["abc", Ecto.UUID.generate()] do
      assert ScreenContext.screen_context(user, "/recurring_items/#{id}/edit", %{}) ==
               "Tela: RecurringItemLive.Index (/recurring_items/#{id}/edit)"
    end
  end

  test "an empty recurring items screen says so", %{user: user} do
    assert ScreenContext.screen_context(user, "/recurring_items", %{}) ==
             Enum.join(
               [
                 "Tela: Contas Recorrentes (/recurring_items)",
                 "Comprometido por mês: R$ 0,00",
                 "Contas (0): nenhuma",
                 "Parcelados (0): nenhum"
               ],
               "\n"
             )
  end

  # --- /installments -------------------------------------------------------------

  test "installments summary honours whitelisted URL filters", %{user: user, today: today} do
    for n <- 1..20 do
      commitment(user, %{
        description_pattern: "COMPRA PARCELADA #{n}",
        installments: 2 + n,
        total_amount: "#{100 * (2 + n)}.00"
      })
    end

    for n <- 1..5 do
      commitment(user, %{
        description_pattern: "FINANCIAMENTO CASA #{n}",
        commitment_type: "financing",
        institution: "BancoSecreto",
        installments: 120,
        start_date: month_start(today, -2),
        total_amount: "120000.00"
      })
    end

    summary = ScreenContext.screen_context(user, "/installments", %{})
    lines = String.split(summary, "\n")
    data = InstallmentData.load(user, InstallmentData.filters_from_params(%{}))
    month = data.reference_month

    assert Enum.take(lines, 6) == [
             "Tela: Compromissos a Prazo & Dívidas (/installments)",
             "Filtros: tipo todos, status ativos",
             "Compromisso do mês (#{month_year(month)}): #{money(data.month_metrics.total)} " <>
               "(Cartão #{money(data.month_metrics.by_type["credit_card"].amount)}; " <>
               "Financiamento #{money(data.month_metrics.by_type["financing"].amount)})",
             "Saldo devedor consolidado: #{money(data.balance.total)}",
             "Alívio no próximo mês: #{money(data.relief.total)}",
             "Projeção: " <> Enum.map_join(data.projection, " · ", &projected/1)
           ]

    assert length(data.projection) == 10

    listed = section(lines, "Compromissos listados (25):")
    assert length(listed) == 20
    assert line_after(lines, "Compromissos listados (25):") == "… mais 5 compromissos"

    # In the screen's order, each with its parcel, progress, debt and end.
    [group | _] = data.commitments

    assert hd(listed) ==
             "- #{group.description_pattern} · Cartão · " <>
               "parcela #{money(Installments.parcel_value(group))} · " <>
               "#{InstallmentData.progress_count(group)}/#{group.installments} · " <>
               "saldo devedor #{money(group.outstanding)} · " <>
               "termina #{month_year(group.last_installment_date)}"

    assert Enum.map(listed, &label_of/1) ==
             data.commitments |> Enum.take(20) |> Enum.map(& &1.description_pattern)

    financing = ScreenContext.screen_context(user, "/installments", %{"type" => "financing"})
    financing_lines = String.split(financing, "\n")

    assert Enum.at(financing_lines, 1) == "Filtros: tipo Financiamento, status ativos"
    rows = section(financing_lines, "Compromissos listados (5):")
    assert length(rows) == 5
    assert Enum.all?(rows, &(&1 =~ " · Financiamento · "))
    refute financing =~ "COMPRA PARCELADA"

    # Only whitelisted keys and values reach the screen's filters.
    bogus = %{"type" => "bogus", "status" => "x", "q" => ["a"], "foo" => "1"}
    assert ScreenContext.screen_context(user, "/installments", bogus) == summary

    # The search also matches the institution, which is never shown.
    searched =
      ScreenContext.screen_context(user, "/installments", %{
        "q" => "bancosecreto",
        "status" => "all"
      })

    assert Enum.at(String.split(searched, "\n"), 1) ==
             ~s(Filtros: tipo todos, status todos, busca "bancosecreto")

    assert searched =~ "Compromissos listados (5):"

    for text <- [summary, financing, searched], do: refute(text =~ "BancoSecreto")

    finished =
      ScreenContext.screen_context(user, "/installments", %{"status" => "completed"})

    assert finished =~ "Filtros: tipo todos, status concluídos"
    assert finished =~ "Compromissos listados (0): nenhum"
  end

  test "an installments screen without commitments has no per-type amounts", %{user: user} do
    lines = user |> ScreenContext.screen_context("/installments", %{}) |> String.split("\n")
    month = Installments.current_month()

    assert Enum.at(lines, 2) == "Compromisso do mês (#{month_year(month)}): R$ 0,00"
    assert List.last(lines) == "Compromissos listados (0): nenhum"
  end

  # --- /statements ---------------------------------------------------------------

  test "statements summary lists statements per card with lifecycle", %{
    user: user,
    today: today
  } do
    this_month = month_start(today, 0)
    bank = account_fixture(%{name: "Conta Pagadora"})
    alfa = card(%{name: "Alfa"})
    beta = card(%{name: "Beta", closing_day: 1})
    card(%{name: "Gama"})

    open =
      statement_fixture(%{
        account: alfa,
        competencia: this_month,
        due_date: Date.add(this_month, 14),
        total_a_pagar: nil
      })

    closed =
      statement_fixture(%{
        account: alfa,
        competencia: month_start(today, -1),
        due_date: Date.add(today, 3),
        total_a_pagar: Decimal.new("500.00")
      })

    alfa_paid =
      statement_fixture(%{
        account: alfa,
        competencia: month_start(today, -2),
        due_date: Date.add(month_start(today, -2), 9),
        total_a_pagar: Decimal.new("321.00")
      })

    pay(user, bank, alfa_paid, "PAGAMENTO ALFA")

    [beta_current, beta_absorbed | _] =
      for n <- 1..7 do
        statement_fixture(%{
          account: beta,
          competencia: month_start(today, -n),
          due_date: Date.add(month_start(today, -n), 9),
          total_a_pagar: Decimal.new("#{n}00.00")
        })
      end

    {:ok, _} =
      beta_absorbed
      |> Statement.changeset(%{absorbed_by_statement_id: beta_current.id})
      |> Repo.update()

    for n <- 1..17 do
      description =
        if n == 1, do: String.duplicate("Compra muito longa ", 6), else: "Compra #{n}"

      transaction_fixture(%{
        account_id: beta.id,
        import_batch_id: beta_current.id,
        amount: "-#{n}.00",
        date: Date.add(beta_current.competencia, n),
        description: description
      })
    end

    pay(user, bank, beta_current, "PAGAMENTO BETA")

    summary = ScreenContext.screen_context(user, "/statements", %{})
    lines = String.split(summary, "\n")
    metrics = user |> CreditCards.list_statements() |> CreditCards.hub_metrics()

    assert hd(lines) == "Tela: Faturas de Cartão de Crédito (/statements)"

    assert Enum.at(lines, 1) ==
             "Resumo: total a pagar em #{Formatters.month_name(today.month)} " <>
               "#{money(metrics.total_due)}; #{metrics.awaiting_count} faturas aguardando " <>
               "pagamento; próximo vencimento #{date(metrics.next_due.due_date)} " <>
               "(#{money(metrics.next_due.amount)})"

    assert metrics.next_due.due_date == closed.due_date

    beta_state = if today.day > 1, do: "Aguardando fatura", else: "Ainda não fechou"

    assert section(lines, "Ciclos sem fatura:") == [
             "- Beta · #{month_year(this_month)} · #{beta_state}",
             "- Gama · #{month_year(this_month)} · Ainda não fechou"
           ]

    assert section(lines, "Cartão Alfa:") == [
             "- #{month_year(this_month)} — venc. #{date(open.due_date)} — R$ 0,00 — Aberta",
             "- #{month_year(month_start(today, -1))} — venc. #{date(closed.due_date)} — " <>
               "R$ 500,00 — Aguardando pagamento",
             "- #{month_year(month_start(today, -2))} — venc. #{date(alfa_paid.due_date)} — " <>
               "R$ 321,00 — Paga e conciliada"
           ]

    beta_block = section(lines, "Cartão Beta:")
    assert length(beta_block) == 6
    assert hd(beta_block) =~ "R$ 100,00 — Paga e conciliada"

    assert Enum.at(beta_block, 1) ==
             "- #{month_year(month_start(today, -2))} — venc. #{date(beta_absorbed.due_date)} — " <>
               "R$ 200,00 — Incorporada (incorporada em #{month_year(month_start(today, -1))})"

    assert line_after(lines, "Cartão Beta:") == "… mais 1 faturas"

    # Cards in name order; the bank never appears.
    assert index_of(lines, "Cartão Alfa:") < index_of(lines, "Cartão Beta:")
    refute summary =~ "BancoDoCartaoSecreto"

    # The screen keeps its filters in memory: params other than `id` change nothing.
    ignored = %{
      "search" => "Alfa",
      "card" => alfa.id,
      "status" => "paid",
      "account_id" => alfa.id
    }

    assert ScreenContext.screen_context(user, "/statements", ignored) == summary

    detail =
      user
      |> ScreenContext.screen_context("/statements", %{"id" => beta_current.id})
      |> String.split("\n")

    payment = CreditCards.get_statement_detail(user, beta_current.id).payment

    assert Enum.slice(detail, 0..4) == [
             "Tela: Faturas de Cartão de Crédito (/statements)",
             "Fatura aberta: Cartão Beta — #{month_year(month_start(today, -1))} — " <>
               "venc. #{date(beta_current.due_date)} — R$ 100,00 — " <>
               "soma dos lançamentos R$ -153,00 — Paga e conciliada",
             "Pagamento vinculado: #{date(payment.date)} — PAGAMENTO BETA — R$ -100,00",
             "Incorpora 1 ciclos",
             "Lançamentos:"
           ]

    entries = section(detail, "Lançamentos:")
    assert length(entries) == 15

    assert hd(entries) ==
             "- #{date(Date.add(beta_current.competencia, 1))} · " <>
               "#{String.slice(String.duplicate("Compra muito longa ", 6), 0, 80)} · R$ -1,00"

    assert line_after(detail, "Lançamentos:") == "… mais 2 lançamentos"
    # The overview still follows the opened statement: 5 lines, 15 rows, the fold.
    assert Enum.drop(detail, 21) == Enum.drop(lines, 1)

    open_detail =
      user
      |> ScreenContext.screen_context("/statements", %{"id" => open.id})
      |> String.split("\n")

    assert Enum.slice(open_detail, 1..3) == [
             "Fatura aberta: Cartão Alfa — #{month_year(this_month)} — " <>
               "venc. #{date(open.due_date)} — R$ 0,00 — soma dos lançamentos R$ 0,00 — Aberta",
             "Pagamento: sem pagamento vinculado",
             "Lançamentos: nenhum"
           ]
  end

  test "statements without a due date or a competência are labelled so", %{
    user: user,
    today: today
  } do
    alfa = card(%{name: "Alfa"})
    past_due = Date.add(today, -30)
    two_months_ago = month_start(today, -2)

    pending =
      statement_fixture(%{
        account: alfa,
        competencia: nil,
        due_date: past_due,
        total_a_pagar: Decimal.new("10.00")
      })

    undated =
      statement_fixture(%{
        account: alfa,
        competencia: two_months_ago,
        due_date: nil,
        total_a_pagar: Decimal.new("20.00")
      })

    lines = user |> ScreenContext.screen_context("/statements", %{}) |> String.split("\n")
    block = section(lines, "Cartão Alfa:")

    assert ("- #{month_year(two_months_ago)} — sem vencimento — R$ 20,00 — " <>
              "Aguardando pagamento") in block

    assert "- sem competência — venc. #{date(past_due)} — R$ 10,00 — Aguardando pagamento" in block

    # Nothing closed falls due from today on.
    assert Enum.at(lines, 1) =~ "sem vencimento próximo"

    for statement <- [pending, undated] do
      assert user
             |> ScreenContext.screen_context("/statements", %{"id" => statement.id})
             |> String.split("\n")
             |> Enum.at(1)
             |> String.starts_with?("Fatura aberta: Cartão Alfa — ")
    end
  end

  # --- /balances -----------------------------------------------------------------

  test "balances summary reflects the URL filters", %{user: user, today: today} do
    cash = account_fixture(%{name: "Conta Saldo"})
    other = account_fixture(%{name: "Outra Conta Saldo"})
    card = account_fixture(%{name: "Cartão Saldo", is_credit_card: true})
    this_period = "#{Formatters.month_label(today.month)}/#{today.year}"
    old_period = "jan/#{today.year - 1}"

    balance_fixture(%{
      account_id: cash.id,
      year: today.year,
      month: today.month,
      initial_balance: "100.00",
      income: "50.00",
      expenses: "20.00",
      transfers_in: "10.00",
      transfers_out: "5.00",
      final_balance: "135.00"
    })

    balance_fixture(%{account_id: other.id, year: today.year, month: today.month})
    balance_fixture(%{account_id: card.id, year: today.year, month: today.month})
    balance_fixture(%{account_id: cash.id, year: today.year - 1, month: 1, final_balance: "7.00"})

    lines = user |> ScreenContext.screen_context("/balances", %{}) |> String.split("\n")
    data = BalanceData.load(user, BalanceData.filters_from_params(%{}, today))

    assert Enum.take(lines, 3) == [
             "Tela: Histórico de Saldos (/balances)",
             "Filtros: #{month_year(today)}, todas as contas",
             totals_line("Contas", data.totals.cash)
           ]

    cash_rows = section(lines, "Contas (")
    assert length(cash_rows) == 2

    assert ("- Conta Saldo · #{this_period} · inicial R$ 100,00 · receitas R$ 50,00 · " <>
              "despesas R$ 20,00 · final R$ 135,00") in cash_rows

    assert Enum.any?(cash_rows, &(&1 =~ "- Outra Conta Saldo · #{this_period}"))

    assert line_with(lines, "Cartões de Crédito (") ==
             totals_line("Cartões de Crédito", data.totals.cards)

    assert [card_row] = section(lines, "Cartões de Crédito (")
    assert card_row =~ "- Cartão Saldo · #{this_period}"
    refute Enum.any?(lines, &(&1 =~ old_period))

    every = %{"year" => "", "month" => ""}
    all_lines = user |> ScreenContext.screen_context("/balances", every) |> String.split("\n")
    assert Enum.at(all_lines, 1) == "Filtros: todos os períodos, todas as contas"
    assert Enum.any?(all_lines, &(&1 =~ "- Conta Saldo · #{old_period}"))

    narrowed = Map.put(every, "account_id", cash.id)
    narrowed_text = ScreenContext.screen_context(user, "/balances", narrowed)
    narrowed_lines = String.split(narrowed_text, "\n")

    assert Enum.at(narrowed_lines, 1) == "Filtros: todos os períodos, conta Conta Saldo"
    assert narrowed_lines |> section("Contas (") |> Enum.all?(&(&1 =~ "- Conta Saldo · "))
    assert length(section(narrowed_lines, "Contas (")) == 2
    refute narrowed_text =~ "Outra Conta Saldo"
    refute narrowed_text =~ "Cartões de Crédito"

    narrowed_data = BalanceData.load(user, BalanceData.filters_from_params(narrowed, today))

    assert line_with(narrowed_lines, "Contas (") ==
             totals_line("Contas", narrowed_data.totals.cash)

    last_year = %{"year" => "#{today.year - 1}", "month" => ""}

    assert Enum.at(
             String.split(ScreenContext.screen_context(user, "/balances", last_year), "\n"),
             1
           ) ==
             "Filtros: todos os meses de #{today.year - 1}, todas as contas"

    january = ScreenContext.screen_context(user, "/balances", %{"year" => "", "month" => "1"})
    assert january =~ "\nFiltros: Janeiro de todos os anos, todas as contas\n"
    assert january =~ "- Conta Saldo · #{old_period}"

    unknown = %{"account_id" => Ecto.UUID.generate()}

    assert ScreenContext.screen_context(user, "/balances", unknown) ==
             "Tela: Histórico de Saldos (/balances)\n" <>
               "Filtros: #{month_year(today)}, conta desconhecida\n" <>
               "Nenhum saldo encontrado para os filtros selecionados."

    # A balance whose account was deleted is listed with the cash accounts.
    {1, _} =
      from(b in Balance, where: b.account_id == ^other.id)
      |> Repo.update_all(set: [account_id: nil])

    assert ScreenContext.screen_context(user, "/balances", %{}) =~
             "\n- Conta excluída · #{this_period} · "
  end

  # --- caps and scope --------------------------------------------------------------

  test "every detail and list summary stays within the caps", %{user: user, today: today} do
    category = category_fixture(%{name: long_name(0), keywords: String.duplicate("chave ", 60)})
    account = account_fixture(%{name: long_name(1)})
    card_account = account_fixture(%{name: long_name(2), is_credit_card: true})

    for months_back <- 0..11,
        {target, amount} <- [{account, "-10.00"}, {card_account, "-20.00"}] do
      transaction_fixture(%{
        account_id: target.id,
        category_id: category.id,
        amount: amount,
        date: month_start(today, -months_back),
        description: "#{long_name(3)} #{months_back}"
      })
    end

    for n <- 1..80 do
      recurring_item_fixture(%{
        label: long_name(n),
        day_of_month: rem(n, 28) + 1,
        amount: "-#{n}.00",
        category_id: category_fixture(%{type: "fixed", name: long_name(100 + n)}).id
      })

      commitment(user, %{
        description_pattern: long_name(200 + n),
        commitment_type: Enum.at(Installments.commitment_types(), rem(n, 4)),
        installments: 12 + n,
        total_amount: "#{1200 + n}.00"
      })

      balance_fixture(%{
        account_id: account_fixture(%{name: long_name(300 + n)}).id,
        year: today.year,
        month: today.month
      })
    end

    cards = for n <- 1..3, do: card(%{name: long_name(400 + n)})

    statements =
      for card <- cards, months_back <- 1..30 do
        statement_fixture(%{
          account: card,
          competencia: month_start(today, -months_back),
          due_date: Date.add(month_start(today, -months_back), 9),
          total_a_pagar: Decimal.new("1234.56")
        })
      end

    opened = hd(statements)

    for n <- 1..20 do
      transaction_fixture(%{
        account_id: opened.account_id,
        import_batch_id: opened.id,
        amount: "-#{n}.00",
        date: Date.add(opened.competencia, n),
        description: long_name(500 + n) <> long_name(600 + n)
      })
    end

    # The lists outgrow the caps and are cut; the two detail pages fit.
    for {path, params, cut?} <- [
          {"/categories/#{category.id}", %{}, false},
          {"/accounts/#{account.id}", %{}, false},
          {"/recurring_items", %{}, true},
          {"/installments", %{"status" => "all"}, true},
          {"/statements", %{"id" => opened.id}, true},
          {"/balances", %{}, true}
        ] do
      summary = ScreenContext.screen_context(user, path, params)
      lines = String.split(summary, "\n")

      assert length(lines) <= 60, "#{path} has #{length(lines)} lines"
      assert byte_size(summary) <= 4000, "#{path} has #{byte_size(summary)} bytes"
      assert String.valid?(summary)
      # A real summary, not the one-line fallback of a failure.
      assert length(lines) > 2, "#{path} gave only #{inspect(lines)}"
      refute hd(lines) =~ "Live."

      assert String.ends_with?(summary, "\n" <> @cut_marker) == cut?,
             "#{path} ends in #{List.last(lines)}"
    end

    assert ScreenContext.screen_context(user, "/statements", %{}) =~ "sem vencimento próximo"
  end

  test "another user's data never appears in the detail and list summaries", %{
    user: user,
    today: today
  } do
    %{a: other} = cross_tenant()
    this_month = month_start(today, 0)

    their_category =
      category_fixture(%{user: other, name: "CategoriaSecretaDoOutro", type: "fixed"})

    their_account = account_fixture(%{user: other, name: "ContaSecretaDoOutro"})

    their_card =
      account_fixture(%{user: other, name: "CartaoSecretoDoOutro", is_credit_card: true})

    their_item =
      recurring_item_fixture(%{
        user: other,
        label: "RecorrenteSecretoDoOutro",
        category_id: their_category.id
      })

    Tenancy.acting_as(other, fn ->
      {:ok, _} =
        Installments.create_installment_group(other, %{
          description_pattern: "CompromissoSecretoDoOutro",
          commitment_type: "financing",
          installments: 12,
          start_date: this_month,
          total_amount: "1200.00"
        })
    end)

    their_statement =
      statement_fixture(%{user: other, account: their_card, competencia: this_month})

    balance_fixture(%{
      user: other,
      account_id: their_account.id,
      year: today.year,
      month: today.month
    })

    transaction_fixture(%{
      user: other,
      account_id: their_account.id,
      category_id: their_category.id,
      amount: "-555.55",
      date: this_month
    })

    my_category = category_fixture(%{name: "MinhaCategoria", type: "fixed"})
    my_account = account_fixture(%{name: "MinhaConta"})
    my_card = card(%{name: "MeuCartao"})
    recurring_item_fixture(%{label: "MinhaRecorrente", category_id: my_category.id})
    commitment(user, %{description_pattern: "MeuCompromisso"})
    statement_fixture(%{account: my_card, competencia: this_month})
    balance_fixture(%{account_id: my_account.id, year: today.year, month: today.month})

    secrets = ~w(CategoriaSecretaDoOutro ContaSecretaDoOutro CartaoSecretoDoOutro
                 RecorrenteSecretoDoOutro CompromissoSecretoDoOutro 555,55)

    for {path, params, mine} <- [
          {"/categories/#{my_category.id}", %{}, "MinhaCategoria"},
          {"/accounts/#{my_account.id}", %{}, "MinhaConta"},
          {"/recurring_items", %{}, "MinhaRecorrente"},
          {"/installments", %{"status" => "all"}, "MeuCompromisso"},
          {"/statements", %{}, "MeuCartao"},
          {"/balances", %{"year" => "", "month" => ""}, "MinhaConta"}
        ] do
      summary = ScreenContext.screen_context(user, path, params)
      assert summary =~ mine, "#{path} misses the user's own #{mine}"

      for secret <- secrets do
        refute summary =~ secret, "#{path} shows another user's #{secret}"
      end
    end

    # Another user's id is turned away exactly as an unknown or malformed one:
    # one line, and nothing logged.
    log =
      capture_log(fn ->
        for id <- [their_category.id, Ecto.UUID.generate(), "abc"] do
          assert ScreenContext.screen_context(user, "/categories/#{id}", %{}) ==
                   "Tela: CategoryLive.Show (/categories/#{id})"
        end

        for id <- [their_account.id, Ecto.UUID.generate(), "abc"] do
          assert ScreenContext.screen_context(user, "/accounts/#{id}", %{}) ==
                   "Tela: AccountLive.Show (/accounts/#{id})"
        end

        assert ScreenContext.screen_context(user, "/recurring_items/#{their_item.id}/edit", %{}) ==
                 "Tela: RecurringItemLive.Index (/recurring_items/#{their_item.id}/edit)"

        for id <- [their_statement.id, Ecto.UUID.generate(), "abc", ["x"]] do
          assert ScreenContext.screen_context(user, "/statements", %{"id" => id}) ==
                   "Tela: CreditCardStatementLive.Index (/statements)"
        end
      end)

    refute log =~ "assistant screen context"

    # Their account in the balances filter reads as unknown and selects nothing.
    assert ScreenContext.screen_context(user, "/balances", %{"account_id" => their_account.id}) =~
             "conta desconhecida\nNenhum saldo encontrado para os filtros selecionados."
  end

  # --- helpers ---------------------------------------------------------------------

  defp card(attrs) do
    attrs
    |> Map.merge(%{is_credit_card: true, bank: "BancoDoCartaoSecreto"})
    |> account_fixture()
  end

  # A bank debit settling `statement`, linked as the screen links it.
  defp pay(user, bank, statement, description) do
    payment =
      transaction_fixture(%{
        account_id: bank.id,
        amount: Decimal.negate(statement.total_a_pagar),
        description: description,
        date: statement.due_date
      })

    {:ok, _} = CreditCards.link_payment(user, statement, payment.id)
    payment
  end

  defp commitment(user, attrs) do
    {:ok, group} =
      Installments.create_installment_group(
        user,
        Map.merge(
          %{installments: 3, start_date: Installments.current_month(), total_amount: "300.00"},
          attrs
        )
      )

    group
  end

  defp totals_line(title, totals) do
    "#{title} (#{totals.count} saldos): inicial #{money(totals.initial_balance)} · " <>
      "receitas #{money(totals.income)} · despesas #{money(totals.expenses)} · " <>
      "transf. entrada #{money(totals.transfers_in)} · " <>
      "transf. saída #{money(totals.transfers_out)} · final #{money(totals.final_balance)}"
  end

  defp projected(month) do
    yy = month.date.year |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{Formatters.month_label(month.date.month)}/#{yy} #{money(month.total)}"
  end

  defp type_name("financing"), do: "Financiamento"
  defp type_name("consorcio"), do: "Consórcio"
  defp type_name("emprestimo"), do: "Empréstimo"

  # 70 characters, most of them two bytes long.
  defp long_name(n), do: String.pad_trailing("Nome Ação Coração nº #{n} ", 70, "é")

  defp month_start(today, offset),
    do: today |> Date.beginning_of_month() |> Installments.add_months(offset)

  defp month_year(date), do: "#{Formatters.month_name(date.month)} #{date.year}"
  defp money(amount), do: Formatters.format_currency(amount)
  defp date(date), do: Formatters.format_date(date)

  # The label a "- " row starts with, up to its first " · ".
  defp label_of("- " <> row), do: row |> String.split(" · ") |> hd()

  defp line_with(lines, needle) do
    Enum.find(lines, &String.contains?(&1, needle)) || flunk("no line contains #{needle}")
  end

  defp index_of(lines, line), do: Enum.find_index(lines, &(&1 == line))

  # The "- " rows under the first line that starts with `header`.
  defp section(lines, header) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, header)))
    |> Enum.drop(1)
    |> Enum.take_while(&String.starts_with?(&1, "- "))
  end

  # The line right after the "- " rows under `header`.
  defp line_after(lines, header) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, header)))
    |> Enum.drop(1)
    |> Enum.drop_while(&String.starts_with?(&1, "- "))
    |> List.first()
  end
end
