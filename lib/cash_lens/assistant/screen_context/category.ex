defmodule CashLens.Assistant.ScreenContext.Category do
  @moduledoc """
  The summary of a category's page (`/categories/:id`) for
  `CashLens.Assistant.ScreenContext`: the lines after its `Tela:` line.

  The category comes from `CashLens.Categories.get_category!/2`, and each month
  of its history from `CashLens.Transactions.get_filtered_summary/2` with the
  filter the statement uses, so subcategories count and transfers are left out.
  Both read through `Ownership.scope/2` for the user; this module formats.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.Categories
  alias CashLens.Categories.Category
  alias CashLens.Transactions
  alias CashLens.Users.User

  @history_months 12
  @keywords_length 200

  @doc """
  The lines describing category `id` for `user`, or `:unmapped` when the screen
  would turn the id away: not a UUID, unknown, or another user's.
  """
  @spec lines(User.t(), String.t()) :: [String.t()] | :unmapped
  def lines(%User{} = user, id) do
    case fetch(user, id) do
      nil -> :unmapped
      category -> details(category) ++ history(user, category, Date.utc_today())
    end
  end

  # Cast first, so a malformed id is no read and raises nothing.
  defp fetch(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Categories.get_category!(user, uuid)
      :error -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  defp details(category) do
    [
      "Nome: #{printable(Category.full_name(category))}",
      "Categoria pai: #{parent(category)}",
      "Palavras-chave: #{keywords(category.keywords)}"
    ]
  end

  defp parent(%Category{parent: %Category{name: name}}), do: printable(name)
  defp parent(_category), do: "Principal"

  defp keywords(keywords) do
    case keywords |> to_string() |> String.trim() do
      "" -> "nenhuma"
      _text -> cut(keywords, @keywords_length)
    end
  end

  # One line per calendar month, newest first, from the current month back;
  # a month with nothing in either group is left out.
  defp history(user, category, today) do
    months =
      today
      |> Date.beginning_of_month()
      |> Stream.iterate(&previous_month/1)
      |> Enum.take(@history_months)
      |> Enum.flat_map(&month(user, category, &1))

    [
      "Histórico mensal (últimos #{@history_months} meses, inclui subcategorias):"
      | if(months == [],
          do: ["Sem lançamentos nos últimos #{@history_months} meses"],
          else: months
        )
    ]
  end

  defp previous_month(first_day), do: first_day |> Date.add(-1) |> Date.beginning_of_month()

  defp month(user, category, first_day) do
    summary =
      Transactions.get_filtered_summary(user, %{
        "category_id" => category.id,
        "date_from" => Date.to_iso8601(first_day),
        "date_to" => first_day |> Date.end_of_month() |> Date.to_iso8601()
      })

    case cash(summary.cash) ++ cards(summary.cards) do
      [] -> []
      groups -> ["- #{month_year(first_day)}: " <> Enum.join(groups, "; ")]
    end
  end

  defp cash(%{count: 0}), do: []

  defp cash(group),
    do: ["contas saídas #{money(group.expenses)}, entradas #{money(group.income)}"]

  defp cards(%{count: 0}), do: []

  defp cards(group),
    do: ["cartões gastos #{money(group.expenses)}, créditos #{money(group.income)}"]
end
