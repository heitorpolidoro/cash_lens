defmodule CashLens.MercadoLivre.OrderFile do
  @moduledoc """
  Pure parser for the Mercado Livre purchase scrape JSON file
  (`statements/mercado_livre_compras.json`).

  Turns a JSON array of `{orderId, title, priceStr, dateStr, url}` objects into
  deduplicated order maps (`%{key, amount, date, description}`) and a count of
  skipped entries (zero amount or unparseable date/amount).
  """

  @date_regex ~r/^(\d{1,2})\s+de\s+([a-zçáéíóúâêô]+)\.?(?:\s+de\s+(\d{4}))?$/iu

  @doc """
  Reads and parses the file at `path`.

  If `:reference_date` is not given in `opts`, defaults to the file's modification
  date (or `Date.utc_today()` if stat fails).
  """
  def parse_file(path, opts \\ []) do
    with {:ok, content} <- File.read(path) do
      ref_date = Keyword.get_lazy(opts, :reference_date, fn -> file_mtime_date(path) end)
      parse(content, Keyword.put(opts, :reference_date, ref_date))
    end
  end

  @doc """
  Parses a JSON string into `{:ok, %{orders: [map], skipped: non_neg_integer}}`
  or `{:error, :invalid_json | :invalid_format}`.
  """
  def parse(content, opts \\ []) when is_binary(content) do
    ref_date = Keyword.get_lazy(opts, :reference_date, &Date.utc_today/0)

    case Jason.decode(content) do
      {:ok, list} when is_list(list) ->
        if Enum.all?(list, &is_map/1) do
          {:ok, parse_entries(list, ref_date)}
        else
          {:error, :invalid_format}
        end

      {:ok, _other} ->
        {:error, :invalid_format}

      {:error, _} ->
        {:error, :invalid_json}
    end
  end

  @month_prefixes [
    {"jan", 1},
    {"fev", 2},
    {"mar", 3},
    {"abr", 4},
    {"mai", 5},
    {"jun", 6},
    {"jul", 7},
    {"ago", 8},
    {"set", 9},
    {"out", 10},
    {"nov", 11},
    {"dez", 12}
  ]

  defp parse_entries(entries, ref_date) do
    {orders_rev, _seen, skipped} =
      Enum.reduce(entries, {[], MapSet.new(), 0}, &accumulate_entry(&1, &2, ref_date))

    %{orders: Enum.reverse(orders_rev), skipped: skipped}
  end

  defp accumulate_entry(entry, {acc, seen, skipped}, ref_date) do
    case parse_entry(entry, ref_date) do
      {:ok, order} ->
        if MapSet.member?(seen, order.key) do
          {acc, seen, skipped}
        else
          {[order | acc], MapSet.put(seen, order.key), skipped}
        end

      :skip ->
        {acc, seen, skipped + 1}
    end
  end

  defp parse_entry(entry, ref_date) do
    key = entry |> Map.get("orderId") |> to_clean_string()
    title = entry |> Map.get("title") |> to_clean_string()
    price_str = entry |> Map.get("priceStr") |> to_clean_string()
    date_str = entry |> Map.get("dateStr") |> to_clean_string()

    with true <- key != "",
         {:ok, positive_amount} <- parse_positive_amount(price_str),
         {:ok, date} <- parse_pt_date(date_str, ref_date) do
      title_or_default = if title == "", do: "Produto Mercado Livre", else: title

      {:ok,
       %{
         key: key,
         amount: Decimal.negate(positive_amount),
         date: date,
         description: "#{title_or_default} (##{key})"
       }}
    else
      _ -> :skip
    end
  end

  defp to_clean_string(val) when is_binary(val), do: String.trim(val)
  defp to_clean_string(val) when is_integer(val), do: Integer.to_string(val)
  defp to_clean_string(_), do: ""

  defp parse_positive_amount(str) do
    normalized =
      str
      |> String.replace(".", "")
      |> String.replace(",", ".")
      |> String.trim()

    case Decimal.parse(normalized) do
      {dec, ""} ->
        if Decimal.gt?(dec, 0), do: {:ok, dec}, else: :error

      _ ->
        :error
    end
  end

  defp parse_pt_date(date_str, %Date{} = ref_date) do
    clean = date_str |> String.downcase() |> String.trim()

    case Regex.run(@date_regex, clean) do
      [_, day_str, month_name, year_str] when year_str != "" ->
        build_date_with_year(day_str, month_name, year_str)

      [_, day_str, month_name] ->
        build_date_from_reference(day_str, month_name, ref_date)

      _ ->
        :error
    end
  end

  defp build_date_with_year(day_str, month_name, year_str) do
    with {:ok, month} <- month_number(month_name) do
      Date.new(String.to_integer(year_str), month, String.to_integer(day_str))
    end
  end

  defp build_date_from_reference(day_str, month_name, %Date{} = ref_date) do
    with {:ok, month} <- month_number(month_name) do
      day = String.to_integer(day_str)

      year =
        if {month, day} > {ref_date.month, ref_date.day},
          do: ref_date.year - 1,
          else: ref_date.year

      Date.new(year, month, day)
    end
  end

  defp month_number(name) do
    case Enum.find(@month_prefixes, fn {prefix, _num} -> String.starts_with?(name, prefix) end) do
      {_prefix, num} -> {:ok, num}
      nil -> :error
    end
  end

  defp file_mtime_date(path) do
    case File.stat(path, time: :posix) do
      {:ok, %File.Stat{mtime: mtime}} ->
        mtime |> DateTime.from_unix!() |> DateTime.to_date()

      _ ->
        Date.utc_today()
    end
  end
end
