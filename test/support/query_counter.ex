defmodule CashLens.QueryCounter do
  @moduledoc """
  Counts the database queries a block of code issues, in total and per source
  table.

  Built on the `[:cash_lens, :repo, :query]` telemetry event Ecto emits for
  every query. Three properties are deliberate, because the naive version of
  each is wrong in a way that only shows up intermittently:

  * **Only the collecting process is counted.** `:telemetry.execute/3` runs
    every attached handler in the process that emitted the event, so `self()`
    inside the handler *is* the process that ran the query. Comparing it to the
    collecting process keeps a concurrently running async test — which shares
    the handler, since telemetry handlers are global — out of the tally. A
    budget asserted on a count inflated by somebody else's queries is flaky by
    construction. The module using this still belongs in `async: false`: the
    filter protects the count, not the database.

  * **Events with a `nil` `:source` are skipped.** The sandbox's own `begin`,
    `commit`, `rollback` and `savepoint` statements, and any raw
    `Repo.query/2`, carry no source. They are an artifact of the test
    transaction, not work the code under test asked for, and their number
    depends on how the sandbox was set up.

  * **The handler is detached even when the block raises.** Otherwise one
    failing test leaves a handler attached that goes on counting into every
    test that follows it, in the process that happens to be running.

  ## Example

      {conn, counts} = QueryCounter.count(fn -> get(conn, ~p"/") end)

      assert counts.total <= 200
      assert counts.by_table["transactions"] <= 30
  """

  @event [:cash_lens, :repo, :query]
  @setting "app.current_user_id"

  @typedoc """
  The tally of a counted block: `total` is the number of counted events, and
  `by_table` maps each source table to its own share. The two always agree,
  because `total` is the sum of `by_table` — an event that is not attributed to
  a table is not counted at all.

  `binds_by_pid` counts RLS binds apart from the rest: each
  `set_config('app.current_user_id', <user>)` that `CashLens.Repo` issues,
  keyed by the process that issued it. Unlike the table tally it also covers
  processes whose `:"$callers"` holds the collecting process — the LiveView
  process under `Phoenix.LiveViewTest` — so a test reads one process's share
  with `binds/2`.
  """
  @type counts :: %{
          total: non_neg_integer(),
          by_table: %{String.t() => non_neg_integer()},
          binds_by_pid: %{pid() => non_neg_integer()}
        }

  @doc """
  Runs `fun`, returning `{fun's result, counts}`.
  """
  @spec count((-> result)) :: {result, counts()} when result: term()
  def count(fun) when is_function(fun, 0) do
    owner = self()
    tally = :ets.new(:query_counter, [:set, :public])
    handler_id = {__MODULE__, System.unique_integer([:positive])}

    :telemetry.attach(
      handler_id,
      @event,
      &__MODULE__.handle_event/4,
      %{owner: owner, tally: tally}
    )

    try do
      result = fun.()
      {result, read(tally)}
    after
      :telemetry.detach(handler_id)
      :ets.delete(tally)
    end
  end

  @doc """
  How many queries `counts` attributes to `table`, zero when it holds none.

  A table the block never reached is simply absent from the tally, so a
  `>= 1` assertion written against this function fails on the absent key rather
  than passing vacuously against a missing one.
  """
  @spec for_table(counts(), String.t()) :: non_neg_integer()
  def for_table(%{by_table: by_table}, table), do: Map.get(by_table, table, 0)

  @doc """
  How many RLS binds `counts` attributes to `pid`, zero when it holds none.
  """
  @spec binds(counts(), pid()) :: non_neg_integer()
  def binds(%{binds_by_pid: binds_by_pid}, pid), do: Map.get(binds_by_pid, pid, 0)

  @doc false
  def handle_event(_event, _measurements, metadata, %{owner: owner, tally: tally}) do
    if self() == owner, do: tally(tally, Map.get(metadata, :source))

    if bind?(metadata) and (self() == owner or owner in Process.get(:"$callers", [])) do
      key = {:bind, self()}
      :ets.update_counter(tally, key, {2, 1}, {key, 0})
    end

    :ok
  end

  # `CashLens.Repo` binds the user with `SELECT set_config($1, $2, true)`. The
  # sandbox's reset of the setting to `""` after each bound block is not a bind.
  defp bind?(%{query: "SELECT set_config($1, $2, true)", params: [@setting, value]}),
    do: value not in ["", nil]

  defp bind?(_metadata), do: false

  defp tally(_tally, nil), do: :ok

  defp tally(tally, source) when is_binary(source) do
    :ets.update_counter(tally, source, {2, 1}, {source, 0})

    :ok
  end

  defp read(tally) do
    {binds, tables} =
      tally |> :ets.tab2list() |> Enum.split_with(&match?({{:bind, _pid}, _n}, &1))

    by_table = Map.new(tables)
    binds_by_pid = Map.new(binds, fn {{:bind, pid}, n} -> {pid, n} end)

    %{
      total: by_table |> Map.values() |> Enum.sum(),
      by_table: by_table,
      binds_by_pid: binds_by_pid
    }
  end
end
