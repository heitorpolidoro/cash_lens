defmodule CashLens.Assistant.ScreenContext do
  @max_lines 60
  @max_bytes 4000
  @cut_marker "… (resumo cortado: use as ferramentas para ver o restante)"

  @moduledoc """
  What the screen the user is looking at shows, as the plain text the assistant
  receives with a question (the `<tela_atual>` block of
  `CashLens.Assistant.ask/4`).

  The route comes from the router (`Phoenix.Router.route_info/4`), never from a
  hand-written pattern, and each summary is keyed by its route pattern: a screen
  gets one `route_summary/4` clause. The first line is always
  `Tela: <screen name> (<path>)`. A route without a summary answers that line
  alone, naming the screen's module, and a path the router does not know
  answers `Tela: desconhecida (<path>)`. A category, account, recurring-item or
  statement id that its screen turns away (malformed, unknown, or another
  user's) answers the route's one line too. Query params are never echoed,
  except the filters the transactions, installments and balances screens keep
  in their URL, which are validated and described.

  Every figure comes from what the screen itself renders from:
  `CashLensWeb.DashboardSummary`, `CashLensWeb.MonthLive.MonthData`, the
  `CashLens.Forecast` calls the forecast screen makes, with
  `CashLensWeb.BankruptcyCard`; the transactions list (with its modals) and
  the detail and list screens are summarized by the modules under
  `CashLens.Assistant.ScreenContext` (`Transactions`, `Category`, `Account`,
  `RecurringItems`, `Installments`, `Statements`, `Balances`) from the same
  context calls their screens make. All of them read through
  `Ownership.scope/2` for `user`; this module issues no query and computes no
  figure, it formats.
  It runs in the caller's process, which already has the user pinned for
  row-level security.

  The text never exceeds #{@max_lines} lines nor #{@max_bytes} bytes, and
  building it never raises: a summary that raises is logged with its route
  pattern and the exception module only, and answered with the route's
  one-line output.
  """

  require Logger

  alias CashLens.Assistant.ScreenContext.Account, as: AccountScreen
  alias CashLens.Assistant.ScreenContext.Balances, as: BalancesScreen
  alias CashLens.Assistant.ScreenContext.Category, as: CategoryScreen
  alias CashLens.Assistant.ScreenContext.Installments, as: InstallmentsScreen
  alias CashLens.Assistant.ScreenContext.RecurringItems, as: RecurringItemsScreen
  alias CashLens.Assistant.ScreenContext.Statements, as: StatementsScreen
  alias CashLens.Assistant.ScreenContext.Transactions, as: TransactionsScreen
  alias CashLens.Forecast
  alias CashLens.Users.User
  alias CashLensWeb.BankruptcyCard
  alias CashLensWeb.DashboardSummary
  alias CashLensWeb.Formatters
  alias CashLensWeb.MonthLive.MonthData

  # The windows the forecast screen reads (`CashLensWeb.ForecastLive.Index`).
  @forecast_horizon_days 365
  @ruler_days 90

  # Rows a section keeps before the rest folds into one line.
  @section_rows 15

  # The transactions list and its modals, summarized by
  # `CashLens.Assistant.ScreenContext.Transactions`.
  @transaction_routes ~w(/transactions /transactions/new /transactions/:id /transactions/:id/edit)

  # The recurring-items list and its new and edit modals.
  @recurring_item_routes ~w(/recurring_items /recurring_items/new /recurring_items/:id/edit)

  @doc """
  The summary of the screen at `path` (no query string) for `user`, given the
  screen's decoded query params (string keys).
  """
  @spec screen_context(struct(), String.t(), map()) :: String.t()
  def screen_context(%User{} = user, path, params) when is_binary(path) and is_map(params) do
    case Phoenix.Router.route_info(CashLensWeb.Router, "GET", path, nil) do
      %{route: _route} = info -> user |> screen_summary(info, path, params) |> cap()
      :error -> cap([title("desconhecida", path)])
    end
  end

  defp screen_summary(user, %{route: route, path_params: path_params} = info, path, params) do
    case route_summary(route, user, path_params, params) do
      {name, lines} -> [title(name, path) | lines]
      :unmapped -> [unmapped_title(info, path)]
    end
  rescue
    exception ->
      Logger.warning(
        "assistant screen context for #{route} raised #{inspect(exception.__struct__)}"
      )

      [unmapped_title(info, path)]
  end

  defp route_summary("/", user, _path_params, _params),
    do: {"Dashboard Financeiro", dashboard(user)}

  defp route_summary("/months/:year/:month", user, %{"year" => year, "month" => month}, params) do
    case MonthData.parse_period(year, month) do
      {:ok, analysis} ->
        {"Fechamento do Mês", month(user, analysis, MonthData.base_period(params, analysis))}

      # The screen redirects away from a month that does not exist.
      :error ->
        :unmapped
    end
  end

  defp route_summary("/forecast", user, _path_params, _params),
    do: {"Previsão de Fluxo de Caixa & Liquidez", forecast(user)}

  defp route_summary(route, user, path_params, params) when route in @transaction_routes,
    do: {"Transações", TransactionsScreen.lines(user, route, path_params, params)}

  defp route_summary("/categories/:id", user, %{"id" => id}, _params),
    do: screen("Categoria", CategoryScreen.lines(user, id))

  defp route_summary("/accounts/:id", user, %{"id" => id}, _params),
    do: screen("Detalhes da Conta", AccountScreen.lines(user, id))

  defp route_summary(route, user, path_params, _params) when route in @recurring_item_routes,
    do: screen("Contas Recorrentes", RecurringItemsScreen.lines(user, route, path_params))

  defp route_summary("/installments", user, _path_params, params),
    do: {"Compromissos a Prazo & Dívidas", InstallmentsScreen.lines(user, params)}

  defp route_summary("/statements", user, _path_params, params),
    do: screen("Faturas de Cartão de Crédito", StatementsScreen.lines(user, params))

  defp route_summary("/balances", user, _path_params, params),
    do: {"Histórico de Saldos", BalancesScreen.lines(user, params)}

  defp route_summary(_route, _user, _path_params, _params), do: :unmapped

  # A screen that turns away the id it was given gets the one-line output.
  defp screen(_name, :unmapped), do: :unmapped
  defp screen(name, lines), do: {name, lines}

  defp title(name, path), do: "Tela: #{name} (#{printable(path)})"

  # The LiveView or controller the route runs, without the `CashLensWeb.` prefix.
  defp unmapped_title(info, path) do
    info
    |> screen_module()
    |> inspect()
    |> String.replace_prefix("CashLensWeb.", "")
    |> title(path)
  end

  defp screen_module(%{phoenix_live_view: {module, _action, _opts, _session}}), do: module
  defp screen_module(%{plug: plug}), do: plug

  # --- / -----------------------------------------------------------------------

  defp dashboard(user) do
    data = DashboardSummary.build(user, Date.utc_today())

    [
      "Saldo atual (contas ativas, sem cartões): #{money(data.total_balance)}",
      "Mês corrente (#{data.summary_month}): receitas #{money(data.monthly_income)} · " <>
        "despesas #{money(data.monthly_expenses)} · balanço #{money(data.monthly_balance)}"
    ] ++
      bankruptcy(data.bankruptcy_card) ++ bills(data.upcoming) ++ accounts(data.accounts)
  end

  defp bills(%{shown: [], days: days}), do: ["Contas a pagar (próximos #{days} dias): nenhuma"]

  defp bills(upcoming) do
    ["Contas a pagar (próximos #{upcoming.days} dias, total #{money(upcoming.total)}):"] ++
      Enum.map(upcoming.shown, &bill/1) ++ bills_tail(upcoming)
  end

  defp bill(row) do
    estimate = if row.estimated?, do: " (estimativa)", else: ""
    "- #{date(row.date)} #{printable(row.label)}: #{money(row.amount)}#{estimate}"
  end

  defp bills_tail(%{hidden_count: 0}), do: []

  defp bills_tail(upcoming) do
    [
      "- e mais #{upcoming.hidden_count} até #{date(upcoming.last_date)}: " <>
        money(upcoming.hidden_total)
    ]
  end

  defp accounts([]), do: ["Contas: nenhuma conta cadastrada"]
  defp accounts(accounts), do: ["Contas (saldo atual):" | Enum.map(accounts, &account/1)]

  defp account(account) do
    tag = if account.is_investment, do: " (investimento)", else: ""
    "- #{printable(account.name)}#{tag}: #{money(account.display_balance)}"
  end

  # --- the "Projeção de Falência" card, on / and /forecast ---------------------

  # The card's headline, then the shortfall until salary or the hint asking for
  # the salary to be marked -- what `CashLensWeb.BankruptcyCard` shows.
  defp bankruptcy(card), do: [bankruptcy_headline(card) | salary_lines(card)]

  defp bankruptcy_headline(%{bankruptcy: %{date: %Date{} = zero_date, days: days}}),
    do: "Projeção de falência: saldo zera em #{date(zero_date)} (#{days_to_zero(days)})"

  defp bankruptcy_headline(%{trough: %{date: low_date, balance: low}}),
    do:
      "Projeção de falência: não zera em 12 meses; menor saldo #{money(low)} em #{date(low_date)}"

  # coveralls-ignore-start -- defensive, as on the card: a projection that never
  # reaches zero always has a lowest day.
  defp bankruptcy_headline(%{final_balance: final}),
    do: "Projeção de falência: não zera em 12 meses; saldo final em 12 meses #{money(final)}"

  # coveralls-ignore-stop

  defp days_to_zero(days) when days <= 0, do: "saldo já está zerado ou negativo"
  defp days_to_zero(1), do: "em 1 dia"
  defp days_to_zero(days), do: "em #{days} dias"

  # The card adds these only under a zero date.
  defp salary_lines(%{bankruptcy: %{date: nil}}), do: []

  defp salary_lines(%{shortfall: %{amount: amount, salary_date: salary_date}}) do
    if Decimal.positive?(amount),
      do: ["Faltam #{money(amount)} para chegar ao salário de #{date(salary_date)}"],
      else: ["Saldo chega a zero antes do salário de #{date(salary_date)}"]
  end

  defp salary_lines(%{salary_marked?: false}),
    do: ["Falta até o salário: salário principal não marcado (marque-o para ver quanto falta)"]

  defp salary_lines(_card), do: []

  # --- /months/:year/:month ----------------------------------------------------

  defp month(user, analysis, nil) do
    single = MonthData.build_single(user, analysis)

    [
      "Mês: #{period_name(single)}",
      "Receitas #{money(single.income_total)} · Despesas #{money(single.expense_total)} · " <>
        "Resultado #{delta(single.net)}",
      "Saldo de abertura #{money(single.opening_balance)} · " <>
        "Saldo final #{money(single.final_balance)}"
    ] ++
      section("Receitas por categoria", single.income_rows, &single_row/1, &single_fold/1) ++
      section("Despesas por categoria", single.expense_rows, &single_row/1, &single_fold/1)
  end

  defp month(user, analysis, base) do
    comparison = MonthData.build_comparison(user, base, analysis)

    [
      "Comparação: #{period_name(comparison.base)} (base) × " <>
        "#{period_name(comparison.analysis)} (análise)",
      period_totals("Base", comparison.base),
      period_totals("Análise", comparison.analysis),
      "Diferença (análise − base): receitas #{delta(comparison.income_delta)} · " <>
        "despesas #{delta(comparison.expense_delta)} · resultado #{delta(comparison.net_delta)}"
    ] ++
      section(
        "Receitas por categoria (base → análise, diferença)",
        comparison.income_rows,
        &union_row/1,
        &union_fold/1
      ) ++
      section(
        "Despesas por categoria (base → análise, diferença)",
        comparison.expense_rows,
        &union_row/1,
        &union_fold/1
      )
  end

  defp period_name(%{year: year, month: month}), do: "#{Formatters.month_name(month)} de #{year}"

  defp period_totals(label, period) do
    "#{label} #{period_name(period)}: receitas #{money(period.income_total)} · " <>
      "despesas #{money(period.expense_total)} · resultado #{delta(period.net)}"
  end

  # The screen's rows in its order: the first ones as they are, the rest folded.
  defp section(title, [], _row, _fold), do: ["#{title}: nenhuma"]

  defp section(title, rows, row, fold) do
    case Enum.split(rows, @section_rows) do
      {shown, []} -> ["#{title}:" | Enum.map(shown, row)]
      {shown, folded} -> ["#{title}:" | Enum.map(shown, row)] ++ [fold.(folded)]
    end
  end

  defp single_row(row), do: "- #{printable(row.name)}: #{money(row.total)} (#{row.pct}%)"

  defp single_fold(rows),
    do: "- outras #{length(rows)} categorias: #{money(sum(rows, :total))}"

  defp union_row(row) do
    "- #{printable(row.name)}: #{money(row.base_total)} → #{money(row.analysis_total)} " <>
      "(#{delta(row.delta)})"
  end

  defp union_fold(rows) do
    "- outras #{length(rows)} categorias: #{money(sum(rows, :base_total))} → " <>
      "#{money(sum(rows, :analysis_total))} (#{delta(sum(rows, :delta))})"
  end

  # The one sum this module does: what the folded rows add up to, so cutting the
  # list does not hide their money. No screen shows this figure.
  defp sum(rows, key),
    do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, key)))

  # --- /forecast ---------------------------------------------------------------

  defp forecast(user) do
    today = Date.utc_today()
    projection = Forecast.project(user, @forecast_horizon_days)
    card = BankruptcyCard.assigns_from(user, projection, @forecast_horizon_days, today)
    income_date = Forecast.next_income_date(projection)
    eve = Date.add(income_date, -1)

    [
      "Saldo atual em contas: #{money(projection.starting_balance)}",
      "Saldo final em 12 meses: #{money(card.final_balance)}"
    ] ++
      bankruptcy(card) ++
      [
        "Saldo pré-salário: #{money(Forecast.balance_on(projection, eve))} em #{date(eve)}, " <>
          "véspera do salário (#{date(income_date)})"
      ] ++ ruler(Forecast.ruler_occurrences(projection, @ruler_days))
  end

  defp ruler([]),
    do: ["Régua de liquidez (próximos #{@ruler_days} dias): nenhum lançamento previsto"]

  defp ruler(occurrences) do
    {shown, rest} = Enum.split(occurrences, @section_rows)

    ["Régua de liquidez (próximos #{@ruler_days} dias):" | Enum.map(shown, &ruler_row/1)] ++
      ruler_tail(rest)
  end

  defp ruler_row(occurrence) do
    "- #{date(occurrence.date)} #{printable(occurrence.item.label)}: " <>
      "#{money(occurrence.item.amount)} → saldo #{money(occurrence.balance_after)}"
  end

  defp ruler_tail([]), do: []

  defp ruler_tail(rest),
    do: ["- mais #{length(rest)} lançamentos nos próximos #{@ruler_days} dias"]

  # --- formatting and caps -----------------------------------------------------

  defp money(amount), do: Formatters.format_currency(amount)
  defp delta(amount), do: Formatters.format_delta(amount)
  defp date(date), do: Formatters.format_date(date)

  # Names, labels and the path come from the user: invalid UTF-8 is replaced, and
  # a control character (a newline above all) becomes a space, so no value can
  # start a line of its own, let alone a second `Tela:` line.
  defp printable(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/[[:cntrl:]]+/u, " ")
  end

  # At most 60 lines and 4000 bytes. Over either cap, whole lines are kept from
  # the top while both caps hold with room for the cut marker, which is then
  # appended. A first line that does not fit even alone is cut at a character
  # boundary, so the screen's name is never what is lost.
  defp cap(lines) do
    text = Enum.join(lines, "\n")
    lines = String.split(text, "\n")

    if length(lines) <= @max_lines and byte_size(text) <= @max_bytes do
      text
    else
      lines |> keep_within_caps() |> Enum.concat([@cut_marker]) |> Enum.join("\n")
    end
  end

  defp keep_within_caps([first | _] = lines) do
    # Every kept line costs its bytes plus the newline after it.
    budget = @max_bytes - byte_size(@cut_marker)

    {kept, _left} =
      lines
      |> Enum.take(@max_lines - 1)
      |> Enum.reduce_while({[], budget}, fn line, {kept, left} ->
        cost = byte_size(line) + 1
        if cost <= left, do: {:cont, {[line | kept], left - cost}}, else: {:halt, {kept, left}}
      end)

    case kept do
      [] -> [truncate(first, budget - 1)]
      kept -> Enum.reverse(kept)
    end
  end

  defp truncate(line, max_bytes) do
    line
    |> String.graphemes()
    |> Enum.reduce_while({[], 0}, fn grapheme, {kept, size} ->
      size = size + byte_size(grapheme)
      if size <= max_bytes, do: {:cont, {[kept, grapheme], size}}, else: {:halt, {kept, size}}
    end)
    |> elem(0)
    |> IO.iodata_to_binary()
  end
end
