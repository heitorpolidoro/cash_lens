defmodule CashLens.Forecast do
  @moduledoc """
  The Forecast context: recurring fixed bills/income detected from
  transaction history, and the cash-flow projection built from them.
  """

  import Ecto.Query, warn: false
  alias CashLens.Accounting
  alias CashLens.Accounts
  alias CashLens.Accounts.Scopes
  alias CashLens.Categories
  alias CashLens.Categories.Category
  alias CashLens.CreditCards
  alias CashLens.CreditCards.Statement
  alias CashLens.ExchangeRates
  alias CashLens.Forecast.RecurringItem
  alias CashLens.Installments
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @history_months 6
  @min_occurrences 2
  @default_horizon_days 365

  # A month is the window a bill list is read in: it covers one full cycle of
  # every card and every registered account exactly once.
  @upcoming_days 30
  # Enough rows to reach past the middle of the month, where the card bills
  # fall: at eight, a list of small accounts pushed the largest bill of the
  # month into the tail.
  @upcoming_limit 14
  @baseline_months 6
  @volatility_months 12

  # How many of a card's recent bills the estimate averages. Bounded so a card
  # with a long history is still projected from its current spending level.
  @estimate_sample 6

  @doc """
  Creates a recurring item owned by `user` directly. Used both by fixtures/tests
  and by the detection sync (Task 2) when a fixed category has no item yet. A
  `"user_id"` in `attrs` is ignored.
  """
  def create_recurring_item(%User{} = user, attrs) do
    %RecurringItem{user_id: user.id}
    |> RecurringItem.changeset(Map.drop(attrs, ["user_id", :user_id]))
    |> Repo.insert()
  end

  @doc """
  Derives a {day_of_month, amount} suggestion for a fixed category from its
  transaction history (the `CashLens.Accounts.Scopes` cash-accounts scope only,
  last 6 months).

  Returns `:insufficient_history` when fewer than 2 distinct months carry a
  non-zero total, and `:no_recent_occurrence` when the last transaction is
  older than last month.

  The amount is a month's total, not one transaction: a category can hold
  several charges a month (the IPTU and the IOF cents filed under the same tax
  category), and taking the latest one let a 0,06 IOF replace a 216,58 bill.
  Each month in the window is summed, and the suggestion is the lower-middle
  median of the complete months' totals -- the current month is still being
  imported and would read as a light one. A month netting to zero (a charge and
  its reversal) is not a month the bill happened in, and never yields a zero
  amount. Parcels of an installment group are left out entirely: they are
  already projected as a commitment, so counting them here charges them twice.

  The day is the one carrying each month's largest net movement (the earliest
  on a tie), so frequent small charges do not pull it off the main bill's day.

  Two occurrences anywhere in six months is not a recurrence: a bill seen in
  January, February and March and never again still cleared that bar, and the
  projection went on charging it all year. What makes it recurring is that it
  is still happening.

  The cut-off is the first of LAST month, not of this one, because a month's
  transactions are only here once its statement has been imported. Measuring
  against the current month would drop every account whose file has not been
  loaded yet -- which, on the first days of a month, is all of them.
  """
  def suggest_for_category(%User{} = user, %Category{} = category, today \\ Date.utc_today()) do
    rows = window_rows(user, category, today)
    months = nonzero_months(rows)

    cond do
      map_size(months) < @min_occurrences ->
        :insufficient_history

      stale?(rows, today) ->
        :no_recent_occurrence

      true ->
        selected = months |> select_complete_months(today) |> Map.values()

        amount =
          selected
          |> Enum.map(& &1.sum)
          |> Enum.sort(&(Decimal.compare(&1, &2) != :gt))
          |> median()

        days = Enum.map(selected, &dominant_day(&1.rows))
        {:ok, %{"day_of_month" => typical_day(days), "amount" => amount}}
    end
  end

  # The window starts on the first of the month six months back, so its oldest
  # month is a whole one rather than one sliced at today's day.
  defp window_rows(user, category, today) do
    since = today |> complete_months_before(@history_months) |> List.first()

    from(t in Ownership.scope(Transaction, user),
      where: t.category_id == ^category.id and t.date >= ^since,
      where: is_nil(t.installment_group_id),
      select: %{date: t.date, amount: t.amount}
    )
    |> Scopes.cash_accounts_only(user)
    |> Repo.all()
  end

  # `%{{year, month} => %{sum:, rows:}}` for every month whose net is not zero.
  defp nonzero_months(rows) do
    rows
    |> Enum.group_by(&{&1.date.year, &1.date.month})
    |> Enum.map(fn {month, month_rows} ->
      {month, %{sum: sum_amounts(month_rows), rows: month_rows}}
    end)
    |> Enum.reject(fn {_month, %{sum: sum}} -> Decimal.equal?(sum, 0) end)
    |> Map.new()
  end

  # The months that already ended; all of them only when none has.
  defp select_complete_months(months, today) do
    complete = Map.filter(months, fn {month, _} -> month < {today.year, today.month} end)
    if map_size(complete) == 0, do: months, else: complete
  end

  # The day of the month carrying its largest net movement, the earliest on a tie.
  defp dominant_day(rows) do
    rows
    |> Enum.group_by(& &1.date.day)
    |> Enum.map(fn {day, day_rows} -> {day, day_rows |> sum_amounts() |> Decimal.abs()} end)
    |> Enum.sort_by(fn {day, _net} -> day end)
    |> Enum.reduce(fn {day, net}, {best_day, best_net} ->
      if Decimal.gt?(net, best_net), do: {day, net}, else: {best_day, best_net}
    end)
    |> elem(0)
  end

  # No rows at all counts as stale: nothing has arrived, so nothing recent.
  defp stale?([], _today), do: true

  defp stale?(rows, today) do
    cutoff = today |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()
    latest = rows |> Enum.max_by(& &1.date, Date) |> Map.fetch!(:date)

    Date.compare(latest, cutoff) == :lt
  end

  # The day the bill most often lands on. Bills shift around weekends, so with
  # a handful of samples every day is often distinct and there is no single
  # most frequent one -- the median of them all settles it, which is both
  # well defined and resistant to one outlying month.
  defp typical_day(days) do
    days
    |> Enum.frequencies()
    |> Enum.group_by(fn {_day, count} -> count end)
    |> Enum.max_by(fn {count, _pairs} -> count end)
    |> case do
      {_count, [{day, _}]} -> day
      {_count, _tied} -> days |> Enum.sort() |> median()
    end
  end

  @doc """
  Lists all of `user`'s recurring items ordered by day_of_month.
  """
  def list_recurring_items(%User{} = user) do
    RecurringItem
    |> Ownership.scope(user)
    |> order_by([r], asc: r.day_of_month)
    |> Repo.all()
  end

  @doc """
  The same list with each item's category preloaded, for a screen that shows
  which category an item is the recurrence of.
  """
  def list_recurring_items_with_category(%User{} = user) do
    RecurringItem
    |> Ownership.scope(user)
    |> order_by([r], asc: r.day_of_month)
    |> Repo.all()
    |> Repo.preload(:category)
  end

  @doc """
  What the active expenses among `items` commit to every month, as a positive
  amount: the recurring-items screen's "Comprometido por mês". Income is left
  out: the number answers "how much is spoken for", not "what is the net".
  """
  def monthly_committed_total(items) do
    items
    |> Enum.filter(&(&1.active and Decimal.negative?(&1.amount)))
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, Decimal.abs(&1.amount)))
  end

  @doc """
  The read-only rows for the recurring-items screen: off-card installment groups
  (financing, consorcio, emprestimo) still running this month.

  They reach the forecast through the temporary recurrences, so the screen only
  lists them; nothing here feeds a total. Card groups are absent because
  `Installments.list_off_card_groups/1` excludes them, and groups whose last
  parcel is before the current month are finished.
  """
  def list_commitment_rows(%User{} = user, today \\ Date.utc_today()) do
    month = Date.beginning_of_month(today)

    Installments.list_off_card_groups(user)
    |> Enum.filter(fn g ->
      case Installments.last_installment_date(g) do
        nil -> false
        last -> Date.compare(last, month) != :lt
      end
    end)
    |> Enum.map(fn g ->
      %{
        id: g.id,
        label: g.description_pattern,
        commitment_type: g.commitment_type,
        position: Installments.parcel_position(g, month) || 1,
        installments: g.installments,
        end_date: Installments.last_installment_date(g),
        day_of_month: g.start_date.day,
        amount: Decimal.negate(Installments.parcel_value(g))
      }
    end)
  end

  @doc """
  Deletes a recurring item.

  Deleting is not the same as switching one off: an item that is off keeps its
  label, its edits and its place on the screen, and the sync will switch it back
  on if the bill returns. Deleting means the category is free again, and the
  next sync may well recreate the item from history -- which is the point when
  the item was wrong rather than finished.
  """
  def delete_recurring_item(%User{} = user, %RecurringItem{} = item) do
    case fetch_item(user, item) do
      nil -> {:error, :not_found}
      owned -> Repo.delete(owned)
    end
  end

  defp fetch_item(user, %RecurringItem{id: id}) when not is_nil(id) do
    RecurringItem |> Ownership.scope(user) |> Repo.get(id)
  end

  defp fetch_item(_user, _item), do: nil

  @doc """
  A changeset for a recurring item, for the form to render errors from.
  """
  def change_recurring_item(%RecurringItem{} = item, attrs \\ %{}) do
    RecurringItem.changeset(item, attrs)
  end

  @doc """
  Gets one of `user`'s recurring items by id; raises `Ecto.NoResultsError` for
  anyone else's.
  """
  def get_recurring_item!(%User{} = user, id) do
    RecurringItem |> Ownership.scope(user) |> Repo.get!(id)
  end

  @doc """
  Like `get_recurring_item!/2` but returns `{:ok, item}` or `{:error, :not_found}`
  (also for a malformed id), for callers that handle a forged id themselves.
  """
  def fetch_recurring_item(%User{} = user, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         %RecurringItem{} = item <- RecurringItem |> Ownership.scope(user) |> Repo.get(id) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Syncs all fixed categories against recurring_items: creates items for
  fixed categories that don't have one yet, refreshes day/amount for existing
  items that haven't been manually edited, and switches off the ones whose bill
  stopped arriving -- including those whose old rows already left the history
  window, so that too little history remains to detect anything.

  Switched off, not deleted. A recurrence that stops is usually a service that
  ended, but it is sometimes a month that has not been imported yet, and
  deleting would take a hand-written label and a history of edits with it. An
  inactive item stays on the screen, out of the projection, one click from
  coming back.
  """
  def sync_all(%User{} = user) do
    fixed_categories =
      Categories.list_categories(user)
      |> Enum.filter(&(&1.type == "fixed" and not credit_card_category?(&1)))

    existing_by_category = Map.new(list_recurring_items(user), &{&1.category_id, &1})

    Enum.reduce(fixed_categories, %{created: 0, updated: 0, deactivated: 0}, fn category, acc ->
      sync_one(user, category, Map.get(existing_by_category, category.id), acc)
    end)
  end

  defp sync_one(_user, _category, %RecurringItem{manually_edited: true}, acc), do: acc

  # A category wholly covered by installment groups is projected as a commitment;
  # creating an item for it would charge the same expense twice.
  defp sync_one(user, category, nil, acc) do
    if fully_grouped_category?(user, category.id), do: acc, else: sync_new(user, category, acc)
  end

  defp sync_one(user, category, %RecurringItem{} = item, acc) do
    sync_existing(user, category, item, acc)
  end

  defp sync_new(user, category, acc) do
    case suggest_for_category(user, category) do
      {:ok, suggestion} ->
        {:ok, _} =
          create_recurring_item(
            user,
            Map.merge(suggestion, %{"category_id" => category.id, "label" => category.name})
          )

        %{acc | created: acc.created + 1}

      reason when reason in [:insufficient_history, :no_recent_occurrence] ->
        acc
    end
  end

  defp sync_existing(user, category, item, acc) do
    case suggest_for_category(user, category) do
      {:ok, suggestion} ->
        {:ok, _} = item |> RecurringItem.changeset(suggestion) |> Repo.update()
        %{acc | updated: acc.updated + 1}

      :no_recent_occurrence ->
        deactivate_stale(item, acc)

      # Too few rows to detect a recurrence, but an existing item whose last
      # row is stale (or gone from the window) has stopped all the same.
      :insufficient_history ->
        today = Date.utc_today()

        if stale?(window_rows(user, category, today), today),
          do: deactivate_stale(item, acc),
          else: acc
    end
  end

  # An item with no recent occurrence is no longer a recurrence, so it stops
  # being projected. A manually edited one never reaches here: `sync_one/3`
  # returns before asking, which is the same boundary the rest of the sync
  # keeps -- its numbers are the person's, and so is switching it off.
  defp deactivate_stale(%RecurringItem{active: false}, acc), do: acc

  defp deactivate_stale(item, acc) do
    {:ok, _} = item |> RecurringItem.changeset(%{"active" => false}) |> Repo.update()
    %{acc | deactivated: acc.deactivated + 1}
  end

  @doc """
  Deactivates recurring items whose whole category is already projected as an
  installment commitment, and returns the ones it switched off.

  The two projectors cannot see each other: a recurring item is bound to a
  *category* and never looks at transactions, while a commitment works from the
  transactions linked to it. Register a commitment for a category that
  `sync_all/0` had already turned into a recurring item and the same expense is
  charged twice, on top of a balance that no longer reconciles with anything.

  The test is deliberately strict: every transaction in the category must belong
  to a group, and there must be at least one. A category holding so much as one
  unlinked debit still has spending that only the recurring item accounts for, so
  it is left alone. Items edited by hand are never touched — the same rule
  `sync_all/0` follows.
  """
  def deactivate_superseded_items(%User{} = user) do
    superseded =
      list_recurring_items(user)
      |> Enum.filter(
        &(&1.active and not &1.manually_edited and fully_grouped_category?(user, &1.category_id))
      )

    Enum.each(superseded, fn item ->
      item
      |> Ecto.Changeset.change(%{active: false})
      |> Repo.update!()
    end)

    superseded
  end

  defp fully_grouped_category?(user, category_id) do
    counts =
      from(t in Ownership.scope(Transaction, user),
        where: t.category_id == ^category_id,
        select: %{
          total: count(t.id),
          grouped: count(t.installment_group_id)
        }
      )
      |> Repo.one()

    counts.total > 0 and counts.total == counts.grouped
  end

  defp credit_card_category?(%Category{slug: slug}) when is_binary(slug) do
    slug == "cartao-de-credito" or String.starts_with?(slug, "cartao-de-credito-")
  end

  defp credit_card_category?(_category), do: false

  @doc """
  Forces a single item to re-derive day_of_month/amount from history and
  resets manually_edited to false.
  """
  def resync_item(%User{} = user, %RecurringItem{} = record) do
    with_owned(user, record, fn item ->
      category = Categories.get_category!(user, item.category_id)

      case suggest_for_category(user, category) do
        {:ok, suggestion} ->
          item
          |> RecurringItem.changeset(Map.put(suggestion, "manually_edited", false))
          |> Repo.update()

        reason when reason in [:insufficient_history, :no_recent_occurrence] ->
          {:error, reason}
      end
    end)
  end

  # Re-fetches `record` through the ownership scope, so a stale or forged struct
  # never writes another user's row.
  defp with_owned(user, record, fun) do
    case fetch_item(user, record) do
      nil -> {:error, :not_found}
      item -> fun.(item)
    end
  end

  @doc """
  Updates day_of_month and/or amount from the UI. Marks the item as
  manually_edited so future sync_all/0 calls leave it untouched.
  """
  def manual_update(%User{} = user, %RecurringItem{} = record, attrs) do
    with_owned(user, record, fn item ->
      item
      |> RecurringItem.changeset(Map.put(attrs, "manually_edited", true))
      |> Repo.update()
    end)
  end

  def toggle_active(%User{} = user, %RecurringItem{} = record) do
    with_owned(user, record, fn item ->
      item
      |> RecurringItem.changeset(%{"active" => !item.active})
      |> Repo.update()
    end)
  end

  def set_as_salary(%User{} = user, %RecurringItem{} = record) do
    with_owned(user, record, fn item ->
      RecurringItem |> Ownership.scope(user) |> Repo.update_all(set: [is_salary: false])
      item |> RecurringItem.changeset(%{"is_salary" => true}) |> Repo.update()
    end)
  end

  def unset_salary(%User{} = user, %RecurringItem{} = record) do
    with_owned(user, record, fn item ->
      item |> RecurringItem.changeset(%{"is_salary" => false}) |> Repo.update()
    end)
  end

  defp median(sorted_list) do
    Enum.at(sorted_list, div(length(sorted_list) - 1, 2))
  end

  @doc """
  Projects the cash flow of non-credit-card accounts forward from today,
  applying every active recurring item's future occurrences within
  `horizon_days`.

  The starting balance is the accounts' balance converted to BRL at the latest
  stored rates (CL-112). `opts` may hand down `:accounts`, `:latest_balances`
  and `:rates` the caller already holds.
  """
  def project(
        %User{} = user,
        horizon_days \\ @default_horizon_days,
        today \\ Date.utc_today(),
        opts \\ []
      ) do
    accounts = Keyword.get_lazy(opts, :accounts, fn -> Accounts.list_accounts(user) end)

    starting_balance = current_balance(user, accounts, opts)
    horizon_end = Date.add(today, horizon_days)

    settled = settled_categories(user, Date.beginning_of_month(today), today)

    recurring_occurrences =
      list_recurring_items(user)
      |> Enum.filter(& &1.active)
      |> Enum.flat_map(&future_occurrences(&1, today, horizon_end))
      |> Enum.reject(&paid_this_month?(&1, today, settled))

    occurrences =
      (overdue_occurrences(user, today, settled) ++
         recurring_occurrences ++
         card_occurrences(user, today, horizon_end, accounts: accounts) ++
         commitment_occurrences(user, today, horizon_end) ++
         variable_baseline(user, today, horizon_end))
      |> Enum.sort_by(& &1.date, Date)
      |> with_running_balance(starting_balance)

    # Running out of money is reaching zero, not passing it: a balance of
    # exactly 0,00 buys nothing, so it counts. The field is named for that.
    zero_date =
      occurrences
      |> Enum.find(&(Decimal.compare(&1.balance_after, 0) != :gt))
      |> case do
        nil -> nil
        occ -> occ.date
      end

    %{starting_balance: starting_balance, occurrences: occurrences, zero_date: zero_date}
  end

  @doc "Cumulative balance as of `date` (inclusive)."
  def balance_on(%{starting_balance: starting_balance, occurrences: occurrences}, date) do
    occurrences
    |> Enum.filter(&(Date.compare(&1.date, date) != :gt))
    |> List.last()
    |> case do
      nil -> starting_balance
      occ -> occ.balance_after
    end
  end

  @doc """
  The occurrences of `projection` settling within `days` days from today.

  The screen reads three different windows (30, 90 and the full horizon) out of
  the *same* projection: they are date slices, not separate projections.
  """
  def occurrences_within(%{occurrences: occurrences}, days) do
    limit = Date.add(Date.utc_today(), days)
    Enum.filter(occurrences, &(Date.compare(&1.date, limit) != :gt))
  end

  @doc """
  The occurrences the temporal ruler shows: everything settling within `days`
  days, minus the variable-spending baseline.

  The baseline is an average, not an event. Listing 365 identical cards would
  bury the real commitments it sits between, and there is no bill to go look at
  behind any one of them. It still shapes every balance on this list, because
  `with_running_balance/2` accumulates over the whole projection before anything
  is filtered out — so each commitment here carries a `balance_after` that
  already includes the daily drag.
  """
  def ruler_occurrences(projection, days) do
    projection
    |> occurrences_within(days)
    |> Enum.reject(& &1[:baseline])
  end

  @doc """
  The bills falling due in the next `days` days, soonest first.

  Everything that leaves the account on a date it is already possible to name:
  the card bills, the registered monthly accounts, and the off-card commitments
  -- the three the projection already dates. Income is left out; this answers
  "what do I owe soon", not "what does the month look like".

  A month whose statement has not been imported is still a bill that is coming,
  so the projection's estimate for it is listed and marked as one. Reading an
  estimate as a bill is the mistake the flag exists to prevent, and leaving the
  card out entirely is the bigger one: it reads as nothing to pay.

  Takes the projection rather than building one, so a caller that also shows the
  bankruptcy card pays for a single projection: a 30-day slice of a 365-day
  projection is the same slice.
  """
  def upcoming_bills(projection, days \\ @upcoming_days, limit \\ @upcoming_limit) do
    upcoming_bills(projection, days, limit, Date.utc_today())
  end

  def upcoming_bills(projection, days, limit, today) do
    rows =
      projection
      |> ruler_occurrences(days)
      |> Enum.filter(&Decimal.negative?(&1.item.amount))
      |> Enum.map(&bill_row/1)

    {shown, hidden} = Enum.split(rows, limit)

    %{
      shown: shown,
      hidden_count: length(hidden),
      # What is cut off still has to be a number. A list that stops at eight
      # would otherwise hide the month's largest bill behind "e mais 17".
      hidden_total: sum_amounts(hidden),
      last_date: rows |> List.last() |> then(&(&1 && &1.date)),
      total: sum_amounts(rows),
      days: days,
      summary: bill_summary(rows, today)
    }
  end

  @soon_days 7

  # The three lines the dashboard leads with. They partition the same money the
  # full list adds up -- the soonest due date, then the rest of the week, then
  # everything after it -- so the three amounts and the total agree without the
  # reader checking. A bucket that merely highlighted the next bill and then
  # counted it again inside "até 7 dias" would not.
  defp bill_summary([], _today), do: nil

  defp bill_summary([first | _] = rows, today) do
    {next, rest} = Enum.split_with(rows, &(&1.date == first.date))
    soon_until = Date.add(today, @soon_days)
    {soon, later} = Enum.split_with(rest, &(Date.compare(&1.date, soon_until) != :gt))

    %{
      next: %{
        date: first.date,
        count: length(next),
        total: sum_amounts(next),
        # A date already past is not the next thing to pay, it is the thing
        # that should already have been paid, and the line has to say so.
        overdue?: Date.compare(first.date, today) == :lt
      },
      soon: bucket(soon),
      later: bucket(later),
      soon_days: @soon_days
    }
  end

  defp bucket(rows) do
    %{
      count: length(rows),
      total: sum_amounts(rows),
      last_date: rows |> List.last() |> then(&(&1 && &1.date))
    }
  end

  defp sum_amounts(rows), do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, &1.amount))

  defp bill_row(occurrence) do
    base = %{
      date: occurrence.date,
      label: occurrence.item.label,
      amount: Decimal.abs(occurrence.item.amount)
    }

    cond do
      Map.has_key?(occurrence, :origin) ->
        Map.merge(base, %{
          key: "card-#{occurrence.item.id}-#{occurrence.date}",
          kind: :statement,
          estimated?: occurrence.origin == :estimado,
          statement_id: Map.get(occurrence, :statement_id)
        })

      Map.has_key?(occurrence, :commitment) ->
        Map.merge(base, %{
          key: "commitment-#{occurrence.commitment.group_id}-#{occurrence.date}",
          kind: :commitment,
          estimated?: false,
          statement_id: nil
        })

      true ->
        Map.merge(base, %{
          key: "recurring-#{occurrence.item.id}-#{occurrence.date}",
          kind: :recurring,
          estimated?: false,
          statement_id: nil
        })
    end
  end

  @doc """
  The average variable spending of the last `@baseline_months` months.

  Returns the rate together with the arithmetic behind it -- `total` spent over
  `days` days, from `since` to `until` -- because a balance moved by a number
  nobody can derive is worse than no number: the screen shows the division, not
  just its result.

  Variable spending is what the projection's three event sources cannot see: an
  outflow from a cash account whose category is neither fixed (already a
  `RecurringItem`) nor credit-card (already a `card_occurrences/2` bill), and
  which is not a transfer between the user's own accounts. An uncategorized
  outflow counts — unfiled grocery money is still gone.

  Returns `nil` when the window holds no such spending, so a fresh database
  projects no baseline rather than a baseline of zero.
  """
  def variable_baseline_rate(%User{} = user) do
    today = Date.utc_today()
    days = 30 * @baseline_months
    since = Date.add(today, -days)
    total = variable_spending_total(user, since, Date.add(today, -1))

    if Decimal.equal?(total, 0) do
      nil
    else
      daily = total |> Decimal.div(days) |> Decimal.round(2)

      %{
        daily: daily,
        monthly: daily |> Decimal.mult(30) |> Decimal.round(2),
        months: @baseline_months,
        since: since,
        until: Date.add(today, -1),
        total: total,
        days: days
      }
    end
  end

  defp variable_spending_total(user, since, until) do
    fixed_category_ids =
      from(c in Ownership.scope(Category, user), where: c.type == "fixed", select: c.id)
      |> Repo.all()

    categories = Ownership.scope(Category, user)

    from(t in Ownership.scope(Transaction, user),
      left_join: c in ^categories,
      on: c.id == t.category_id,
      where: t.date >= ^since and t.date <= ^until,
      where: t.amount < 0,
      where: is_nil(t.transfer_key),
      where: is_nil(t.category_id) or t.category_id not in ^fixed_category_ids,
      where: is_nil(c.slug) or not like(c.slug, "cartao-de-credito%"),
      # A parcel of a registered commitment is projected explicitly, by
      # `commitment_occurrences/2` or inside a card's bill. Averaging it in here
      # as well would charge the same financing twice — once smeared across every
      # day of the month, once on its due date.
      where: is_nil(t.installment_group_id),
      select: sum(t.amount)
    )
    |> Scopes.cash_accounts_only(user)
    |> Repo.one()
    |> case do
      nil -> Decimal.new("0")
      total -> total
    end
  end

  # One occurrence per day, starting TOMORROW: today's variable spending is
  # already inside `current_balance/0`, so charging the average on top of it
  # would count the same day twice.
  defp variable_baseline(user, today, horizon_end) do
    case variable_baseline_rate(user) do
      nil ->
        []

      %{daily: daily} ->
        item = %{
          id: :variable_baseline,
          label: "Gasto variável (média)",
          amount: daily,
          is_salary: false
        }

        Date.range(Date.add(today, 1), horizon_end)
        |> Enum.map(&%{date: &1, item: item, balance_after: nil, baseline: true})
    end
  end

  @doc """
  The projected balance on every day from today through `days` days ahead,
  inclusive, as `[%{date: Date.t(), balance: Decimal.t()}]`.

  The balance only moves on a day something settles, so this is a step series:
  a day with no occurrence carries the previous day's balance, and a day with
  several carries the balance after the last of them.

  Built in one pass over the already-sorted occurrences rather than by calling
  `balance_on/2` per day, which would rescan the whole list for each of the
  366 days.
  """
  def daily_balances(%{starting_balance: starting_balance, occurrences: occurrences}, days) do
    today = Date.utc_today()

    {points, _remaining, _balance} =
      Enum.reduce(0..days, {[], occurrences, starting_balance}, fn offset,
                                                                   {acc, pending, balance} ->
        date = Date.add(today, offset)
        {settled, pending} = Enum.split_while(pending, &(Date.compare(&1.date, date) != :gt))

        balance =
          case List.last(settled) do
            nil -> balance
            occ -> occ.balance_after
          end

        {[%{date: date, balance: balance} | acc], pending, balance}
      end)

    Enum.reverse(points)
  end

  @doc """
  The occurrence leaving the lowest balance within `days` days, or `nil` when
  nothing settles in that window.
  """
  def minimum_point(projection, days) do
    projection
    |> occurrences_within(days)
    |> Enum.min_by(& &1.balance_after, &(Decimal.compare(&1, &2) != :gt), fn -> nil end)
  end

  @doc """
  The projected balance at the end of the projection's horizon: the balance
  after its last occurrence, or the starting balance when it has none.
  """
  def final_balance(%{starting_balance: starting_balance, occurrences: occurrences}) do
    case List.last(occurrences) do
      nil -> starting_balance
      occ -> occ.balance_after
    end
  end

  @doc """
  The lowest point the daily curve reaches over `days`, as `%{date:, balance:}`.

  When the balance never crosses zero the bankruptcy date is `nil` and the
  screen has nothing to point at, yet the horizon still has a worst day. That
  day is what a projection ending comfortably actually has to survive, so it is
  worth naming even — especially — when the news is good.

  Ties go to the earliest date: the first time the balance bottoms out is when
  the money has to be there.
  """
  def trough(projection, days \\ @default_horizon_days) do
    projection
    |> daily_balances(days)
    |> Enum.reduce(nil, fn point, lowest ->
      if is_nil(lowest) or Decimal.lt?(point.balance, lowest.balance),
        do: point,
        else: lowest
    end)
  end

  @doc """
  How much the real monthly net has swung over the last `months` complete
  months, as the standard deviation of that net.

  The projection draws one line, but a month is never the average month: over
  the last year the monthly net moved by far more than the model's bias against
  it. A trough smaller than this number is not a margin — an ordinary month
  inside the historical spread wipes it out.

  Measured on cash accounts only and ignoring transfers, the same scope the
  projection itself runs on. No attempt is made to strip one-off inflows such as
  borrowed money: any rule for spotting them would be guesswork, and leaving
  them in widens the spread, which errs toward caution.

  Returns `nil` when there is not at least a full year to measure.
  """
  def monthly_volatility(
        %User{} = user,
        months \\ @volatility_months,
        today \\ Date.utc_today()
      ) do
    window = complete_months_before(today, months)
    nets = monthly_nets(user, window)

    if length(nets) < months or Enum.all?(nets, &Decimal.equal?(&1, Decimal.new("0"))) do
      nil
    else
      mean = Decimal.div(Enum.reduce(nets, Decimal.new("0"), &Decimal.add(&2, &1)), months)

      variance =
        nets
        |> Enum.map(fn net -> net |> Decimal.sub(mean) |> then(&Decimal.mult(&1, &1)) end)
        |> Enum.reduce(Decimal.new("0"), &Decimal.add(&2, &1))
        |> Decimal.div(months)

      %{
        sigma:
          variance |> Decimal.to_float() |> :math.sqrt() |> Float.round(2) |> Decimal.from_float(),
        mean: Decimal.round(mean, 2),
        months: months,
        since: List.first(window),
        until: window |> List.last() |> Date.end_of_month()
      }
    end
  end

  # The `count` whole months that ended before `today`, oldest first. The current
  # month is excluded: it is still accumulating and would read as an unusually
  # good one.
  defp complete_months_before(today, count) do
    last = today |> Date.beginning_of_month() |> Date.add(-1) |> Date.beginning_of_month()
    index = last.year * 12 + last.month - 1

    Enum.map((count - 1)..0//-1, fn back ->
      total = index - back
      Date.new!(div(total, 12), rem(total, 12) + 1, 1)
    end)
  end

  # The net of each month in `window` (oldest first) from one grouped read.
  # A month with no cash movement has no row and counts as zero.
  defp monthly_nets(_user, []), do: []

  defp monthly_nets(user, window) do
    first = List.first(window)
    last = window |> List.last() |> Date.end_of_month()

    by_month =
      from(t in Ownership.scope(Transaction, user),
        where: t.date >= ^first and t.date <= ^last,
        where: is_nil(t.transfer_key),
        group_by: fragment("date_trunc('month', ?)::date", t.date),
        select: {type(fragment("date_trunc('month', ?)::date", t.date), :date), sum(t.amount)}
      )
      |> Scopes.cash_accounts_only(user)
      |> Repo.all()
      |> Map.new()

    Enum.map(window, &Map.get(by_month, &1, Decimal.new("0")))
  end

  @doc """
  The change of the projected final balance against the current balance, as a
  signed whole percentage. `nil` when the starting balance is zero.
  """
  def projected_change_percent(%{starting_balance: starting_balance} = projection) do
    if Decimal.equal?(starting_balance, 0) do
      nil
    else
      projection
      |> final_balance()
      |> Decimal.sub(starting_balance)
      |> Decimal.div(starting_balance)
      |> Decimal.mult(100)
      |> Decimal.round(0)
    end
  end

  @doc """
  Categories eligible for a hand-created recurring item: the ones that do not
  have an item yet, minus the credit-card categories (card bills already enter
  the projection through `card_occurrences/2`, so registering one would count
  the same money twice). Ordered by name.
  """
  def list_categories_without_recurring_item(%User{} = user) do
    taken = MapSet.new(list_recurring_items(user), & &1.category_id)

    Categories.list_categories(user)
    |> Enum.reject(&(MapSet.member?(taken, &1.id) or credit_card_category?(&1)))
    |> Enum.sort_by(& &1.name)
  end

  @doc """
  Date of the next occurrence of the salary item (is_salary: true).
  Falls back to today + 30 days when none is configured.
  """
  def next_income_date(%{occurrences: occurrences}) do
    occurrences
    |> Enum.find(& &1.item.is_salary)
    |> case do
      nil -> Date.add(Date.utc_today(), 30)
      occ -> occ.date
    end
  end

  @doc """
  How much money is missing to get from today to the salary that follows the
  bankruptcy date without the balance dropping below zero.

  Returns `%{amount:, salary_date:, low_date:}`, where `amount` is the
  non-negative opposite of the lowest daily balance from today through the day
  before that salary (earliest day wins a tie, as in `trough/2`), or `nil` when
  there is no `zero_date` or no real salary occurrence after it in the horizon.
  Unlike `next_income_date/1` it never falls back to today + 30: an invented
  date would produce an invented amount.
  """
  def shortfall_until_salary(%{zero_date: nil}), do: nil

  def shortfall_until_salary(%{zero_date: zero_date, occurrences: occurrences} = projection) do
    today = Date.utc_today()

    salary =
      Enum.find(occurrences, fn occ ->
        occ.item.is_salary and Date.compare(occ.date, zero_date) == :gt and
          Date.compare(occ.date, today) == :gt
      end)

    case salary do
      nil ->
        nil

      %{date: salary_date} ->
        low = trough(projection, Date.diff(salary_date, today) - 1)

        %{
          amount: low.balance |> Decimal.negate() |> Decimal.max(0),
          salary_date: salary_date,
          low_date: low.date
        }
    end
  end

  defp current_balance(user, accounts, opts) do
    latest_balances =
      Keyword.get_lazy(opts, :latest_balances, fn ->
        Accounting.list_latest_balances(user, accounts: accounts)
      end)

    balances_by_account = Map.new(latest_balances, &{&1.account_id, &1.final_balance})

    # Open and closed accounts alike (CL-120), each in its own currency,
    # converted to BRL (CL-112).
    entries =
      accounts
      |> Enum.reject(&(&1.is_credit_card or &1.is_order_ledger))
      |> Enum.map(&{Map.get(balances_by_account, &1.id, &1.balance), &1.currency})

    rates =
      Keyword.get_lazy(opts, :rates, fn ->
        ExchangeRates.rates_for(user, Enum.map(entries, &elem(&1, 1)))
      end)

    ExchangeRates.sum_in_brl(entries, rates)
  end

  defp with_running_balance(occurrences, starting_balance) do
    {result, _final} =
      Enum.map_reduce(occurrences, starting_balance, fn occ, balance ->
        new_balance = Decimal.add(balance, occ.item.amount)
        {%{occ | balance_after: new_balance}, new_balance}
      end)

    result
  end

  @doc """
  The bills whose day has already passed this month with nothing to show for it.

  Past the day, `future_occurrences/3` jumps to next month -- it has to, because
  the usual reason a bill's day has passed is that the bill was paid, and
  projecting it again would charge it twice. But "paid" and "not paid" look
  identical to a model that only knows when money usually leaves, so the one
  that was not paid simply disappeared: on the 9th of out/2026, four of the five
  bills past their day had really left the account and the fifth, Gás, had not,
  and nothing on any screen said so. Late in a month that has not been imported
  the gap reaches five figures.

  So the ledger is asked. A bill whose category has no outflow this month, on a
  cash account or a credit card, is still owed, and is projected on the day it
  was due -- in the past, where the
  dashboard already reads a past date as "venceu há N dias", in red. A bill paid
  early or on a card is settled: neither overdue nor projected again this month.

  Two guards keep this from inventing debts:

  * **Only money going out.** A salary that has not landed is money you are
    waiting for, not money you owe; projecting it would be the optimistic
    mistake rather than the pessimistic one.
  * **Only as far as the ledger reaches.** If the newest transaction on file
    predates the bill's due date, the month simply has not been imported, and
    every bill in it would look unpaid. Nothing is claimed past that date.
  """
  def overdue_occurrences(%User{} = user, today \\ Date.utc_today(), settled \\ nil) do
    case CashLens.Transactions.get_latest_transaction_date(user) do
      nil ->
        []

      latest ->
        settled = settled || settled_categories(user, Date.beginning_of_month(today), today)
        overdue_for(today, latest, settled, user)
    end
  end

  defp overdue_for(today, latest, settled, user) do
    list_recurring_items(user)
    |> Enum.filter(&overdue?(&1, today, latest, settled))
    |> Enum.map(fn item ->
      %{
        date: clamp_day(today.year, today.month, item.day_of_month),
        item: item,
        balance_after: nil,
        overdue: true
      }
    end)
  end

  defp overdue?(item, today, latest, settled) do
    due = clamp_day(today.year, today.month, item.day_of_month)

    item.active and
      Decimal.negative?(item.amount) and
      Date.compare(due, today) == :lt and
      Date.compare(latest, due) != :lt and
      not MapSet.member?(settled, item.category_id)
  end

  # An outflow bill whose category is settled has already happened this month,
  # whether its day is past, today or still ahead: the occurrence in the current
  # month is dropped and later months project normally.
  defp paid_this_month?(%{date: date, item: item}, today, settled) do
    Decimal.negative?(item.amount) and
      date.year == today.year and date.month == today.month and
      MapSet.member?(settled, item.category_id)
  end

  # Which categories already have an outflow on them this month, on any account
  # (a card payment counts). One row is enough: this answers "did this bill
  # happen", not "how much of it". Money coming in does not pay a bill.
  defp settled_categories(user, from, to) do
    Transaction
    |> Ownership.scope(user)
    |> where([t], t.date >= ^from and t.date <= ^to)
    |> where([t], t.amount < 0)
    |> where([t], not is_nil(t.category_id))
    |> select([t], t.category_id)
    |> distinct(true)
    |> Repo.all()
    |> MapSet.new()
  end

  defp future_occurrences(%RecurringItem{} = item, today, horizon_end) do
    first = next_occurrence_date(item.day_of_month, today)

    first
    |> Stream.iterate(&next_month_date(&1, item.day_of_month))
    |> Enum.take_while(&(Date.compare(&1, horizon_end) != :gt))
    |> Enum.map(&%{date: &1, item: item, balance_after: nil})
  end

  @doc false
  def next_occurrence_date(day_of_month, today) do
    this_month = clamp_day(today.year, today.month, day_of_month)

    if this_month.day >= today.day do
      this_month
    else
      next_month_date(today, day_of_month)
    end
  end

  defp next_month_date(date, day_of_month) do
    {year, month} = add_month(date.year, date.month)
    clamp_day(year, month, day_of_month)
  end

  defp add_month(year, 12), do: {year + 1, 1}
  defp add_month(year, month), do: {year, month + 1}

  defp clamp_day(year, month, day) do
    last_day = Date.new!(year, month, 1) |> Date.days_in_month()
    Date.new!(year, month, min(day, last_day))
  end

  @doc """
  One outflow occurrence per credit-card account (with a configured
  closing_day/due_day) per due-month in [today, horizon_end]: the real
  unpaid boleto for that month if one was imported, otherwise an estimate
  from the account's most recent boleto (within @history_months) plus that
  month's known installments. Paid months and cycle-less accounts produce
  no occurrence.
  """
  def card_occurrences(%User{} = user, today, horizon_end, opts \\ []) do
    opts
    |> Keyword.get_lazy(:accounts, fn -> Accounts.list_accounts(user) end)
    |> card_accounts()
    |> Enum.flat_map(&card_account_occurrences(user, &1, today, horizon_end))
  end

  defp card_accounts(accounts) do
    accounts
    |> Enum.filter(fn a ->
      a.is_credit_card and not a.is_closed and is_integer(a.closing_day) and
        is_integer(a.due_day)
    end)
  end

  # Everything a card's walk needs is read once, up front, and every due-month
  # is derived from those results in memory: the card's statements over the
  # walked months, its recent-bill sample, and its installment groups.
  #
  # The walk covers every month from today's to the horizon's. A month whose
  # `due_day` date falls inside the window is resolved as before (a real
  # statement, else an estimate). A month whose `due_day` date does not -- the
  # current month once `due_day` has passed, say -- still lists a real unpaid
  # statement due inside the window (a weekend shift, a manual entry), and
  # never an estimate, so the bill is neither lost nor counted twice.
  defp card_account_occurrences(user, account, today, horizon_end) do
    statements = statements_for_months(user, account.id, card_months(today, horizon_end))

    walked =
      today
      |> card_months(horizon_end)
      |> Enum.map(&resolve_card_month(&1, account.due_day, statements, today, horizon_end))
      |> Enum.reject(&is_nil/1)

    if walked == [] do
      []
    else
      groups = Installments.list_account_groups(user, account.id)

      base =
        if Enum.any?(walked, &(&1.estimable? and is_nil(&1.statement))),
          do: estimate_base(user, account, groups)

      walked
      |> Enum.map(&walked_card_occurrence(user, &1, account, base, groups))
      |> Enum.reject(&is_nil/1)
    end
  end

  defp walked_card_occurrence(user, %{estimable?: true} = m, account, base, groups),
    do: card_occurrence_for_date(user, account, m.date, m.statement, base, groups)

  defp walked_card_occurrence(user, m, account, _base, groups),
    do: card_occurrence_for_date(user, account, m.date, m.statement, nil, groups)

  # `estimable?` marks a month whose `due_day` date is inside the window: only
  # those may fall back to an estimate. Other months are walked only to list a
  # real unpaid statement.
  defp resolve_card_month(month, due_day, statements, today, horizon_end) do
    date = clamp_day(month.year, month.month, due_day)
    statement = statement_for_month(statements, month)
    estimable? = in_window?(date, today, horizon_end)

    if estimable? or listed_outside_walk?(statement, today, horizon_end) do
      %{date: date, statement: statement, estimable?: estimable?}
    end
  end

  defp in_window?(date, today, horizon_end),
    do: Date.compare(date, today) != :lt and Date.compare(date, horizon_end) != :gt

  # An unpaid real statement due inside the window, in a month whose `due_day`
  # date is outside it.
  defp listed_outside_walk?(
         %Statement{payment_transaction_id: nil, due_date: due},
         today,
         horizon_end
       ),
       do: Date.compare(due, today) != :lt and Date.compare(due, horizon_end) != :gt

  defp listed_outside_walk?(_statement, _today, _horizon_end), do: false

  defp card_months(today, horizon_end) do
    today
    |> Date.beginning_of_month()
    |> Stream.iterate(&(&1 |> Date.end_of_month() |> Date.add(1)))
    |> Enum.take_while(&(Date.compare(&1, horizon_end) != :gt))
  end

  defp card_occurrence_for_date(user, account, date, statement, base, groups) do
    month = Date.beginning_of_month(date)

    case statement do
      %Statement{payment_transaction_id: nil} = s ->
        account
        |> build_card_occurrence(s.due_date, statement_amount(user, s), :boleto, nil)
        |> Map.put(:statement_id, s.id)

      %Statement{} ->
        nil

      nil ->
        case estimate_for_month(base, groups, month) do
          nil ->
            nil

          %{amount: amount, replacement: replacement} ->
            month_groups = Installments.groups_due_in_month(groups, month)

            build_card_occurrence(
              account,
              date,
              amount,
              :estimado,
              {month, month_groups, replacement}
            )
        end
    end
  end

  # One read of the card's statements over the whole walk. The window is
  # month-aligned -- first day of the first walked month to last day of the last
  # -- because a month is looked up whole: a statement already past today but in
  # the current month, or one due after the horizon end but in its last month,
  # still decides that month.
  defp statements_for_months(user, account_id, months) do
    from_date = List.first(months)
    to_date = months |> List.last() |> Date.end_of_month()

    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^account_id and s.due_date >= ^from_date and s.due_date <= ^to_date
    )
    |> Repo.all()
  end

  # The statement of `month`: the latest by `{due_date, inserted_at}` among
  # those whose due date lands in it.
  defp statement_for_month(statements, month) do
    statements
    |> Enum.filter(&(Date.beginning_of_month(&1.due_date) == month))
    |> Enum.sort(&(statement_order(&1, &2) != :lt))
    |> List.first()
  end

  # Latest first, compared as calendar values: structs compare by field order
  # under `==`/`<`, which is not chronological.
  defp statement_order(a, b) do
    case Date.compare(a.due_date, b.due_date) do
      :eq -> DateTime.compare(to_utc(a.inserted_at), to_utc(b.inserted_at))
      other -> other
    end
  end

  defp to_utc(%DateTime{} = dt), do: dt
  defp to_utc(%NaiveDateTime{} = dt), do: DateTime.from_naive!(dt, "Etc/UTC")

  # What a bill takes out of the account, as a negative number -- and never a
  # positive one. A bill whose total comes out at or below zero takes nothing
  # out; it does not put anything in. A card settles against the next bill, not
  # against the current account, so projecting a credit as money arriving on the
  # due date invents cash that no bank will move: the Amazon bill of out/2026
  # was projected as a deposit of 226,32 beside the salary.
  #
  # It reaches the estimate too, through `variable_part/1`, where a bill with
  # nothing to pay now counts as a month of zero spending instead of a month of
  # negative spending that drags the card's whole average down.
  defp statement_amount(_user, %Statement{total_a_pagar: total}) when not is_nil(total),
    do: outflow(Decimal.negate(total))

  defp statement_amount(user, %Statement{id: id}) do
    user
    |> CreditCards.statement_transactions(id)
    |> Enum.reduce(Decimal.new("0"), &Decimal.add(&2, &1.amount))
    |> outflow()
  end

  defp outflow(amount), do: Decimal.min(amount, Decimal.new("0"))

  # The estimate is the average of this card's recent bills, not its last one.
  # A single bill is a sample of one: the Ourocard's last four came in at
  # 14.391,19 / 11.938,58 / 14.995,67 / 14.018,20, so whichever happened to be
  # most recent drove the whole year's projection, and a light month projected a
  # light year.
  #
  # What gets averaged is each bill's VARIABLE part -- the bill minus the
  # installments known for its own competência -- and the installments charged
  # on top are `max(scheduled, typical)`: the parcels this month's plans
  # actually bill, or the card's usual parcel load, whichever is larger.
  #
  # The floor is the whole point. Only the parcels already imported are
  # knowable, so a schedule read on its own runs dry: the Ourocard's known
  # parcels fall from 5.666,83 this month to 0 by set/2027. Twelve months of
  # history say otherwise -- the total grew from 968,75 to 5.684,09 and then
  # held there, because each plan that finishes is replaced by a new purchase.
  # Projecting the run-off as a saving understated the next year's spending by
  # about 3.800 a month. The excess over `scheduled` is disclosed separately,
  # as a trend, so no finished plan is ever shown billing a parcel it does not
  # have.
  #
  # Equivalently: the month is charged the gross bill average, plus only the
  # part of its scheduled parcels that exceeds the usual load. A month carrying
  # an unusually heavy schedule is still projected heavier than its neighbours.
  # The month-independent half of the estimate, computed once per card: the
  # recent-bill sample's average variable part and typical installment load.
  defp estimate_base(user, account, groups) do
    since = Date.add(Date.utc_today(), -30 * @history_months)

    recent =
      from(s in Ownership.scope(Statement, user),
        where: s.account_id == ^account.id and not is_nil(s.due_date) and s.due_date >= ^since,
        order_by: [desc: s.due_date],
        limit: @estimate_sample
      )
      |> Repo.all()

    case recent do
      [] ->
        nil

      statements ->
        parts = Enum.map(statements, &variable_part(user, &1, groups))

        %{
          variable: parts |> Enum.map(& &1.variable) |> average(),
          typical: parts |> Enum.map(& &1.installments) |> average()
        }
    end
  end

  defp estimate_for_month(nil, _groups, _month), do: nil

  defp estimate_for_month(%{variable: variable, typical: typical}, groups, month) do
    scheduled = Installments.total_due_in_month(groups, month)
    replacement = Decimal.max(Decimal.sub(typical, scheduled), Decimal.new("0"))

    %{
      amount: variable |> Decimal.sub(scheduled) |> Decimal.sub(replacement),
      replacement: replacement
    }
  end

  defp variable_part(user, %Statement{} = statement, groups) do
    competencia = statement.competencia || Date.beginning_of_month(statement.due_date)
    installments = Installments.total_due_in_month(groups, competencia)

    %{
      variable: user |> statement_amount(statement) |> Decimal.add(installments),
      installments: installments
    }
  end

  defp average(amounts) do
    amounts
    |> Enum.reduce(Decimal.new("0"), &Decimal.add(&2, &1))
    |> Decimal.div(length(amounts))
    |> Decimal.round(2)
  end

  defp build_card_occurrence(account, date, amount, origin, installments) do
    {total, groups} = installment_disclosure(installments)

    %{
      date: date,
      item: %{id: account.id, label: "Fatura #{account.name}", amount: amount, is_salary: false},
      balance_after: nil,
      origin: origin,
      installment_total: total,
      installment_groups: groups
    }
  end

  # A :boleto is a real imported statement: its amount is the statement's own
  # total and no installment breakdown is computed for it.
  defp installment_disclosure(nil), do: {Decimal.new("0"), []}

  defp installment_disclosure({month, groups, replacement}) do
    disclosed =
      groups
      |> Enum.map(fn group ->
        %{
          id: group.id,
          description: group.description_pattern,
          parcel_value: Installments.parcel_value(group),
          parcel_number: Installments.parcel_position(group, month),
          installments: group.installments
        }
      end)
      |> maybe_disclose_replacement(replacement)

    total =
      Enum.reduce(disclosed, Decimal.new("0"), fn g, acc -> Decimal.add(acc, g.parcel_value) end)

    {total, disclosed}
  end

  # The replacement is charged, so it has to be shown -- but never attributed to
  # a plan. It gets its own line, named for what it is: the parcels this card
  # usually carries and that the known schedule no longer accounts for. Without
  # it the breakdown would total less than the bill it claims to explain.
  defp maybe_disclose_replacement(disclosed, replacement) do
    if Decimal.positive?(replacement) do
      disclosed ++
        [
          %{
            id: :replacement,
            description: "Novas parcelas (tendência)",
            parcel_value: replacement,
            parcel_number: nil,
            installments: nil
          }
        ]
    else
      disclosed
    end
  end

  @doc """
  Temporary recurrences: one occurrence per parcel, inside the horizon, for every
  commitment whose parcels are *not* already folded into a credit-card bill.

  Membership comes from `Installments.list_off_card_groups/1`, which decides by
  the account the parcels land on — the very fact that drives
  `Installments.account_installment_total/2` on the card-bill side. Because
  bill-inclusion is a strict subset of ruler-exclusion, a commitment can never be
  counted on both sides, whatever its `commitment_type` says.
  """
  def commitment_occurrences(%User{} = user, today, horizon_end) do
    Installments.list_off_card_groups(user)
    |> Enum.flat_map(&group_occurrences(&1, today, horizon_end))
  end

  defp group_occurrences(
         %{start_date: %Date{} = start_date, installments: n} = group,
         today,
         horizon_end
       )
       when is_integer(n) and n >= 1 do
    amount = group |> Installments.parcel_value() |> Decimal.negate()
    ends_on = Installments.last_installment_date(group)

    0..(n - 1)
    |> Enum.map(&{&1 + 1, Installments.add_months(start_date, &1)})
    |> Enum.filter(fn {_position, date} ->
      Date.compare(date, today) != :lt and Date.compare(date, horizon_end) != :gt
    end)
    |> Enum.map(fn {position, date} ->
      %{
        date: date,
        item: %{
          id: group.id,
          label: group.description_pattern,
          amount: amount,
          is_salary: false
        },
        balance_after: nil,
        commitment: %{
          group_id: group.id,
          parcel_number: position,
          installments: n,
          ends_on: ends_on,
          commitment_type: Installments.commitment_type(group)
        }
      }
    end)
  end

  # coveralls-ignore-next-line — defensive: both fields are required by the changeset.
  defp group_occurrences(_group, _today, _horizon_end), do: []
end
