defmodule CashLens.MercadoLivre do
  @moduledoc """
  Imports scraped Mercado Livre orders (`statements/mercado_livre_compras.json`)
  as individual transactions on a dedicated order-ledger account.
  """

  import Ecto.Query, warn: false

  alias CashLens.Accounts
  alias CashLens.Accounts.Account
  alias CashLens.MercadoLivre.OrderFile
  alias CashLens.MercadoLivre.OrderLinks
  alias CashLens.MercadoLivre.OrderMatcher
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @account_name "Mercado Livre"
  @bank_name "Mercado Livre"

  defdelegate link_orders(user, line_id, order_ids), to: CashLens.MercadoLivre.OrderLinks
  defdelegate unlink_order(user, order_id), to: CashLens.MercadoLivre.OrderLinks
  defdelegate auto_link(user), to: CashLens.MercadoLivre.OrderMatcher

  @candidate_window_days 30
  @candidate_limit 50

  @doc """
  True when `transaction` is a Mercado Livre paying line for `user`: an eligible
  line by `OrderLinks.eligible_line?/2` whose description matches
  `OrderMatcher.ml_description?/1`, or that already has a linked order.
  """
  def paying_line?(%User{} = user, %Transaction{} = transaction) do
    case with_account(user, transaction) do
      %Transaction{account: %Account{}} = line ->
        OrderLinks.eligible_line?(user, line) and
          (OrderMatcher.ml_description?(line.description) or has_linked_orders?(user, line))

      _ ->
        false
    end
  end

  @doc """
  The orders linked to `line`, oldest first.
  """
  def list_linked_orders(%User{} = user, %Transaction{id: line_id}) do
    Repo.all(
      from t in Ownership.scope(Transaction, user),
        join: a in assoc(t, :account),
        where: a.is_order_ledger == true,
        where: t.parent_transaction_id == ^line_id,
        order_by: [asc: t.date, asc: t.id]
    )
  end

  @doc """
  The user's unlinked orders dated within #{@candidate_window_days} days either
  side of `line`, those whose amount equals the line's remainder first, then by
  distance in days to the line date; at most #{@candidate_limit} rows.
  """
  def list_candidate_orders(%User{} = user, %Transaction{} = line) do
    remainder = remainder(line, list_linked_orders(user, line))
    from_date = Date.add(line.date, -@candidate_window_days)
    to_date = Date.add(line.date, @candidate_window_days)

    Repo.all(
      from t in Ownership.scope(Transaction, user),
        join: a in assoc(t, :account),
        where: a.is_order_ledger == true,
        where: is_nil(t.parent_transaction_id),
        where: t.date >= ^from_date and t.date <= ^to_date,
        order_by: [
          desc: t.amount == ^remainder,
          asc: fragment("abs(? - ?::date)", t.date, ^line.date),
          asc: t.date,
          asc: t.id
        ],
        limit: @candidate_limit
    )
  end

  @doc """
  The part of `line`'s amount its `linked_orders` do not explain yet.
  """
  def remainder(%Transaction{amount: amount}, linked_orders) do
    Enum.reduce(linked_orders, amount, &Decimal.sub(&2, &1.amount))
  end

  defp has_linked_orders?(%User{} = user, %Transaction{id: line_id}) do
    Repo.exists?(
      from t in Ownership.scope(Transaction, user),
        join: a in assoc(t, :account),
        where: a.is_order_ledger == true,
        where: t.parent_transaction_id == ^line_id
    )
  end

  defp with_account(_user, %Transaction{account: %Account{}} = transaction), do: transaction

  defp with_account(%User{} = user, %Transaction{account_id: account_id} = transaction) do
    account = Repo.one(from a in Ownership.scope(Account, user), where: a.id == ^account_id)
    %{transaction | account: account}
  end

  @doc """
  Imports orders from the JSON file at `path` for `user`.

  Finds or creates the user's `Mercado Livre` order-ledger account
  (`is_order_ledger: true`, `accepts_import: false`, `balance: 0`) and inserts
  each non-zero, date-valid order not already present by `external_id`.

  Accepts `opts`:
  - `:reference_date` - base date for ambiguous partial dates (e.g. "13 de fev.")
  - `:clean` - when `true`, deletes all unlinked transactions (`is_nil(parent_transaction_id)`)
    on the user's order-ledger account before importing.

  Returns `{:ok, %{cleaned: count, imported: n, existing: n, skipped: n, account_created: bool}}`
  or `{:error, reason}`.
  """
  def import_orders(%User{} = user, path, opts \\ []) do
    with {:ok, %{orders: orders, skipped: skipped}} <- OrderFile.parse_file(path, opts) do
      {account, account_created} = ensure_ledger_account!(user)

      cleaned =
        if Keyword.get(opts, :clean, false) do
          clean_unlinked_orders(user, account)
        else
          0
        end

      {imported, existing} = insert_orders(user, account, orders)

      {:ok,
       %{
         cleaned: cleaned,
         imported: imported,
         existing: existing,
         skipped: skipped,
         account_created: account_created
       }}
    end
  end

  defp clean_unlinked_orders(%User{} = user, %Account{} = account) do
    query =
      from t in Ownership.scope(Transaction, user),
        where: t.account_id == ^account.id and is_nil(t.parent_transaction_id)

    {count, _} = Repo.delete_all(query)
    count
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
