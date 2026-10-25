defmodule CashLens.Assistant.ScreenContext.Statements do
  @moduledoc """
  The summary of the credit-card statements screen (`/statements`) for
  `CashLens.Assistant.ScreenContext`: the lines after its `Tela:` line.

  Built from the `CashLens.CreditCards` calls the screen's `load_statements`
  makes (`list_statements/1`, `pending_cycles/2`, `group_by_card/1`,
  `hub_metrics/1`) and, for the statement opened by the `id` param,
  `get_statement_detail/2`, all scoped to the user. The screen keeps its other
  filters in memory, so every other param is ignored. The bank never appears.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.CreditCards
  alias CashLens.Users.User
  alias CashLensWeb.Formatters

  @history_shown 5
  @lines_shown 15
  @description_length 80

  @doc """
  The lines describing the statements screen for `user`, given its decoded
  query params (string keys), or `:unmapped` when `id` names a statement the
  screen would turn away: not a UUID, unknown, or another user's.
  """
  @spec lines(User.t(), map()) :: [String.t()] | :unmapped
  def lines(%User{} = user, params) do
    case opened(user, params) do
      :unmapped -> :unmapped
      opened -> opened ++ overview(user)
    end
  end

  # --- the statement opened over the list, first so the caps keep it -------------

  defp opened(user, %{"id" => id}) do
    case fetch_detail(user, id) do
      nil -> :unmapped
      detail -> opened_statement(detail)
    end
  end

  defp opened(_user, _params), do: []

  # Cast first, so a malformed id is no read and raises nothing.
  defp fetch_detail(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> CreditCards.get_statement_detail(user, uuid)
      :error -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  defp opened_statement(detail) do
    statement = detail.statement

    [
      "Fatura aberta: Cartão #{printable(detail.account.name)} — " <>
        "#{cycle(statement.competencia)} — #{due(statement.due_date)} — " <>
        "#{money(detail.amount)} — soma dos lançamentos #{money(detail.line_total)} — " <>
        lifecycle(detail.lifecycle),
      payment(detail.payment)
    ] ++ absorbed(detail.absorbed) ++ statement_lines(detail.transactions)
  end

  defp payment(nil), do: "Pagamento: sem pagamento vinculado"

  defp payment(payment) do
    "Pagamento vinculado: #{date(payment.date)} — " <>
      "#{cut(payment.description, @description_length)} — #{money(payment.amount)}"
  end

  defp absorbed([]), do: []
  defp absorbed(cycles), do: ["Incorpora #{length(cycles)} ciclos"]

  defp statement_lines([]), do: ["Lançamentos: nenhum"]

  defp statement_lines(transactions),
    do: [
      "Lançamentos:"
      | fold(transactions, @lines_shown, &statement_line/1, &"… mais #{&1} lançamentos")
    ]

  defp statement_line(transaction) do
    "- #{date(transaction.date)} · #{cut(transaction.description, @description_length)} · " <>
      money(transaction.amount)
  end

  # --- the list ------------------------------------------------------------------

  defp overview(user) do
    entries = CreditCards.list_statements(user)

    [summary(CreditCards.hub_metrics(entries), Date.utc_today())] ++
      pending(CreditCards.pending_cycles(user, entries)) ++
      Enum.flat_map(CreditCards.group_by_card(entries), &card/1)
  end

  defp summary(metrics, today) do
    "Resumo: total a pagar em #{Formatters.month_name(today.month)} " <>
      "#{money(metrics.total_due)}; #{metrics.awaiting_count} faturas aguardando pagamento; " <>
      next_due(metrics.next_due)
  end

  defp next_due(nil), do: "sem vencimento próximo"

  defp next_due(next),
    do: "próximo vencimento #{date(next.due_date)} (#{money(next.amount)})"

  defp pending([]), do: []
  defp pending(cycles), do: ["Ciclos sem fatura:" | Enum.map(cycles, &pending_cycle/1)]

  defp pending_cycle(cycle) do
    "- #{printable(cycle.account.name)} · #{month_year(cycle.competencia)} · " <>
      lifecycle(cycle.lifecycle)
  end

  # The current cycle, then the most recent of the earlier ones.
  defp card(%{account: account, current: current, history: history}) do
    [
      "Cartão #{printable(account.name)}:",
      cycle_row(current)
      | fold(history, @history_shown, &cycle_row/1, &"… mais #{&1} faturas")
    ]
  end

  defp cycle_row(entry) do
    "- #{cycle(entry.statement.competencia)} — #{due(entry.statement.due_date)} — " <>
      "#{money(entry.amount)} — #{lifecycle(entry.lifecycle)}#{absorbed_into(entry.absorbed_into)}"
  end

  defp cycle(nil), do: "sem competência"
  defp cycle(competencia), do: month_year(competencia)

  defp due(nil), do: "sem vencimento"
  defp due(due_date), do: "venc. #{date(due_date)}"

  defp absorbed_into(%Date{} = competencia), do: " (incorporada em #{month_year(competencia)})"
  defp absorbed_into(_none), do: ""

  # The words of the screen's badges.
  defp lifecycle(:open), do: "Aberta"
  defp lifecycle(:closed), do: "Aguardando pagamento"
  defp lifecycle(:paid), do: "Paga e conciliada"
  defp lifecycle(:absorbed), do: "Incorporada"
  defp lifecycle(:not_closed), do: "Ainda não fechou"
  defp lifecycle(:awaiting), do: "Aguardando fatura"
end
