defmodule CashLens.ExchangeRatesFixtures do
  @moduledoc """
  Fixtures for exchange rates and foreign-currency accounts (CL-112).
  """

  alias CashLens.Accounting
  alias CashLens.ExchangeRates
  alias CashLens.Tenancy

  @doc "Stores `rate` (a string) for `currency` and `user` (default: the pinned one)."
  def exchange_rate_fixture(currency, rate, attrs \\ %{}) do
    {user, _attrs} = Tenancy.pop_user(attrs)
    user = user_struct(user)

    {:ok, row} =
      Tenancy.acting_as(user, fn ->
        ExchangeRates.upsert_rate(user, currency, %{
          rate: Decimal.new(rate),
          quoted_on: ~D[2026-11-27]
        })
      end)

    row
  end

  @doc """
  The spec's fixture: a BRL account at 1000.00 and a USD account at 100.00,
  each with its balance rows rebuilt up to the current month. Options:

    * `:rate` — a USD rate to store (string), none by default;
    * `:usd` — extra attributes of the USD account (e.g. `is_investment: true`).

  Returns `%{user: user, brl: account, usd: account}`.
  """
  def brl_and_usd_accounts_fixture(opts \\ []) do
    user = user_struct(Tenancy.current_user())

    brl =
      CashLens.AccountsFixtures.account_fixture(%{
        user: user,
        name: "Conta Real",
        balance: "1000.00"
      })

    usd =
      CashLens.AccountsFixtures.account_fixture(
        Map.merge(
          %{user: user, name: "Conta Dólar", balance: "100.00", currency: "USD"},
          Map.new(Keyword.get(opts, :usd, %{}))
        )
      )

    Tenancy.acting_as(user, fn ->
      Accounting.rebuild_account_balances(user, brl.id)
      Accounting.rebuild_account_balances(user, usd.id)
    end)

    if rate = Keyword.get(opts, :rate), do: exchange_rate_fixture("USD", rate, %{user: user})

    %{user: user, brl: brl, usd: usd}
  end

  defp user_struct(%CashLens.Users.User{} = user), do: user
  defp user_struct(%{id: id}), do: %CashLens.Users.User{id: id}
end
