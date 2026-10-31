defmodule CashLens.MercadoLivre.OrderMatcher do
  @moduledoc """
  Automatic 1-to-1 matcher for Mercado Livre orders and the bank/card
  transactions that paid them.
  """

  import Ecto.Query, warn: false

  alias CashLens.MercadoLivre.OrderLinks
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @candidate_description_regex ~r/mercado\s*(?:livre|pago)|mercadolivre|mercadopago/i
  @installment_marker_regex ~r/\b(?:parc|parcela)\s*\d+\s*\/\s*\d+\b/i

  @doc """
  Runs the automatic matcher for `user`.

  Returns `%{linked: non_neg_integer, ambiguous: non_neg_integer, unmatched: non_neg_integer}`.
  """
  def auto_link(%User{} = user) do
    unlinked_orders = fetch_unlinked_orders(user)
    candidate_lines = fetch_candidate_lines(user)

    order_matches =
      Map.new(unlinked_orders, fn order ->
        matched =
          Enum.filter(candidate_lines, fn line ->
            matches?(order, line)
          end)

        {order.id, matched}
      end)

    line_matches =
      Map.new(candidate_lines, fn line ->
        matched =
          Enum.filter(unlinked_orders, fn order ->
            matches?(order, line)
          end)

        {line.id, matched}
      end)

    {pairs, ambiguous_orders, unmatched_orders} =
      Enum.reduce(unlinked_orders, {[], [], []}, fn order, acc ->
        matching_lines = Map.get(order_matches, order.id, [])
        classify_order(order, matching_lines, line_matches, acc)
      end)

    {:ok, _} =
      Repo.transaction(fn ->
        Enum.each(pairs, fn {order, line} ->
          {:ok, _} = OrderLinks.link_orders(user, line.id, [order.id])
        end)
      end)

    %{
      linked: length(pairs),
      ambiguous: length(ambiguous_orders),
      unmatched: length(unmatched_orders)
    }
  end

  defp matches?(%Transaction{} = order, %Transaction{} = line) do
    Decimal.equal?(order.amount, line.amount) and
      abs(Date.diff(order.date, line.date)) <= 5
  end

  defp fetch_unlinked_orders(%User{} = user) do
    query =
      from t in Ownership.scope(Transaction, user),
        join: a in assoc(t, :account),
        where: a.is_order_ledger == true,
        where: is_nil(t.parent_transaction_id),
        order_by: [asc: t.date, asc: t.id],
        preload: [:account]

    Repo.all(query)
  end

  defp fetch_candidate_lines(%User{} = user) do
    linked_parent_ids =
      from(c in Ownership.scope(Transaction, user),
        where: not is_nil(c.parent_transaction_id),
        distinct: true,
        select: c.parent_transaction_id
      )

    query =
      from t in Ownership.scope(Transaction, user),
        join: a in assoc(t, :account),
        where: a.is_order_ledger == false,
        where: t.amount < 0,
        where: is_nil(t.transfer_key),
        where: is_nil(t.installment_number),
        where: t.id not in subquery(linked_parent_ids),
        order_by: [asc: t.date, asc: t.id],
        preload: [:account]

    query
    |> Repo.all()
    |> Enum.filter(&candidate_line?(user, &1))
  end

  @doc """
  True when `description` matches the Mercado Livre / Mercado Pago pattern and
  carries no installment marker (`PARC 02/10`).
  """
  def ml_description?(description) when is_binary(description) do
    Regex.match?(@candidate_description_regex, description) and
      not Regex.match?(@installment_marker_regex, description)
  end

  def ml_description?(_description), do: false

  defp candidate_line?(%User{} = user, %Transaction{} = line) do
    ml_description?(line.description) and OrderLinks.eligible_line?(user, line)
  end

  defp classify_order(order, [], _line_matches, {pairs, amb, unm}) do
    {pairs, amb, [order | unm]}
  end

  defp classify_order(order, [single_line], line_matches, {pairs, amb, unm}) do
    case Map.get(line_matches, single_line.id, []) do
      [_single_order] -> {[{order, single_line} | pairs], amb, unm}
      _multiple -> {pairs, [order | amb], unm}
    end
  end

  defp classify_order(order, _multiple, _line_matches, {pairs, amb, unm}) do
    {pairs, [order | amb], unm}
  end
end
