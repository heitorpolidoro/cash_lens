defmodule CashLensWeb.TransactionLive.Filters do
  @moduledoc """
  The filters of the transactions screen (`/transactions`).

  The URL query string is where they live: `CashLensWeb.TransactionLive.Index`
  reads them with `from_params/1` on every `handle_params` and writes them with
  `to_query/1`, so a reload or a shared link shows the same list. The
  assistant's screen summary (`CashLens.Assistant.ScreenContext`) reads the
  same params through `from_params/1`, so only whitelisted, valid values ever
  reach a query.

  A filter map always holds every key of `defaults/0`, each a string. `period`
  is never read from a URL: it is the period select's value, derived from
  `month` and `year` by `sync_period/1`.
  """

  @defaults %{
    "search" => "",
    "period" => "",
    "account_id" => "",
    "category_id" => "",
    "date" => "",
    "date_from" => "",
    "date_to" => "",
    "amount" => "",
    "sort_order" => "desc",
    "type" => "",
    "month" => "",
    "year" => "",
    "unmatched_transfers" => ""
  }

  # The keys a URL may set, in alphabetical order so `to_query/1` writes them
  # in the same order every time.
  @param_keys ~w(account_id amount category_id date date_from date_to month search sort_order
                 type unmatched_transfers year)

  @date_keys ~w(date date_from date_to)

  # Free text is kept as typed, up to this many characters.
  @max_text_length 200

  @doc "The filters of the full statement, newest first."
  def defaults, do: @defaults

  @doc """
  The filter map for `params` (decoded query params, string keys): the
  defaults, overridden by each whitelisted key whose value is valid.

  Any other key is dropped, including `period`, which is recomputed from
  `month` and `year`. A value that is not a string, or not valid for its key,
  leaves that key at its default: `sort_order` is `asc` or `desc`; `type` is
  `debit` or `credit`; `month` is 1 to 12, kept without a leading zero; `year`
  has four digits; `date`, `date_from` and `date_to` are ISO-8601 dates;
  `account_id` is a UUID; `category_id` is a UUID or `"nil"` (uncategorized);
  `unmatched_transfers` is only `"true"`; `search` and `amount` are any text,
  cut to #{@max_text_length} characters. It never raises.
  """
  def from_params(params) when is_map(params) do
    @param_keys
    |> Enum.reduce(@defaults, fn key, filters ->
      case params |> Map.get(key) |> valid(key) do
        nil -> filters
        value -> Map.put(filters, key, value)
      end
    end)
    |> sync_period()
  end

  def from_params(_params), do: @defaults

  @doc """
  The non-default filters as query pairs, in alphabetical key order; `[]` when
  every filter is at its default. Values are written as `from_params/1` reads
  them, so `from_params(to_query(filters))` gives `filters` back for any map
  `from_params/1` built.
  """
  def to_query(filters) do
    canonical = from_params(filters)

    @param_keys
    |> Enum.map(&{&1, Map.fetch!(canonical, &1)})
    |> Enum.reject(fn {key, value} -> value == Map.fetch!(@defaults, key) end)
  end

  @doc """
  Whether anything narrows the statement down: any filter other than
  `sort_order` holds a value.
  """
  def active?(filters) do
    filters
    |> Map.drop(["sort_order"])
    |> Map.values()
    |> Enum.any?(&(&1 not in [nil, ""]))
  end

  @doc """
  The filters as the `CashLens.Transactions` list, count and summary functions
  take them (without the select-only `period`).
  """
  def map_filters(filters), do: Map.new(@param_keys, &{&1, filters[&1]})

  @doc """
  Sets `period` from `month` and `year`, keeping the period select in sync when
  they change by something other than the select itself (a URL, the month
  arrows, "Pendentes", "Limpar filtros").
  """
  def sync_period(filters) do
    case {filters["year"], filters["month"]} do
      {year, month} when year in [nil, ""] or month in [nil, ""] ->
        Map.put(filters, "period", "")

      {year, month} ->
        Map.put(filters, "period", "#{year}-#{String.pad_leading(month, 2, "0")}")
    end
  end

  # The value to keep for `key`, or nil to leave the default.
  defp valid(value, _key) when not is_binary(value), do: nil
  defp valid(value, "sort_order") when value in ["asc", "desc"], do: value
  defp valid(value, "type") when value in ["debit", "credit"], do: value
  defp valid("true", "unmatched_transfers"), do: "true"
  defp valid("nil", "category_id"), do: "nil"
  defp valid(value, key) when key in ["account_id", "category_id"], do: uuid(value)
  defp valid(value, key) when key in @date_keys, do: iso_date(value)
  defp valid(value, "month"), do: month(value)
  defp valid(value, "year"), do: if(value =~ ~r/\A[0-9]{4}\z/, do: value)
  defp valid(value, key) when key in ["search", "amount"], do: text(value)
  defp valid(_value, _key), do: nil

  # Only the 36-character form: `Ecto.UUID.cast/1` would also take any 16-byte
  # string as a raw UUID.
  defp uuid(value) when byte_size(value) == 36 do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp uuid(_value), do: nil

  defp iso_date(value) do
    case Date.from_iso8601(value) do
      {:ok, date} -> Date.to_iso8601(date)
      {:error, _reason} -> nil
    end
  end

  defp month(value) do
    case Integer.parse(value) do
      {month, ""} when month in 1..12 -> Integer.to_string(month)
      _ -> nil
    end
  end

  defp text(value), do: value |> String.replace_invalid() |> String.slice(0, @max_text_length)
end
