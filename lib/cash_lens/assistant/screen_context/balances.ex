defmodule CashLens.Assistant.ScreenContext.Balances do
  @moduledoc """
  The summary of the balances screen (`/balances`) for
  `CashLens.Assistant.ScreenContext`: the lines after its `Tela:` line.

  The filters come from the screen's own URL params and the rows from the
  calls the screen makes, `CashLensWeb.BalanceLive.BalanceData.filters_from_params/2`
  and `load/2`, so the summary describes exactly what the screen shows. The
  account filter is named from `CashLens.Accounts.list_accounts/1`, the
  screen's own account select; all reads are scoped to the user.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.Accounts
  alias CashLens.Users.User
  alias CashLensWeb.BalanceLive.BalanceData
  alias CashLensWeb.Formatters

  @rows_shown 20

  @doc """
  The lines describing the balances screen for `user`, given its decoded query
  params (string keys).
  """
  @spec lines(User.t(), map()) :: [String.t()]
  def lines(%User{} = user, params) do
    filters = BalanceData.filters_from_params(params, Date.utc_today())

    [filters_line(user, filters) | groups(BalanceData.load(user, filters))]
  end

  defp filters_line(user, filters) do
    "Filtros: #{period(filters["month"], filters["year"])}, " <>
      account(user, filters["account_id"])
  end

  defp period("", ""), do: "todos os períodos"
  defp period("", year), do: "todos os meses de #{year}"
  defp period(month, ""), do: "#{month_name(month)} de todos os anos"
  defp period(month, year), do: "#{month_name(month)} #{year}"

  # `filters_from_params/2` only lets 1 to 12 through.
  defp month_name(month), do: month |> String.to_integer() |> Formatters.month_name()

  defp account(_user, ""), do: "todas as contas"

  # An id that is not among the user's accounts selects nothing.
  defp account(user, id) do
    case Enum.find(Accounts.list_accounts(user), &(&1.id == id)) do
      nil -> "conta desconhecida"
      account -> "conta #{printable(account.name)}"
    end
  end

  defp groups(%{cash_balances: [], card_balances: []}),
    do: ["Nenhum saldo encontrado para os filtros selecionados."]

  defp groups(data) do
    group("Contas", data.cash_balances, data.totals.cash) ++
      group("Cartões de Crédito", data.card_balances, data.totals.cards)
  end

  defp group(_title, [], _totals), do: []

  defp group(title, balances, totals),
    do: [totals(title, totals) | fold(balances, @rows_shown, &row/1, &more/1)]

  # `Accounting.list_balances/2` gives the screen one page of 20 rows, so this
  # never shows today; it keeps a larger page from crowding the summary.
  # coveralls-ignore-next-line
  defp more(count), do: "… mais #{count} saldos"

  defp totals(title, totals) do
    "#{title} (#{totals.count} saldos): inicial #{money(totals.initial_balance)} · " <>
      "receitas #{money(totals.income)} · despesas #{money(totals.expenses)} · " <>
      "transf. entrada #{money(totals.transfers_in)} · " <>
      "transf. saída #{money(totals.transfers_out)} · final #{money(totals.final_balance)}"
  end

  defp row(balance) do
    "- #{account_name(balance.account)} · " <>
      "#{Formatters.month_label(balance.month)}/#{balance.year} · " <>
      "inicial #{money(balance.initial_balance)} · receitas #{money(balance.income)} · " <>
      "despesas #{money(balance.expenses)} · final #{money(balance.final_balance)}"
  end

  defp account_name(nil), do: "Conta excluída"
  defp account_name(account), do: printable(account.name)
end
