defmodule CashLens.Transactions.Items do
  @moduledoc """
  User-scoped context for transaction line items (CL-90).

  Every function takes the `%CashLens.Users.User{}` it acts for first, reads
  through `Ownership.scope/2` and sets `user_id` on what it creates. Items are
  informational: an item write touches `transaction_items` only and triggers no
  balance rebuild, matcher or Oban job.
  """

  import Ecto.Query

  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Transactions.TransactionItem
  alias CashLens.Users.User

  @doc """
  Returns the items of `transaction` in insertion (`seq`) order, and `[]` when
  `transaction` does not belong to `user`.
  """
  def list_items(%User{} = user, %Transaction{id: transaction_id}) do
    case Ecto.UUID.cast(transaction_id) do
      {:ok, tx_id} ->
        TransactionItem
        |> Ownership.scope(user)
        |> where([i], i.transaction_id == ^tx_id)
        |> order_by([i], asc: i.seq)
        |> Repo.all()

      :error ->
        []
    end
  end

  @doc """
  Returns one of `user`'s items by id, or `nil` (also for a malformed id or
  another user's item).
  """
  def get_item(%User{} = user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, item_id} ->
        TransactionItem
        |> Ownership.scope(user)
        |> Repo.get(item_id)

      :error ->
        nil
    end
  end

  @doc """
  Creates an item on `transaction` owned by `user`.

  Returns `{:ok, item}` or `{:error, changeset}`, and `{:error, :not_found}`
  when `transaction` is not owned by `user`. `user_id` and `transaction_id`
  come from the arguments and never from `attrs`.
  """
  def create_item(%User{} = user, %Transaction{id: transaction_id}, attrs) when is_map(attrs) do
    if own_transaction?(user, transaction_id) do
      %TransactionItem{user_id: user.id, transaction_id: transaction_id}
      |> TransactionItem.changeset(attrs)
      |> Repo.insert()
    else
      {:error, :not_found}
    end
  end

  @doc """
  Updates one of `user`'s items. Re-fetches the item as `user`'s own; returns
  `{:error, :not_found}` and changes nothing when it is not `user`'s.
  """
  def update_item(%User{} = user, %TransactionItem{id: id}, attrs) when is_map(attrs) do
    case get_item(user, id) do
      nil ->
        {:error, :not_found}

      %TransactionItem{} = owned ->
        owned
        |> TransactionItem.changeset(attrs)
        |> Repo.update()
    end
  end

  @doc """
  Deletes one of `user`'s items. Re-fetches the item as `user`'s own; returns
  `{:error, :not_found}` and changes nothing when it is not `user`'s.
  """
  def delete_item(%User{} = user, %TransactionItem{id: id}) do
    case get_item(user, id) do
      nil -> {:error, :not_found}
      %TransactionItem{} = owned -> Repo.delete(owned)
    end
  end

  @doc "Returns a changeset for building the item form."
  def change_item(%TransactionItem{} = item, attrs \\ %{}) do
    TransactionItem.changeset(item, attrs)
  end

  @doc """
  Pure summary of `items` against the transaction's signed `amount`.

  Returns `%{items_total: Decimal.t(), remaining: Decimal.t(), status: status}`,
  where `remaining = amount − items_total` and `status` is:

    * `:empty` — `items` is `[]`
    * `:complete` — `remaining` is zero (`Decimal.eq?/2`)
    * `:partial` — `remaining` is non-zero with the same sign as `amount`
    * `:over` — `remaining` has the opposite sign from `amount`, or is non-zero
      when `amount` is zero
  """
  def summarize(%Decimal{} = amount, items) when is_list(items) do
    items_total =
      Enum.reduce(items, Decimal.new("0.00"), fn %{amount: item_amount}, acc ->
        Decimal.add(acc, item_amount)
      end)

    remaining = Decimal.sub(amount, items_total)
    status = status_for(amount, items, remaining)

    %{items_total: items_total, remaining: remaining, status: status}
  end

  defp status_for(_amount, [], _remaining), do: :empty

  defp status_for(amount, _items, remaining) do
    cond do
      Decimal.eq?(remaining, 0) ->
        :complete

      not Decimal.eq?(amount, 0) and Decimal.negative?(remaining) == Decimal.negative?(amount) ->
        :partial

      true ->
        :over
    end
  end

  defp own_transaction?(%User{} = user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, tx_id} ->
        Transaction
        |> Ownership.scope(user)
        |> where([t], t.id == ^tx_id)
        |> Repo.exists?()

      :error ->
        false
    end
  end
end
