defmodule CashLens.MercadoLivre do
  @moduledoc """
  Imports scraped Mercado Livre orders (`statements/mercado_livre_compras.json`)
  as individual transactions on a dedicated order-ledger account.
  """

  import Ecto.Query, warn: false

  alias CashLens.Accounts
  alias CashLens.Accounts.Account
  alias CashLens.MercadoLivre.OrderFile
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @account_name "Mercado Livre"
  @bank_name "Mercado Livre"

  defdelegate link_orders(user, line_id, order_ids), to: CashLens.MercadoLivre.OrderLinks
  defdelegate unlink_order(user, order_id), to: CashLens.MercadoLivre.OrderLinks
  defdelegate auto_link(user), to: CashLens.MercadoLivre.OrderMatcher

  @doc """
  Imports orders from the JSON file at `path` for `user`.

  Finds or creates the user's `Mercado Livre` order-ledger account
  (`is_order_ledger: true`, `accepts_import: false`, `balance: 0`) and inserts
  each non-zero, date-valid order not already present by `external_id`.

  Returns `{:ok, %{imported: n, existing: n, skipped: n, account_created: bool}}`
  or `{:error, reason}`.
  """
  def import_orders(%User{} = user, path, opts \\ []) do
    with {:ok, %{orders: orders, skipped: skipped}} <- OrderFile.parse_file(path, opts) do
      {account, account_created} = ensure_ledger_account!(user)
      {imported, existing} = insert_orders(user, account, orders)

      {:ok,
       %{
         imported: imported,
         existing: existing,
         skipped: skipped,
         account_created: account_created
       }}
    end
  end

  defp insert_orders(user, account, orders) do
    Enum.reduce(orders, {0, 0}, fn order, {imp, exist} ->
      case insert_order(user, account, order) do
        :imported -> {imp + 1, exist}
        :existing -> {imp, exist + 1}
      end
    end)
  end

  defp ensure_ledger_account!(%User{} = user) do
    query =
      from a in Ownership.scope(Account, user),
        where: a.is_order_ledger == true and a.bank == ^@bank_name,
        order_by: [asc: a.inserted_at],
        limit: 1

    case Repo.one(query) do
      %Account{} = account ->
        {account, false}

      nil ->
        {:ok, account} =
          Accounts.create_account(user, %{
            name: @account_name,
            bank: @bank_name,
            is_order_ledger: true,
            is_credit_card: false,
            accepts_import: false,
            balance: Decimal.new("0")
          })

        {account, true}
    end
  end

  defp insert_order(%User{} = user, %Account{} = account, order) do
    exists? =
      Repo.exists?(
        from t in Ownership.scope(Transaction, user),
          where: t.account_id == ^account.id and t.external_id == ^order.key
      )

    if exists? do
      :existing
    else
      attrs = %{
        account_id: account.id,
        date: order.date,
        amount: order.amount,
        description: order.description,
        source: "file",
        external_id: order.key
      }

      changeset = Transaction.changeset(%Transaction{user_id: user.id}, attrs)

      case Repo.insert(
             changeset,
             on_conflict: :nothing,
             conflict_target:
               {:unsafe_fragment, "(account_id, external_id) WHERE external_id IS NOT NULL"}
           ) do
        {:ok, %Transaction{id: nil}} -> :existing
        {:ok, %Transaction{}} -> :imported
        {:error, _changeset} -> :existing
      end
    end
  end
end
