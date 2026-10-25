defmodule CashLens.Assistant.ScreenContext.Account do
  @moduledoc """
  The summary of an account's page (`/accounts/:id`) for
  `CashLens.Assistant.ScreenContext`: the lines after its `Tela:` line.

  The account comes from `CashLens.Accounts.get_account!/2` and its latest
  balance from `CashLens.Accounting.list_latest_balances/2`, both scoped to the
  user. The bank, colour, icon, parser type and ids never appear, as in the
  assistant's tools.
  """

  import CashLens.Assistant.ScreenContext.Format

  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Users.User

  @doc """
  The lines describing account `id` for `user`, or `:unmapped` when the screen
  would turn the id away: not a UUID, unknown, or another user's.
  """
  @spec lines(User.t(), String.t()) :: [String.t()] | :unmapped
  def lines(%User{} = user, id) do
    case fetch(user, id) do
      nil ->
        :unmapped

      account ->
        ["Nome: #{printable(account.name)}", "Tipo: #{kind(account)}"] ++
          closed(account) ++
          [
            # The "Saldo" the screen shows: the opening balance as registered.
            "Saldo inicial cadastrado: #{money(account.balance)}",
            latest(user, account)
          ]
    end
  end

  # Cast first, so a malformed id is no read and raises nothing.
  defp fetch(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Accounts.get_account!(user, uuid)
      :error -> nil
    end
  rescue
    Ecto.NoResultsError -> nil
  end

  defp kind(account) do
    base = if account.is_credit_card, do: "cartão de crédito", else: "conta"
    if account.is_investment, do: base <> ", investimento", else: base
  end

  defp closed(%{is_closed: true}), do: ["Situação: encerrada"]
  defp closed(_account), do: []

  defp latest(user, account) do
    user
    |> Accounting.list_latest_balances(accounts: [account], heal: false)
    |> Enum.find(&(&1.account_id == account.id))
    |> case do
      nil ->
        "Saldo mais recente: nenhum saldo registrado"

      balance ->
        period = Date.new!(balance.year, balance.month, 1)
        "Saldo mais recente: #{money(balance.final_balance)} (#{month_year(period)})"
    end
  end
end
