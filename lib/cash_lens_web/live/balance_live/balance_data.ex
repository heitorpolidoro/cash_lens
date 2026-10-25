defmodule CashLensWeb.BalanceLive.BalanceData do
  @moduledoc """
  The data behind the balances screen (`/balances`): its filters and the rows
  and totals they select.

  The filters live in the URL query string. `CashLensWeb.BalanceLive.Index`
  reads them with `filters_from_params/2` on every `handle_params` and writes
  them with `to_query/2`, so a reload or a shared link shows the same rows. The
  assistant's screen summary reads the same params through the same calls, so
  it describes exactly what the screen shows.

  A filter map always holds `"year"`, `"month"` and `"account_id"`, each a
  string, as `CashLens.Accounting.list_balances/2` takes them: an empty value
  means "all".
  """

  alias CashLens.Accounting
  alias CashLens.Users.User

  # The keys a URL may set, in alphabetical order so `to_query/2` writes them
  # in the same order every time.
  @keys ~w(account_id month year)

  @doc """
  The filters for `params` (decoded query params, string keys; a list of
  `{key, value}` pairs is read the same way).

  An **absent** `year`/`month` is `today`'s year/month, the screen's default
  view; a **present empty** one means every year/month. `year` has four
  digits, `month` is 1 to 12, kept without a leading zero, and `account_id`
  is a UUID or empty. Any other key is dropped, and a value that is not a
  string or not valid for its key leaves that key at its default. It never
  raises.
  """
  @spec filters_from_params(term(), Date.t()) :: %{String.t() => String.t()}
  def filters_from_params(params, %Date{} = today) do
    params = to_map(params)

    Map.new(@keys, fn key ->
      default = Map.fetch!(defaults(today), key)

      case Map.fetch(params, key) do
        {:ok, value} -> {key, valid(key, value) || default}
        :error -> {key, default}
      end
    end)
  end

  @doc """
  The filters that differ from the default view as query pairs, in
  alphabetical key order, keeping empty values: `[]` for the default view,
  `[{"month", ""}, {"year", ""}]` for every period of every account.
  `filters_from_params(to_query(filters, today), today)` gives `filters` back
  for any map `filters_from_params/2` built.
  """
  @spec to_query(map(), Date.t()) :: [{String.t(), String.t()}]
  def to_query(filters, %Date{} = today) do
    defaults = defaults(today)
    canonical = filters_from_params(filters, today)

    @keys
    |> Enum.map(&{&1, Map.fetch!(canonical, &1)})
    |> Enum.reject(fn {key, value} -> value == Map.fetch!(defaults, key) end)
  end

  @doc """
  The balances `filters` select for `user`, split as the screen groups them:
  `:cash_balances`, `:card_balances` and their `:totals` (`:cash`, `:cards`).
  """
  @spec load(User.t(), map()) :: map()
  def load(%User{} = user, filters) do
    {card_balances, cash_balances} =
      user
      |> Accounting.list_balances(filters)
      |> Enum.split_with(&credit_card?/1)

    %{
      cash_balances: cash_balances,
      card_balances: card_balances,
      totals: %{cash: totals(cash_balances), cards: totals(card_balances)}
    }
  end

  @doc """
  Each column of `balances` summed, with how many rows there are.
  """
  @spec totals([map()]) :: map()
  def totals(balances) do
    Enum.reduce(balances, empty_totals(), fn balance, totals ->
      %{
        count: totals.count + 1,
        initial_balance: Decimal.add(totals.initial_balance, balance.initial_balance),
        income: Decimal.add(totals.income, balance.income),
        expenses: Decimal.add(totals.expenses, balance.expenses),
        transfers_in: Decimal.add(totals.transfers_in, balance.transfers_in),
        transfers_out: Decimal.add(totals.transfers_out, balance.transfers_out),
        final_balance: Decimal.add(totals.final_balance, balance.final_balance)
      }
    end)
  end

  defp empty_totals do
    zero = Decimal.new(0)

    %{
      count: 0,
      initial_balance: zero,
      income: zero,
      expenses: zero,
      transfers_in: zero,
      transfers_out: zero,
      final_balance: zero
    }
  end

  # A balance whose account was deleted is listed with the cash accounts: there
  # is no evidence it ever belonged to a credit card.
  defp credit_card?(%{account: %{is_credit_card: true}}), do: true
  defp credit_card?(_balance), do: false

  defp defaults(today) do
    %{
      "account_id" => "",
      "month" => Integer.to_string(today.month),
      "year" => Integer.to_string(today.year)
    }
  end

  defp to_map(params) when is_map(params), do: params

  defp to_map(params) when is_list(params),
    do: for({key, value} when is_binary(key) <- params, into: %{}, do: {key, value})

  defp to_map(_params), do: %{}

  # The value to keep for `key`, or nil to fall back to the default.
  defp valid(_key, ""), do: ""
  defp valid(_key, value) when not is_binary(value), do: nil
  defp valid("year", value), do: if(value =~ ~r/\A[0-9]{4}\z/, do: value)
  defp valid("month", value), do: month(value)
  defp valid("account_id", value), do: uuid(value)

  defp month(value) do
    case Integer.parse(value) do
      {month, ""} when month in 1..12 -> Integer.to_string(month)
      _ -> nil
    end
  end

  # Only the 36-character form: `Ecto.UUID.cast/1` would also take any 16-byte
  # string as a raw UUID.
  defp uuid(value) when byte_size(value) == 36 do
    case Ecto.UUID.cast(value) do
      {:ok, uuid} -> uuid
      :error -> nil
    end
  end

  defp uuid(_value), do: nil
end
