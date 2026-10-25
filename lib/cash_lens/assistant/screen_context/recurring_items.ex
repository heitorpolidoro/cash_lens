defmodule CashLens.Assistant.ScreenContext.RecurringItems do
  @moduledoc """
  The summary of the recurring-items screen (`/recurring_items` and its new and
  edit modals) for `CashLens.Assistant.ScreenContext`: the lines after its
  `Tela:` line.

  Every figure comes from the `CashLens.Forecast` calls the screen makes
  (`list_recurring_items_with_category/1`, `list_commitment_rows/1`,
  `monthly_committed_total/1`, `fetch_recurring_item/2`), all scoped to the
  user; this module formats.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.Forecast
  alias CashLens.Users.User

  @items_shown 25
  @commitments_shown 10

  @doc """
  The lines describing the screen at `route` (one of its three route patterns)
  for `user`, or `:unmapped` for an edit route whose id the screen would turn
  away: not a UUID, unknown, or another user's.
  """
  @spec lines(User.t(), String.t(), map()) :: [String.t()] | :unmapped
  def lines(%User{} = user, route, path_params) do
    items = Forecast.list_recurring_items_with_category(user)

    case modal(user, route, path_params, items) do
      :unmapped -> :unmapped
      modal -> modal ++ list(user, items)
    end
  end

  # --- the modal over the list ---------------------------------------------------

  defp modal(_user, "/recurring_items/new", _path_params, _items),
    do: ["Formulário de nova conta recorrente aberto"]

  defp modal(user, "/recurring_items/:id/edit", %{"id" => id}, items) do
    case Forecast.fetch_recurring_item(user, id) do
      # The listed copy carries the category the fetched one does not preload.
      {:ok, fetched} ->
        ["Editando: " <> describe(Enum.find(items, fetched, &(&1.id == fetched.id)))]

      {:error, :not_found} ->
        :unmapped
    end
  end

  defp modal(_user, _index, _path_params, _items), do: []

  # --- the list ------------------------------------------------------------------

  defp list(user, items) do
    commitments = Forecast.list_commitment_rows(user)

    ["Comprometido por mês: #{money(Forecast.monthly_committed_total(items))}"] ++
      section("Contas", items, "nenhuma", fn shown ->
        fold(shown, @items_shown, &("- " <> describe(&1)), &"… mais #{&1} contas recorrentes")
      end) ++
      section("Parcelados", commitments, "nenhum", fn shown ->
        fold(shown, @commitments_shown, &commitment/1, &"… mais #{&1} parcelados")
      end)
  end

  defp section(title, [], none, _rows), do: ["#{title} (0): #{none}"]
  defp section(title, listed, _none, rows), do: ["#{title} (#{length(listed)}):" | rows.(listed)]

  # Label, category, day, amount, then the badges the screen shows.
  defp describe(item) do
    ([printable(item.label), category_name(item), "dia #{item.day_of_month}", money(item.amount)] ++
       if(item.is_salary, do: ["salário"], else: []) ++
       if(item.active, do: [], else: ["desativada"]) ++
       [if(item.manually_edited, do: "manual", else: "detectada")])
    |> Enum.join(" · ")
  end

  defp category_name(%{category: %{name: name}}) when is_binary(name), do: printable(name)
  # coveralls-ignore-next-line -- defensive: an item always has its category.
  defp category_name(_item), do: "—"

  defp commitment(row) do
    "- " <>
      Enum.join(
        [
          printable(row.label),
          commitment_type(row.commitment_type),
          "dia #{row.day_of_month}",
          money(row.amount),
          "parcela #{row.position} de #{row.installments}",
          "termina #{Calendar.strftime(row.end_date, "%m/%Y")}"
        ],
        " · "
      )
  end
end
