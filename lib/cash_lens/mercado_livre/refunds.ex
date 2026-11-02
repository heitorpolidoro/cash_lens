defmodule CashLens.MercadoLivre.Refunds do
  @moduledoc """
  Links a refund credit to the Mercado Livre order it reverses (CL-86).

  An *order* is a debit on one of the user's order-ledger accounts
  (`is_order_ledger`). A *refund* is a credit on one of the user's other
  accounts that is not part of a transfer or reimbursement pair; it points at
  its order through `refunded_order_id`. One refund reverses at most one order,
  and the refunds of one order never add up to more than its absolute amount.

  Linking gives the refund the order's category, and
  `CashLens.Transactions` carries later category changes of the order to its
  refunds. Unlinking keeps the refund's category.

  Every function takes the `%User{}` it acts for and reads through
  `CashLens.Ownership.scope/2`; an id that is not the user's is
  `{:error, :not_found}` (or no rows, for reads).
  """

  import Ecto.Query, warn: false

  alias CashLens.Accounts.Account
  alias CashLens.MercadoLivre.RejectedRefundOrderPair
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  # Descriptions (case-insensitive prefix) of the credits that get suggestions.
  @pattern "pix-envio devolvido - mercado pago"
  # How far before the refund an order may be dated to be suggested.
  @window_days 180
  @max_suggestions 5
  @search_limit 50

  @type link_error ::
          :not_found | :not_linkable | :already_linked | :exceeds_order_amount

  @doc """
  True when `transaction` (with its `:account` loaded) can be linked to an
  order as a refund: a credit on a non-ledger account that is neither a
  transfer nor a reimbursement. Says nothing about whether it is linked already.
  """
  def linkable?(%Transaction{account: %Account{is_order_ledger: ledger?}} = tx) do
    Decimal.gt?(tx.amount, 0) and not ledger? and is_nil(tx.transfer_key) and
      is_nil(tx.reimbursement_link_key)
  end

  def linkable?(_transaction), do: false

  @doc "True when the description is one of the refunds that get suggestions."
  def suggestible_description?(description) when is_binary(description) do
    description |> String.trim_leading() |> String.downcase() |> String.starts_with?(@pattern)
  end

  def suggestible_description?(_description), do: false

  @doc """
  Orders suggested for the refund (a `%Transaction{}` or an id): only for a
  linkable, unlinked refund whose description matches the pattern. Candidates
  have exactly the refund's absolute amount, no refund linked yet, a date on or
  before the refund's and at most #{@window_days} days earlier, and were not
  rejected for this refund. Closest date first, at most #{@max_suggestions}.
  """
  def suggestions(%User{} = user, refund) do
    with %Transaction{} = refund <- fetch_refund(user, refund),
         true <- linkable?(refund),
         true <- is_nil(refund.refunded_order_id),
         true <- suggestible_description?(refund.description) do
      earliest = Date.add(refund.date, -@window_days)

      from([o, _a] in orders(Ownership.scope(Transaction, user), user),
        where: o.amount == ^Decimal.negate(refund.amount),
        where: o.date <= ^refund.date and o.date >= ^earliest,
        where: o.id not in subquery(linked_order_ids(user)),
        where: o.id not in subquery(rejected_order_ids(user, refund.id)),
        order_by: [desc: o.date, desc: o.inserted_at],
        limit: @max_suggestions
      )
      |> Repo.all()
      |> preload_order(user)
    else
      _ -> []
    end
  end

  @doc """
  The user's orders whose remaining amount (absolute amount minus the refunds
  already linked) covers the refund, for linking by hand — regardless of the
  description pattern, date window or rejections. `query` filters by
  description, or by amount when it reads as one (`65,94`, `R$ 1.588,90`).
  Newest first, at most #{@search_limit}. Empty for a refund that is not
  linkable or is already linked.
  """
  def search_orders(%User{} = user, refund, query) do
    with %Transaction{} = refund <- fetch_refund(user, refund),
         true <- linkable?(refund),
         true <- is_nil(refund.refunded_order_id) do
      from([o, _a] in orders(Ownership.scope(Transaction, user), user),
        left_join: s in subquery(linked_totals(user)),
        on: s.order_id == o.id,
        where:
          fragment(
            "COALESCE(?, 0) + ? <= -?",
            s.total,
            type(^refund.amount, :decimal),
            o.amount
          ),
        order_by: [desc: o.date, desc: o.inserted_at],
        limit: @search_limit
      )
      |> filter_search(query)
      |> Repo.all()
      |> preload_order(user)
    else
      _ -> []
    end
  end

  @doc """
  Links the refund to the order and gives the refund the order's category.

  Refused, with nothing written, when either id is not the user's or the order
  is not an order (`:not_found`), the refund is not linkable (`:not_linkable`)
  or already linked (`:already_linked`), or the refunds linked to the order
  would exceed its absolute amount (`:exceeds_order_amount`). The check and the
  write run in one DB transaction holding the order row locked.
  """
  @spec link(User.t(), term(), term()) ::
          {:ok, Transaction.t()} | {:error, link_error() | Ecto.Changeset.t()}
  def link(%User{} = user, refund_id, order_id) do
    Repo.transaction(fn ->
      with {:ok, refund} <- lock_refund(user, refund_id),
           {:ok, order} <- lock_order(user, order_id),
           :ok <- check_capacity(user, order, refund),
           {:ok, updated} <-
             Transactions.update_transaction(user, refund, %{
               refunded_order_id: order.id,
               category_id: order.category_id
             }) do
        updated
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  @doc """
  Clears the refund's link; the refund keeps its current category.
  `{:error, :not_linked}` when it has none.
  """
  def unlink(%User{} = user, refund_id) do
    case fetch_owned_transaction(user, refund_id) do
      nil ->
        {:error, :not_found}

      %Transaction{refunded_order_id: nil} ->
        {:error, :not_linked}

      refund ->
        Transactions.update_transaction(user, refund, %{refunded_order_id: nil})
    end
  end

  @doc """
  Records that the order is not the refund's, so it is never suggested for it
  again. Rejecting a pair twice is harmless.
  """
  def reject(%User{} = user, refund_id, order_id) do
    with %Transaction{} = refund <- fetch_owned_transaction(user, refund_id),
         %Transaction{} = order <- fetch_order(user, order_id) do
      %RejectedRefundOrderPair{user_id: user.id}
      |> RejectedRefundOrderPair.changeset(%{refund_id: refund.id, order_id: order.id})
      |> Repo.insert(on_conflict: :nothing, conflict_target: [:refund_id, :order_id])
    else
      nil -> {:error, :not_found}
    end
  end

  @doc "The order the refund is linked to (category and account loaded), or `nil`."
  def linked_order(%User{}, %Transaction{refunded_order_id: nil}), do: nil

  def linked_order(%User{} = user, %Transaction{refunded_order_id: order_id}) do
    case fetch_order(user, order_id) do
      nil -> nil
      order -> preload_order(order, user)
    end
  end

  # --- Queries -----------------------------------------------------------------

  # Restricts the user's transactions (`scoped`) to orders: debits on one of
  # the user's order-ledger accounts. Callers pass
  # `Ownership.scope(Transaction, user)`.
  defp orders(scoped, user) do
    from(o in scoped,
      join: a in ^Ownership.scope(Account, user),
      on: a.id == o.account_id,
      where: a.is_order_ledger == true and o.amount < 0
    )
  end

  defp linked_order_ids(user) do
    from(r in Ownership.scope(Transaction, user),
      where: not is_nil(r.refunded_order_id),
      select: r.refunded_order_id
    )
  end

  defp linked_totals(user) do
    from(r in Ownership.scope(Transaction, user),
      where: not is_nil(r.refunded_order_id),
      group_by: r.refunded_order_id,
      select: %{order_id: r.refunded_order_id, total: sum(r.amount)}
    )
  end

  defp rejected_order_ids(user, refund_id) do
    from(p in Ownership.scope(RejectedRefundOrderPair, user),
      where: p.refund_id == ^refund_id,
      select: p.order_id
    )
  end

  defp filter_search(query, search) do
    case String.trim(search || "") do
      "" ->
        query

      term ->
        like = "%" <> escape_like(term) <> "%"

        case parse_amount(term) do
          {:ok, amount} ->
            from([o, _a] in query,
              where: o.amount == ^Decimal.negate(amount) or ilike(o.description, ^like)
            )

          :error ->
            from([o, _a] in query, where: ilike(o.description, ^like))
        end
    end
  end

  defp escape_like(term), do: String.replace(term, ~r/([\\%_])/, "\\\\\\1")

  # "65,94", "1.588,90", "R$ 1.588,90" (Brazilian) and "1588.90" all read as amounts.
  defp parse_amount(term) do
    cleaned = term |> String.replace(~r/R\$|\s/u, "")

    normalized =
      if String.contains?(cleaned, ","),
        do: cleaned |> String.replace(".", "") |> String.replace(",", "."),
        else: cleaned

    case Decimal.parse(normalized) do
      {amount, ""} -> if Decimal.gt?(amount, 0), do: {:ok, amount}, else: :error
      _ -> :error
    end
  end

  # --- Fetching ----------------------------------------------------------------

  defp fetch_refund(user, %Transaction{id: id}), do: fetch_refund(user, id)

  defp fetch_refund(user, id) do
    case fetch_owned_transaction(user, id) do
      nil -> nil
      refund -> Repo.preload(refund, account: Ownership.scope(Account, user))
    end
  end

  defp fetch_owned_transaction(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Transaction |> Ownership.scope(user) |> Repo.get(id)
      :error -> nil
    end
  end

  defp fetch_order(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} ->
        Repo.one(
          from([o, _a] in orders(Ownership.scope(Transaction, user), user), where: o.id == ^id)
        )

      :error ->
        nil
    end
  end

  defp lock_refund(user, id) do
    with {:ok, id} <- cast_id(id),
         %Transaction{} = refund <-
           Repo.one(
             from(t in Ownership.scope(Transaction, user),
               where: t.id == ^id,
               lock: "FOR UPDATE"
             )
           ) do
      refund = Repo.preload(refund, account: Ownership.scope(Account, user))

      cond do
        not linkable?(refund) -> {:error, :not_linkable}
        not is_nil(refund.refunded_order_id) -> {:error, :already_linked}
        true -> {:ok, refund}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  defp lock_order(user, id) do
    with {:ok, id} <- cast_id(id),
         %Transaction{} = order <-
           Repo.one(
             from([o, _a] in orders(Ownership.scope(Transaction, user), user),
               where: o.id == ^id,
               lock: "FOR UPDATE OF t0"
             )
           ) do
      {:ok, order}
    else
      _ -> {:error, :not_found}
    end
  end

  defp cast_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> {:ok, id}
      :error -> {:error, :not_found}
    end
  end

  defp check_capacity(user, order, refund) do
    linked =
      Repo.one(
        from(r in Ownership.scope(Transaction, user),
          where: r.refunded_order_id == ^order.id,
          select: coalesce(sum(r.amount), 0)
        )
      )

    total = Decimal.add(Decimal.new(linked), refund.amount)

    if Decimal.gt?(total, Decimal.abs(order.amount)),
      do: {:error, :exceeds_order_amount},
      else: :ok
  end

  defp preload_order(orders, user) do
    Repo.preload(orders,
      account: Ownership.scope(Account, user),
      category: Ownership.scope(CashLens.Categories.Category, user)
    )
  end
end
