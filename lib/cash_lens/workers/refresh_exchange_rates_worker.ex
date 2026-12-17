defmodule CashLens.Workers.RefreshExchangeRatesWorker do
  @moduledoc """
  Refreshes the BRL exchange rate of every currency some enabled user holds an
  account in (CL-112).

  For each enabled user, pinned with `Repo.with_user/2`, it reads the distinct
  non-BRL currencies of their accounts (closed ones included). Each distinct
  currency is fetched from Frankfurter **once per run** and stored for every
  user holding it. A currency whose fetch fails keeps its stored rows, is
  logged, and makes the job return an error so Oban retries; the others are
  still stored. A run with no foreign-currency account makes no request.

  Runs at boot (`CashLens.Application`, behind
  `:refresh_exchange_rates_on_boot`), daily through `Oban.Plugins.Cron`, and
  after an account is saved with a non-BRL currency (`CashLens.Accounts`).

  Unique for an hour while waiting to run, so a burst of saves queues one
  refresh; a job already executing does not stand in for a later request.
  """
  use Oban.Worker,
    queue: :default,
    max_attempts: 3,
    unique: [period: 3600, states: [:available, :scheduled]]

  alias CashLens.Accounts
  alias CashLens.ExchangeRates
  alias CashLens.ExchangeRates.Client
  alias CashLens.Repo
  alias CashLens.Users

  require Logger

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    failed =
      Users.list_enabled_users()
      |> holders_by_currency()
      |> Enum.reject(fn {currency, holders} -> refresh(currency, holders) == :ok end)
      |> Enum.map(&elem(&1, 0))

    case failed do
      [] -> :ok
      currencies -> {:error, "exchange rate fetch failed for #{Enum.join(currencies, ", ")}"}
    end
  end

  # %{"USD" => [user, ...]}, currencies sorted so a run is deterministic.
  defp holders_by_currency(users) do
    users
    |> Enum.flat_map(fn user ->
      user.id
      |> Repo.with_user(fn -> Accounts.foreign_currencies(user) end)
      |> Enum.map(&{&1, user})
    end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.sort_by(&elem(&1, 0))
  end

  defp refresh(currency, holders) do
    case Client.fetch(currency) do
      {:ok, quote} ->
        Enum.each(holders, &store(&1, currency, quote))
        :ok

      {:error, reason} ->
        Logger.warning(
          "EXCHANGE RATES: fetching #{currency} failed (#{inspect(reason)}); keeping the last known rate"
        )

        :error
    end
  end

  defp store(user, currency, quote) do
    Repo.with_user(user.id, fn ->
      case ExchangeRates.upsert_rate(user, currency, quote) do
        {:ok, _rate} ->
          :ok

        {:error, changeset} ->
          Logger.error(
            "EXCHANGE RATES: could not store #{currency}: #{inspect(changeset.errors)}"
          )
      end
    end)
  end

  @doc """
  Queues a refresh. Never fails the caller: a saved account or a booted app has
  done its job, and the daily run will catch up.
  """
  def enqueue do
    %{}
    |> __MODULE__.new()
    |> oban().insert()
    |> case do
      {:ok, _job} ->
        :ok

      {:error, reason} ->
        Logger.error("EXCHANGE RATES: could not enqueue a refresh: #{inspect(reason)}")
        :ok
    end
  end

  defp oban, do: Application.get_env(:cash_lens, :oban_module, Oban)
end
