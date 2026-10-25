defmodule CashLens.Assistant.ScreenContext.Installments do
  @moduledoc """
  The summary of the installments screen (`/installments`) for
  `CashLens.Assistant.ScreenContext`: the lines after its `Tela:` line.

  The filters come from the screen's own URL params and the data from the two
  calls the screen makes, `CashLensWeb.InstallmentLive.InstallmentData.filters_from_params/1`
  and `load/2`, so only whitelisted, valid values reach a query and every
  figure is the screen's own. The institution never appears, though the search
  also matches it on screen.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.Installments
  alias CashLens.Users.User
  alias CashLensWeb.Formatters
  alias CashLensWeb.InstallmentLive.InstallmentData

  @commitments_shown 20

  @doc """
  The lines describing the installments screen for `user`, given its decoded
  query params (string keys).
  """
  @spec lines(User.t(), map()) :: [String.t()]
  def lines(%User{} = user, params) do
    filters = InstallmentData.filters_from_params(params)
    data = InstallmentData.load(user, filters)

    [
      filters_line(filters),
      month_line(data.month_metrics, data.reference_month),
      "Saldo devedor consolidado: #{money(data.balance.total)}",
      "Alívio no próximo mês: #{money(data.relief.total)}",
      "Projeção: " <> Enum.map_join(data.projection, " · ", &projected/1)
    ] ++ listed(data.commitments)
  end

  defp filters_line(filters) do
    "Filtros: tipo #{type(filters.type_filter)}, status #{status(filters.status_filter)}" <>
      search(filters.query)
  end

  defp type("all"), do: "todos"
  defp type(type), do: commitment_type(type)

  defp status("active"), do: "ativos"
  defp status("completed"), do: "concluídos"
  defp status("all"), do: "todos"

  defp search(""), do: ""
  defp search(query), do: ~s(, busca "#{printable(query)}")

  # The month's commitment and, after it, the types that take part in it.
  defp month_line(metrics, month) do
    by_type =
      for type <- Installments.commitment_types(),
          not Decimal.equal?(metrics.by_type[type].amount, 0),
          do: "#{commitment_type(type)} #{money(metrics.by_type[type].amount)}"

    "Compromisso do mês (#{month_year(month)}): #{money(metrics.total)}" <>
      if(by_type == [], do: "", else: " (#{Enum.join(by_type, "; ")})")
  end

  # `<mês>/<aa> R$ X`, as the screen's ribbon labels each month.
  defp projected(%{date: date, total: total}) do
    year = date.year |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{Formatters.month_label(date.month)}/#{year} #{money(total)}"
  end

  defp listed([]), do: ["Compromissos listados (0): nenhum"]

  defp listed(commitments) do
    [
      "Compromissos listados (#{length(commitments)}):"
      | fold(commitments, @commitments_shown, &commitment/1, &"… mais #{&1} compromissos")
    ]
  end

  defp commitment(group) do
    "- " <>
      Enum.join(
        [
          printable(group.description_pattern),
          commitment_type(group.commitment_type),
          "parcela #{money(Installments.parcel_value(group))}",
          "#{InstallmentData.progress_count(group)}/#{group.installments}",
          "saldo devedor #{money(group.outstanding)}",
          "termina #{ends(group.last_installment_date)}"
        ],
        " · "
      )
  end

  defp ends(%Date{} = last), do: month_year(last)
  # coveralls-ignore-next-line -- defensive, as on the screen: start_date is required.
  defp ends(_none), do: "—"
end
