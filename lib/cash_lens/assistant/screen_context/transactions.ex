defmodule CashLens.Assistant.ScreenContext.Transactions do
  @moduledoc """
  The summary of the transactions screen (`/transactions` and its new, detail
  and edit modals) for `CashLens.Assistant.ScreenContext`: the lines after its
  `Tela:` line.

  The filters come from the screen's own URL params through
  `CashLensWeb.TransactionLive.Filters.from_params/1`, so only whitelisted,
  valid values reach a query, and every figure comes from the context
  functions the screen itself calls (`count_transactions/2`,
  `get_filtered_summary/2`, `statement_health/1`, `list_transactions/4`,
  `get_transaction/2`), all scoped to `user` through `Ownership.scope/2`. This
  module issues no query of its own; it formats.
  """

  alias CashLens.Accounts
  alias CashLens.Categories
  alias CashLens.Categories.Category
  alias CashLens.Transactions
  alias CashLens.Users.User
  alias CashLensWeb.Formatters
  alias CashLensWeb.TransactionLive.Filters

  # The first rows of the list; the rest of the count folds into one line.
  @rows 15
  @description_length 80

  # The single-value filters, in the order the `Filtros:` line names them, after
  # the period and the date range.
  @described ~w(date account_id category_id search amount type unmatched_transfers)

  @doc """
  The lines describing the transactions screen at `route` (one of its four
  route patterns) for `user`, given the route's path params and the screen's
  decoded query params (string keys).
  """
  @spec lines(User.t(), String.t(), map(), map()) :: [String.t()]
  def lines(%User{} = user, route, path_params, params) do
    filters = Filters.from_params(params)
    names = names(user)

    modal(route, user, path_params, names) ++ list(user, filters, names)
  end

  defp names(user) do
    %{
      accounts: Map.new(Accounts.list_accounts(user), &{&1.id, &1.name}),
      categories: Map.new(Categories.list_categories(user), &{&1.id, Category.full_name(&1)})
    }
  end

  # --- the modal over the list -----------------------------------------------

  defp modal("/transactions/new", _user, _path_params, _names),
    do: ["Formulário de nova transação aberto"]

  defp modal(route, user, %{"id" => id}, names)
       when route in ["/transactions/:id", "/transactions/:id/edit"] do
    # Somebody else's id, or one that is no transaction at all, reads as none:
    # the screen redirects away from it.
    case Transactions.get_transaction(user, id) do
      nil -> []
      transaction -> ["Transação aberta: " <> row(transaction, names)]
    end
  end

  defp modal(_route, _user, _path_params, _names), do: []

  # --- the list ------------------------------------------------------------------

  defp list(user, filters, names) do
    mapped = Filters.map_filters(filters)
    count = Transactions.count_transactions(user, mapped)

    [filters_line(filters, names), "Transações no recorte: #{count}"] ++
      totals(Transactions.get_filtered_summary(user, mapped)) ++
      health(user, filters) ++
      first_rows(Transactions.list_transactions(user, mapped, 1, @rows), count, names)
  end

  defp filters_line(filters, names) do
    described =
      for key <- @described, filters[key] != "", do: describe(key, filters[key], names)

    active =
      case period(filters["month"], filters["year"]) ++
             date_range(filters["date_from"], filters["date_to"]) ++ described do
        [] -> ["nenhum (extrato completo)"]
        active -> active
      end

    "Filtros: " <> Enum.join(active ++ sort_order(filters["sort_order"]), "; ")
  end

  defp period("", ""), do: []
  defp period(month, ""), do: ["mês #{month_name(month)} (todos os anos)"]
  defp period("", year), do: ["ano #{year}"]
  defp period(month, year), do: ["período #{month_name(month)} #{year}"]

  # The list is only narrowed by a range with both ends (half of one is
  # ignored), so half a range is no filter to report.
  defp date_range(from, to) when from == "" or to == "", do: []
  defp date_range(from, to), do: ["datas de #{date(from)} a #{date(to)}"]

  defp describe("date", date, _names), do: "data #{date(date)}"
  defp describe("account_id", id, names), do: "conta #{name(names.accounts, id)}"
  defp describe("category_id", "nil", _names), do: "pendentes (sem categoria)"
  defp describe("category_id", id, names), do: "categoria #{name(names.categories, id)}"
  defp describe("search", text, _names), do: ~s(busca "#{printable(text)}")
  defp describe("amount", text, _names), do: ~s(valor "#{printable(text)}")
  defp describe("type", "debit", _names), do: "só débitos"
  defp describe("type", "credit", _names), do: "só créditos"
  defp describe("unmatched_transfers", "true", _names), do: "transferências sem par"

  defp sort_order("asc"), do: ["mais antigas primeiro"]
  defp sort_order(_desc), do: []

  # The screen's two groups, each only when it has rows; no balance is computed.
  defp totals(%{cash: cash, cards: cards}), do: cash_total(cash) ++ cards_total(cards)

  defp cash_total(%{count: 0}), do: []

  defp cash_total(cash),
    do: ["Em contas: entradas #{money(cash.income)}, saídas #{money(cash.expenses)}"]

  defp cards_total(%{count: 0}), do: []

  defp cards_total(cards),
    do: ["Em cartões: gastos #{money(cards.expenses)}, créditos #{money(cards.income)}"]

  # The health bar takes the place of the totals card only while no filter is on.
  defp health(user, filters) do
    if Filters.active?(filters) do
      []
    else
      health = Transactions.statement_health(user)

      [
        "Saúde do extrato: #{health.uncategorized_count} sem categoria; " <>
          "reembolsos a receber #{money(health.reimbursements_receivable_total)} " <>
          "(#{health.reimbursements_receivable_count}); " <>
          "#{health.unmatched_transfers_count} transferências sem par"
      ]
    end
  end

  defp first_rows([], _count, _names), do: ["Primeiras linhas: nenhuma"]

  defp first_rows(transactions, count, names) do
    ["Primeiras linhas:" | Enum.map(transactions, &("- " <> row(&1, names)))] ++ more(count)
  end

  defp more(count) when count > @rows, do: ["… mais #{count - @rows} transações no recorte"]
  defp more(_count), do: []

  # --- formatting ----------------------------------------------------------------

  defp row(transaction, names) do
    Enum.join(
      [
        date(transaction.date),
        (transaction.description || "") |> printable() |> String.slice(0, @description_length),
        name(names.accounts, transaction.account_id),
        category(names, transaction.category_id),
        money(transaction.amount)
      ],
      " · "
    )
  end

  defp category(_names, nil), do: "sem categoria"
  defp category(names, id), do: name(names.categories, id)

  # Only the user's own accounts and categories are in `names`.
  defp name(names, id), do: names |> Map.get(id, "desconhecida") |> printable()

  defp month_name(month), do: month |> String.to_integer() |> Formatters.month_name()
  defp money(amount), do: Formatters.format_currency(amount)
  defp date(date), do: Formatters.format_date(date)

  # Descriptions, names and the typed filters come from the user: invalid UTF-8
  # is replaced and a control character (a newline above all) becomes a space,
  # so no value can start a line of its own.
  defp printable(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/[[:cntrl:]]+/u, " ")
  end
end
