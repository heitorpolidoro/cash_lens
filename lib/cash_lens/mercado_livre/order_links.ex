defmodule CashLens.MercadoLivre.OrderLinks do
  @moduledoc """
  Manual link and unlink between Mercado Livre orders and the bank/card
  transactions that paid them.
  """

  import Ecto.Query, warn: false

  alias CashLens.Categories
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @doc """
  Links one or several orders to the line that paid them.
  """
  def link_orders(%User{} = user, line_id, order_ids)
      when is_list(order_ids) and order_ids != [] do
    with {:ok, line} <- fetch_line(user, line_id),
         {:ok, orders} <- fetch_orders(user, order_ids),
         :ok <- validate_line_eligibility(user, line),
         :ok <- validate_orders(orders),
         :ok <- validate_sum(user, line, orders) do
      Repo.transaction(fn -> update_order_links(line, orders, order_ids) end)
    end
  end

  def link_orders(%User{}, _line_id, _order_ids), do: {:error, :not_found}

  defp update_order_links(line, orders, order_ids) do
    updated_map =
      Enum.reduce(orders, %{}, fn order, acc ->
        {:ok, updated} =
          order
          |> Ecto.Changeset.change(parent_transaction_id: line.id)
          |> Repo.update()

        Map.put(acc, updated.id, updated)
      end)

    Enum.map(order_ids, &Map.fetch!(updated_map, &1))
  end

  @doc """
  Unlinks an order by clearing its `parent_transaction_id`.
  """
  def unlink_order(%User{} = user, order_id) do
    query =
      from t in Ownership.scope(Transaction, user),
        where: t.id == ^order_id,
        preload: [:account]

    case Repo.one(query) do
      nil ->
        {:error, :not_found}

      %Transaction{account: %{is_order_ledger: false}} ->
        {:error, :not_an_order}

      %Transaction{parent_transaction_id: nil} = order ->
        {:ok, order}

      %Transaction{} = order ->
        order
        |> Ecto.Changeset.change(parent_transaction_id: nil)
        |> Repo.update()
    end
  end

  defp fetch_line(user, line_id) do
    query =
      from t in Ownership.scope(Transaction, user),
        where: t.id == ^line_id,
        preload: [:account]

    case Repo.one(query) do
      nil -> {:error, :not_found}
      line -> {:ok, line}
    end
  end

  defp fetch_orders(user, order_ids) do
    unique_ids = Enum.uniq(order_ids)

    query =
      from t in Ownership.scope(Transaction, user),
        where: t.id in ^unique_ids,
        preload: [:account]

    orders = Repo.all(query)

    if length(orders) == length(unique_ids) do
      {:ok, orders}
    else
      {:error, :not_found}
    end
  end

  @doc """
  Checks if a transaction is an eligible line for Mercado Livre order linking.
  """
  def eligible_line?(%User{} = user, %Transaction{} = line) do
    cond do
      line.account.is_order_ledger ->
        false

      Decimal.gte?(line.amount, 0) ->
        false

      not is_nil(line.transfer_key) ->
        false

      categorized_in_excluded_tree?(user, line.category_id) ->
        false

      has_non_order_child?(user, line.id) ->
        false

      true ->
        true
    end
  end

  defp validate_line_eligibility(user, line) do
    if eligible_line?(user, line), do: :ok, else: {:error, :invalid_line}
  end

  defp categorized_in_excluded_tree?(_user, nil), do: false

  defp categorized_in_excluded_tree?(user, category_id) do
    excluded_ids =
      ["transfer", "cartao-de-credito"]
      |> Enum.map(&Categories.get_category_by_slug(user, &1))
      |> Enum.reject(&is_nil/1)
      |> Enum.flat_map(&Categories.get_category_ids_with_children(user, &1.id))
      |> Enum.uniq()

    category_id in excluded_ids
  end

  defp has_non_order_child?(user, line_id) do
    query =
      from c in Ownership.scope(Transaction, user),
        join: a in assoc(c, :account),
        where: c.parent_transaction_id == ^line_id and a.is_order_ledger == false

    Repo.exists?(query)
  end

  defp validate_orders(orders) do
    cond do
      Enum.any?(orders, &(&1.account.is_order_ledger != true)) ->
        {:error, :not_an_order}

      Enum.any?(orders, &(not is_nil(&1.parent_transaction_id))) ->
        {:error, :already_linked}

      true ->
        :ok
    end
  end

  defp validate_sum(user, line, orders) do
    query =
      from t in Ownership.scope(Transaction, user),
        where: t.parent_transaction_id == ^line.id

    existing_orders = Repo.all(query)

    existing_sum =
      Enum.reduce(existing_orders, Decimal.new("0"), &Decimal.add(&2, &1.amount))

    new_sum =
      Enum.reduce(orders, Decimal.new("0"), &Decimal.add(&2, &1.amount))

    total_sum = Decimal.add(existing_sum, new_sum)

    if Decimal.equal?(total_sum, line.amount) do
      :ok
    else
      {:error, :amount_mismatch}
    end
  end
end
