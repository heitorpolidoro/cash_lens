defmodule CashLens.ExchangeRates do
  @moduledoc """
  Exchange rates to BRL, per user (CL-112).

  An account may hold its money in another currency (`Account.currency`). Every
  balance total converts such an account to BRL at the latest stored rate of
  its currency: `latest_rates/1` reads them (BRL is always `1`), `convert/3`
  converts one amount, and `sum_in_brl/2` converts and sums a list of
  `{amount, currency}` pairs.

  A currency with no stored rate is never counted as BRL: its amounts are left
  out of the total and a warning naming the currency is logged.

  Rates are written by `CashLens.Workers.RefreshExchangeRatesWorker` through
  `upsert_rate/3`; a failed fetch writes nothing, so the last known rate stays.
  """

  import Ecto.Query, warn: false

  alias CashLens.ExchangeRates.ExchangeRate
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Users.User

  require Logger

  @base "BRL"

  @typedoc "Currency code => BRL per one unit of it."
  @type rates :: %{String.t() => Decimal.t()}

  @doc "The user's latest rates by currency, always with `\"BRL\" => 1`."
  @spec latest_rates(User.t()) :: rates()
  def latest_rates(%User{} = user) do
    ExchangeRate
    |> Ownership.scope(user)
    |> select([r], {r.currency, r.rate})
    |> Repo.all()
    |> Map.new()
    |> Map.put(@base, Decimal.new(1))
  end

  @doc """
  The rates needed to convert amounts in `currencies`: `latest_rates/1` when
  any of them is not BRL, else `%{"BRL" => 1}` without touching the database.
  """
  @spec rates_for(User.t(), Enumerable.t()) :: rates()
  def rates_for(%User{} = user, currencies) do
    if Enum.all?(currencies, &(&1 in [@base, nil])),
      do: %{@base => Decimal.new(1)},
      else: latest_rates(user)
  end

  @doc "The user's stored rate row for `currency`, or `nil`."
  @spec get_rate(User.t(), String.t()) :: ExchangeRate.t() | nil
  def get_rate(%User{} = user, currency) do
    ExchangeRate |> Ownership.scope(user) |> Repo.get_by(currency: currency)
  end

  @doc """
  Stores `currency`'s fetched rate (`%{rate: Decimal, quoted_on: Date}`) for
  `user`, replacing the row already there.
  """
  @spec upsert_rate(User.t(), String.t(), map()) ::
          {:ok, ExchangeRate.t()} | {:error, Ecto.Changeset.t()}
  def upsert_rate(%User{} = user, currency, %{rate: rate, quoted_on: quoted_on}) do
    attrs = %{
      currency: currency,
      rate: rate,
      quoted_on: quoted_on,
      fetched_at: DateTime.utc_now(:second)
    }

    %ExchangeRate{user_id: user.id}
    |> ExchangeRate.changeset(attrs)
    |> Repo.insert(
      on_conflict: {:replace, [:rate, :quoted_on, :fetched_at, :updated_at]},
      conflict_target: [:user_id, :currency],
      returning: true
    )
  end

  @doc """
  `amount` (in `currency`) in BRL: multiplied by the rate and rounded half-up to
  2 decimal places. A BRL amount is returned as it is; `nil` counts as zero.
  Returns `nil` when `rates` has no rate for `currency`.
  """
  @spec convert(Decimal.t() | nil, String.t() | nil, rates()) :: Decimal.t() | nil
  def convert(nil, currency, rates), do: convert(Decimal.new(0), currency, rates)
  def convert(amount, currency, _rates) when currency in [@base, nil], do: amount

  def convert(amount, currency, rates) do
    case Map.fetch(rates, currency) do
      {:ok, rate} -> amount |> Decimal.mult(rate) |> Decimal.round(2, :half_up)
      :error -> nil
    end
  end

  @doc """
  The BRL sum of `{amount, currency}` pairs, each converted before summing.
  Amounts in a currency without a rate are left out, with one warning per such
  currency. Pass `warn: false` when the caller already warned.
  """
  @spec sum_in_brl([{Decimal.t() | nil, String.t() | nil}], rates(), keyword()) :: Decimal.t()
  def sum_in_brl(entries, rates, opts \\ []) do
    if Keyword.get(opts, :warn, true), do: warn_missing(Enum.map(entries, &elem(&1, 1)), rates)

    Enum.reduce(entries, Decimal.new(0), fn {amount, currency}, total ->
      case convert(amount, currency, rates) do
        nil -> total
        converted -> Decimal.add(total, converted)
      end
    end)
  end

  @doc """
  Logs one warning per currency in `currencies` that `rates` cannot convert,
  and returns those currencies, sorted.
  """
  @spec warn_missing([String.t() | nil], rates()) :: [String.t()]
  def warn_missing(currencies, rates) do
    missing =
      currencies
      |> Enum.reject(&(&1 in [@base, nil] or Map.has_key?(rates, &1)))
      |> Enum.uniq()
      |> Enum.sort()

    Enum.each(missing, fn currency ->
      Logger.warning(
        "No exchange rate stored for #{currency}: its amounts are left out of the BRL total"
      )
    end)

    missing
  end
end
