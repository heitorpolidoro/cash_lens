defmodule CashLensWeb.InstallmentLive.InstallmentData do
  @moduledoc """
  The data behind the installments screen (`/installments`): the filters its
  URL carries and everything the screen shows for them.

  `CashLensWeb.InstallmentLive.Index` reads the filters with
  `filters_from_params/1` and the data with `load/2` on every
  `handle_params`; the assistant's screen summary makes the same two calls, so
  it describes exactly what the screen shows. Every read goes through the
  user-scoped `CashLens.Installments` functions.
  """

  alias CashLens.Installments
  alias CashLens.Users.User

  @statuses ~w(active completed all)
  @projection_months 10
  # A search is kept as typed, up to this many characters.
  @max_query_length 200

  @doc "The type tabs: `all`, then every commitment type in display order."
  @spec known_types() :: [String.t()]
  def known_types, do: ["all" | Installments.commitment_types()]

  @doc """
  The filters for `params` (decoded query params, string keys), as the screen
  assigns them: `:type_filter` is a known type or `all` (the default),
  `:status_filter` is `active` (the default), `completed` or `all`, and
  `:query` is the `q` text cut to #{@max_query_length} characters (`""` by
  default). Any other key is dropped, and a value that is not a string or not
  valid for its key leaves that key at its default. It never raises.
  """
  @spec filters_from_params(term()) :: %{
          type_filter: String.t(),
          status_filter: String.t(),
          query: String.t()
        }
  def filters_from_params(params) when is_map(params) do
    %{
      type_filter: pick(params["type"], known_types(), "all"),
      status_filter: pick(params["status"], @statuses, "active"),
      query: query(params["q"])
    }
  end

  def filters_from_params(_params), do: filters_from_params(%{})

  @doc """
  Everything the screen shows for `filters` (as `filters_from_params/1`
  builds them), as the assigns it renders: the filtered `:commitments` in
  table order, the per-type `:counts` and `:active_count` of the tabs, and the
  `:month_metrics`, `:balance`, `:relief` and `:projection` of the reference
  month (`:reference_month`).
  """
  @spec load(User.t(), map()) :: map()
  def load(%User{} = user, filters) do
    reference = Installments.current_month()
    groups = Enum.map(Installments.list_installment_groups(user), &decorate(user, &1))

    %{
      commitments: filter_commitments(groups, filters),
      counts: active_counts(groups),
      active_count: Enum.count(groups, &(not &1.is_finished)),
      month_metrics: Installments.monthly_commitment(user, reference),
      balance: Installments.outstanding_balance(user, reference),
      relief: Installments.cash_flow_relief(user, reference),
      projection: Installments.monthly_projection(user, reference, @projection_months),
      reference_month: reference
    }
  end

  @doc """
  The progress a commitment row shows: the parcels paid on the card for a card
  purchase, the months elapsed for a long-term contract.
  """
  @spec progress_count(map()) :: non_neg_integer()
  def progress_count(%{commitment_type: "credit_card"} = group), do: group.paid_count
  def progress_count(group), do: group.elapsed_count

  defp pick(value, allowed, default) do
    if value in allowed, do: value, else: default
  end

  defp query(q) when is_binary(q),
    do: q |> String.replace_invalid() |> String.slice(0, @max_query_length)

  defp query(_q), do: ""

  defp decorate(user, group) do
    user
    |> Installments.get_group_with_progress(group.id)
    |> then(fn g ->
      g
      |> Map.put(:last_installment_date, Installments.last_installment_date(g))
      |> Map.put(:commitment_type, Installments.commitment_type(g))
      |> Map.put(:outstanding, Installments.remaining_debt(g))
      |> Map.put(:elapsed_count, g.installments - Installments.remaining_parcels(g))
    end)
  end

  defp filter_commitments(groups, filters) do
    groups
    |> Enum.filter(fn group ->
      type_match?(group, filters.type_filter) and
        status_match?(group, filters.status_filter) and
        query_match?(group, filters.query)
    end)
    |> Enum.sort_by(&sort_key/1)
    |> zebra_by_payoff()
  end

  # The table is sorted by payoff month, so consecutive rows that share one
  # share a band. The flag flips on every month change, not on every row, which
  # is what makes a run of plans ending together read as one block.
  defp zebra_by_payoff(groups) do
    {tagged, _, _} =
      Enum.reduce(groups, {[], nil, false}, fn group, {acc, previous, shaded?} ->
        key = sort_key(group)
        shaded? = if is_nil(previous) or key == previous, do: shaded?, else: not shaded?
        {[Map.put(group, :zebra?, shaded?) | acc], key, shaded?}
      end)

    Enum.reverse(tagged)
  end

  defp type_match?(_group, "all"), do: true
  defp type_match?(group, type), do: group.commitment_type == type

  defp status_match?(_group, "all"), do: true
  defp status_match?(group, "completed"), do: group.is_finished
  defp status_match?(group, _active), do: not group.is_finished

  defp query_match?(_group, blank) when blank in [nil, ""], do: true

  defp query_match?(group, needle) do
    needle = String.downcase(needle)

    [group.description_pattern, group.institution]
    |> Enum.reject(&is_nil/1)
    |> Enum.any?(&String.contains?(String.downcase(&1), needle))
  end

  defp sort_key(group) do
    case group.last_installment_date do
      %Date{} = date -> {date.year, date.month}
      # coveralls-ignore-next-line — defensive: start_date is required in practice.
      _ -> {9999, 12}
    end
  end

  defp active_counts(groups) do
    active = Enum.reject(groups, & &1.is_finished)

    Map.new(Installments.commitment_types(), fn type ->
      {type, Enum.count(active, &(&1.commitment_type == type))}
    end)
  end
end
