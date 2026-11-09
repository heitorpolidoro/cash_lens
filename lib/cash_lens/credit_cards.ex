defmodule CashLens.CreditCards do
  @moduledoc """
  Credit-card statement (fatura) context.

  Every function that touches rows takes the `%CashLens.Users.User{}` it acts
  for as its first argument and filters every table it reads or writes (joins
  and subqueries included) through `CashLens.Ownership.scope/2`. Another user's
  statement, payment or transaction is never read or changed: getters raise
  `Ecto.NoResultsError`, writes return `{:error, :not_found}`.
  """
  import Ecto.Query
  alias CashLens.Accounts.Account
  alias CashLens.CreditCards.Matcher
  alias CashLens.CreditCards.Statement
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User
  alias Ecto.Multi

  @closing_offset 7

  @doc """
  Creates a statement owned by `user`, or updates the one already recorded for
  the same account and cycle. A `"user_id"` in `attrs` is ignored.
  """
  def create_statement(%User{} = user, attrs) do
    account_id = Map.get(attrs, :account_id) || Map.get(attrs, "account_id")
    competencia = Map.get(attrs, :competencia) || Map.get(attrs, "competencia")
    due_date = Map.get(attrs, :due_date) || Map.get(attrs, "due_date")

    existing = find_existing_statement(user, account_id, competencia, due_date)

    case existing do
      %Statement{} = statement ->
        update_statement(user, statement, attrs)

      nil ->
        %Statement{user_id: user.id}
        |> Statement.changeset(attrs)
        |> Repo.insert()
    end
  end

  defp find_existing_statement(_user, nil, _competencia, _due_date), do: nil
  defp find_existing_statement(_user, false, _competencia, _due_date), do: nil

  defp find_existing_statement(user, account_id, nil, due_date)
       when due_date not in [nil, false] do
    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^account_id and s.due_date == ^due_date and is_nil(s.competencia),
      order_by: [desc: s.inserted_at],
      limit: 1
    )
    |> Repo.one()
  end

  defp find_existing_statement(user, account_id, competencia, _due_date)
       when competencia not in [nil, false] do
    get_statement_by_account_and_competencia(user, account_id, competencia)
  end

  defp find_existing_statement(_user, _account_id, _competencia, _due_date), do: nil

  def get_statement!(%User{} = user, id) do
    case fetch_statement(user, id) do
      nil -> raise Ecto.NoResultsError, queryable: Statement
      statement -> statement
    end
  end

  @doc "One of the user's statements, or `nil` for an unknown id or anyone else's."
  def get_statement(%User{} = user, id), do: fetch_statement(user, id)

  defp fetch_statement(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Statement |> Ownership.scope(user) |> Repo.get(id)
      :error -> nil
    end
  end

  # Whether every id names a transaction the user owns.
  defp all_transactions_owned?(_user, []), do: true

  defp all_transactions_owned?(user, ids) do
    casted = Enum.map(ids, &Ecto.UUID.cast/1)

    if Enum.all?(casted, &match?({:ok, _}, &1)) do
      ids = casted |> Enum.map(fn {:ok, id} -> id end) |> Enum.uniq()

      owned =
        Repo.aggregate(from(t in Ownership.scope(Transaction, user), where: t.id in ^ids), :count)

      owned == length(ids)
    else
      false
    end
  end

  def get_statement_by_account_and_competencia(%User{} = user, account_id, %Date{} = competencia) do
    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^account_id and s.competencia == ^competencia,
      order_by: [desc: s.inserted_at],
      limit: 1
    )
    |> Repo.one()
  end

  @doc """
  Updates one of the user's statements; `{:error, :not_found}` for anyone else's.
  """
  def update_statement(%User{} = user, %Statement{id: id}, attrs) do
    case fetch_statement(user, id) do
      nil ->
        {:error, :not_found}

      statement ->
        statement
        |> Statement.changeset(attrs)
        |> Repo.update()
    end
  end

  @doc """
  Lists the boletos (statements with a `due_date`) belonging to an account.
  Used by the directory importer to detect billing-cycle divergences.
  """
  def list_boletos_for_account(%User{} = user, account_id) do
    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^account_id and not is_nil(s.due_date)
    )
    |> Repo.all()
  end

  @doc """
  Resolves a statement's competência: the parsed due-date month when the source
  carried a Vencimento, otherwise the month of the statement's latest
  transaction. The fallback keeps every statement labelled — including sources
  with no due date at all (OFX, or Bradesco's minimal near-zero PDFs) — instead
  of leaving competência blank. Returns nil only when neither is available.
  """
  def competencia_from(%Date{} = competencia, _transactions), do: competencia

  def competencia_from(nil, transactions) do
    transactions
    |> Enum.map(&Map.get(&1, :date))
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      dates -> dates |> Enum.max(Date) |> Date.beginning_of_month()
    end
  end

  @doc """
  Competência for a statement, preferring the cycle over the transaction-date
  heuristic. Boleto (meta already has a competência from its Vencimento) → that.
  Non-boleto with a configured cycle → derived from closing_day/due_day and the
  latest transaction. Non-boleto without a cycle → `competencia_from/2`.
  """
  def competencia_for(_account, %{competencia: %Date{} = competencia}, _transactions),
    do: competencia

  def competencia_for(%{closing_day: c, due_day: d}, _meta, transactions)
      when is_integer(c) and is_integer(d) do
    case latest_transaction_date(transactions) do
      nil ->
        nil

      latest ->
        latest |> first_closing_after(c) |> due_from_closing(c, d) |> Date.beginning_of_month()
    end
  end

  def competencia_for(_account, meta, transactions),
    do: competencia_from(meta.competencia, transactions)

  defp latest_transaction_date(transactions) do
    transactions
    |> Enum.map(&Map.get(&1, :date))
    |> Enum.reject(&is_nil/1)
    |> Enum.max(Date, fn -> nil end)
  end

  # First `closing_day` strictly after `date` (rolls to next month if the
  # closing day of `date`'s month has already passed).
  defp first_closing_after(%Date{} = date, closing_day) do
    this = clamp_day(date.year, date.month, closing_day)

    if Date.compare(this, date) == :gt do
      this
    else
      {y, m} = next_month(date.year, date.month)
      clamp_day(y, m, closing_day)
    end
  end

  # Due date after a closing: same month when due_day is later than closing_day,
  # otherwise the following month.
  defp due_from_closing(%Date{} = closing, closing_day, due_day) do
    if due_day > closing_day do
      clamp_day(closing.year, closing.month, due_day)
    else
      {y, m} = next_month(closing.year, closing.month)
      clamp_day(y, m, due_day)
    end
  end

  defp clamp_day(year, month, day) do
    max_day = Date.days_in_month(Date.new!(year, month, 1))
    Date.new!(year, month, min(day, max_day))
  end

  defp next_month(year, 12), do: {year + 1, 1}
  defp next_month(year, month), do: {year, month + 1}

  @doc """
  Backfills a single already-imported statement file: creates a `Statement`
  record for it, then stamps the matching *already-existing* transactions
  with `import_batch_id` by recomputing the exact fingerprint the original
  import produced (same dedup key + same per-file occurrence index), and
  finally attempts to auto-link the statement to its payment.

  Only `import_batch_id` (and `updated_at`) are touched on the matched rows
  — category, amount, description, etc. are never modified. Rows whose
  fingerprint isn't found (e.g. already deleted) are simply not matched;
  no transactions are inserted here.
  """
  def backfill_file(%User{} = user, account, parsed_transactions, meta, source_file) do
    with %Account{} <- Account |> Ownership.scope(user) |> Repo.get(account.id),
         {:ok, statement} <-
           create_statement(user, %{
             account_id: account.id,
             due_date: meta.due_date,
             total_a_pagar: meta.total_a_pagar,
             competencia: competencia_from(meta.competencia, parsed_transactions),
             source_file: source_file
           }) do
      stamp_batch(user, account, parsed_transactions, statement)

      line_total =
        Enum.reduce(parsed_transactions, Decimal.new(0), &Decimal.add(&2, &1.amount))

      Matcher.auto_link(user, statement, line_total)

      {:ok, statement}
    else
      nil -> {:error, :not_found}
      {:error, _} = error -> error
    end
  end

  defp stamp_batch(user, account, parsed_transactions, statement) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    parsed_transactions
    |> with_occurrence_indices(account.id)
    |> Enum.each(fn {data, index} ->
      fp = fingerprint_for(data, account.id, index)

      from(t in Ownership.scope(Transaction, user), where: t.fingerprint == ^fp)
      |> Repo.update_all(set: [import_batch_id: statement.id, updated_at: now])
    end)
  end

  # Mirrors CashLens.Parsers.Ingestor's assign_occurrence_indices/2: the
  # 0-based ordinal of each row among otherwise-identical rows (same
  # dedup_key) within this single file, in input order. Reproducing the
  # exact same batch order as the original import is what makes the
  # recomputed fingerprints match the fingerprints already on disk.
  defp with_occurrence_indices(parsed, account_id) do
    {tagged, _seen} =
      Enum.map_reduce(parsed, %{}, fn data, seen ->
        key = data |> Map.put(:account_id, account_id) |> Transaction.dedup_key()
        index = Map.get(seen, key, 0)
        {{data, index}, Map.put(seen, key, index + 1)}
      end)

    tagged
  end

  defp fingerprint_for(data, account_id, index) do
    data
    |> Map.put(:account_id, account_id)
    |> Transaction.fingerprint(index)
  end

  @doc """
  :absorbed — absorbed by another statement (highest priority).
  :settled — nothing to pay: see `settled?/1` (zero or negative total, no payment).
  :pending — no due date, no payment linked, not absorbed.
  :open  — no payment linked (but has due date).
  :divergent — payment linked but its amount differs from the statement's
    total_a_pagar (falling back to line_total when total is nil).
  :linked — payment linked and amount matches.
  """
  def statement_status(%Statement{absorbed_by_statement_id: id}, _line_total)
      when not is_nil(id),
      do: :absorbed

  def statement_status(%Statement{} = statement, _line_total)
      when is_nil(statement.payment_transaction_id) and
             is_struct(statement.total_a_pagar, Decimal) do
    cond do
      settled?(statement) -> :settled
      is_nil(statement.due_date) -> :pending
      true -> :open
    end
  end

  def statement_status(%Statement{due_date: nil, payment_transaction_id: nil}, _line_total),
    do: :pending

  def statement_status(%Statement{payment_transaction_id: nil}, _line_total), do: :open

  def statement_status(%Statement{} = statement, line_total) do
    # The payment is the statement owner's own transaction (the foreign key is
    # validated on write); it is read through the same owner filter.
    payment =
      Transaction
      |> Ownership.scope(%User{id: statement.user_id})
      |> Repo.get!(statement.payment_transaction_id)

    target = statement.total_a_pagar || line_total

    if Decimal.equal?(payment.amount, target) or
         Decimal.equal?(payment.amount, Decimal.negate(target)) do
      :linked
    else
      :divergent
    end
  end

  def statement_transactions(%User{} = user, statement_id) do
    from(t in Ownership.scope(Transaction, user),
      where: t.import_batch_id == ^statement_id,
      order_by: [asc: t.date, asc: t.inserted_at],
      preload: [:category, :installment_group]
    )
    |> Repo.all()
  end

  @doc """
  Debits on a statement's own card that belong to no statement yet.

  A transaction joins a statement through `import_batch_id` — there is no
  `statement_id` column — which an import or `create_manual_statement/2` sets at
  creation. A purchase that arrived outside either path has no way back in, so
  these are the rows a statement can still adopt.

  Restricted to the statement's own account: a card's bill can only ever contain
  that card's spending.
  """
  def attachable_transactions(%User{} = user, %Statement{} = statement, limit \\ 50) do
    from(t in Ownership.scope(Transaction, user),
      where: t.account_id == ^statement.account_id,
      where: is_nil(t.import_batch_id),
      order_by: [desc: t.date, desc: t.inserted_at],
      limit: ^limit,
      preload: [:category]
    )
    |> Repo.all()
  end

  @doc """
  Puts existing transactions on `statement`, returning how many moved.

  Both conditions are re-checked in the write itself rather than trusted from
  the caller: the row must be on the statement's own account and must still
  belong to no statement. A stale page offering a transaction that has since
  been claimed elsewhere therefore moves nothing instead of stealing it.
  """
  def attach_transactions(%User{} = user, %Statement{id: id}, transaction_ids)
      when is_list(transaction_ids) do
    with %Statement{} = statement <- fetch_statement(user, id),
         true <- all_transactions_owned?(user, transaction_ids) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {count, _} =
        from(t in Ownership.scope(Transaction, user),
          where: t.id in ^transaction_ids,
          where: t.account_id == ^statement.account_id,
          where: is_nil(t.import_batch_id)
        )
        |> Repo.update_all(set: [import_batch_id: statement.id, updated_at: now])

      {:ok, count}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Takes a transaction back off its statement, leaving the transaction itself
  untouched. The inverse of `attach_transactions/2`.
  """
  def detach_transaction(%User{} = user, %Statement{id: id}, transaction_id) do
    with %Statement{} = statement <- fetch_statement(user, id),
         true <- all_transactions_owned?(user, [transaction_id]) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      {count, _} =
        from(t in Ownership.scope(Transaction, user),
          where: t.id == ^transaction_id and t.import_batch_id == ^statement.id
        )
        |> Repo.update_all(set: [import_batch_id: nil, updated_at: now])

      {:ok, count}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Presentation-level lifecycle of a statement, on top of `statement_status/2`:

    * `:absorbed` — absorbed by another statement (wins over everything else).
    * `:paid` — a payment transaction is linked, or the statement is settled
      (see `settled?/1`): a zero or negative total has nothing to pay.
    * `:closed` — no payment and a consolidated `total_a_pagar`.
    * `:open` — no payment and no consolidated total (cycle still accumulating).
  """
  def lifecycle_status(%Statement{absorbed_by_statement_id: id}) when not is_nil(id),
    do: :absorbed

  def lifecycle_status(%Statement{payment_transaction_id: id}) when not is_nil(id), do: :paid
  def lifecycle_status(%Statement{total_a_pagar: nil}), do: :open

  def lifecycle_status(%Statement{} = statement),
    do: if(settled?(statement), do: :paid, else: :closed)

  @doc """
  True when a statement has nothing to pay: not absorbed, no payment linked and
  a `total_a_pagar` that is zero or negative (a negative total is a credit
  carried into the next bill). A nil total is never settled.
  """
  def settled?(%Statement{
        absorbed_by_statement_id: nil,
        payment_transaction_id: nil,
        total_a_pagar: %Decimal{} = total
      }),
      do: not Decimal.positive?(total)

  def settled?(%Statement{}), do: false

  @doc """
  A row for every card that has no statement for the current cycle yet.

  The list only ever showed statements, so a card whose bill has not arrived
  was simply absent -- indistinguishable from a card with nothing to pay, and
  invisible exactly when it is worth chasing. These rows carry no statement:
  they say which cycle is missing and why.

  Two states, and the closing day is what separates them. Before it, there is
  nothing to expect yet -- the cycle is still accumulating. After it, the bill
  exists at the bank and is not here, which is a bill to go and fetch.

  A card with no closing day configured cannot be said to have closed, so it
  stays in the first state rather than accusing an import that was never late.
  Archived cards are left out; a card nobody uses is not waiting for anything.
  """
  def pending_cycles(%User{} = user, entries, today \\ Date.utc_today()) do
    competencia = Date.beginning_of_month(today)

    covered =
      entries
      |> Enum.filter(&(&1.statement.competencia == competencia))
      |> MapSet.new(& &1.account.id)

    user
    |> CashLens.Accounts.list_credit_cards(include_closed: false)
    |> Enum.reject(&MapSet.member?(covered, &1.id))
    |> Enum.map(&pending_entry(&1, competencia, today))
    |> Enum.sort_by(& &1.account.name)
  end

  defp pending_entry(card, competencia, today) do
    %{
      statement: nil,
      account: card,
      competencia: competencia,
      lifecycle: if(cycle_closed?(card, today), do: :awaiting, else: :not_closed),
      line_total: Decimal.new(0),
      line_count: 0,
      amount: nil,
      payment: nil,
      absorbed_into: nil
    }
  end

  defp cycle_closed?(%{closing_day: nil}, _today), do: false
  defp cycle_closed?(%{closing_day: closing_day}, today), do: today.day > closing_day

  def list_statements(%User{} = user) do
    statements =
      from(s in Ownership.scope(Statement, user),
        preload: [:account, :absorbed_by, :payment_transaction],
        order_by: [desc_nulls_last: s.competencia, desc_nulls_last: s.due_date]
      )
      |> Repo.all()

    totals =
      from(t in Ownership.scope(Transaction, user),
        where: not is_nil(t.import_batch_id),
        group_by: t.import_batch_id,
        select: {t.import_batch_id, sum(t.amount), count(t.id)}
      )
      |> Repo.all()
      |> Map.new(fn {id, sum, count} -> {id, {sum || Decimal.new(0), count}} end)

    Enum.map(statements, fn s ->
      {line_total, line_count} = Map.get(totals, s.id, {Decimal.new(0), 0})

      %{
        statement: s,
        account: s.account,
        line_total: line_total,
        line_count: line_count,
        status: statement_status(s, line_total),
        lifecycle: lifecycle_status(s),
        amount: bill_amount(s, line_total),
        payment: s.payment_transaction,
        absorbed_into: s.absorbed_by && s.absorbed_by.competencia
      }
    end)
  end

  @manual_source "manual"

  @doc """
  The `source_file` value marking a statement typed by hand rather than parsed
  from a file.
  """
  def manual_source, do: @manual_source

  @doc """
  Creates a statement from typed values, with its cycle lines, and offers it to
  the auto-matcher.

  `lines` is a list of `%{date, description, amount}`, each stored as a
  transaction on the card's own account and stamped with the new statement's
  id, exactly as an imported cycle would be. The whole thing is one
  transaction: a bad line leaves no half-made statement behind.

  Never merges into an existing cycle: when the card already has a statement
  for the cycle (the same account + competência, or the same account + due
  date among statements without a competência — the key `create_statement/2`
  uses), it returns `{:error, {:already_exists, statement}}` carrying that
  statement and writes nothing. `{:ok, statement}` therefore always means a new
  row was inserted. Imports keep the upsert of `create_statement/2`.

  Exists because a bank app will refuse to produce a PDF for a small or
  negative bill, which leaves the payment in the account with nothing to
  reconcile against.
  """
  def create_manual_statement(%User{} = user, attrs, lines \\ []) do
    Multi.new()
    |> Multi.run(:statement, fn _repo, _ -> insert_manual_statement(user, attrs) end)
    |> Multi.run(:lines, fn _repo, %{statement: statement} ->
      insert_manual_lines(user, statement, lines)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{statement: statement, lines: inserted}} ->
        line_total = Enum.reduce(inserted, Decimal.new(0), &Decimal.add(&2, &1.amount))
        Matcher.auto_link(user, statement, line_total)
        {:ok, get_statement!(user, statement.id)}

      {:error, _step, reason, _} ->
        {:error, reason}
    end
  end

  defp insert_manual_statement(user, attrs) do
    account_id = Map.get(attrs, :account_id)
    competencia = Map.get(attrs, :competencia)
    due_date = Map.get(attrs, :due_date)

    case find_existing_statement(user, account_id, competencia, due_date) do
      %Statement{} = existing ->
        {:error, {:already_exists, existing}}

      nil ->
        %Statement{user_id: user.id}
        |> Statement.changeset(Map.put(attrs, :source_file, @manual_source))
        |> Repo.insert()
    end
  end

  defp insert_manual_lines(_user, _statement, []), do: {:ok, []}

  defp insert_manual_lines(user, statement, lines) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
      attrs =
        line
        |> Map.put(:account_id, statement.account_id)
        |> Map.put(:import_batch_id, statement.id)
        |> Map.put(:source, "manual")

      case CashLens.Transactions.create_transaction(user, attrs) do
        {:ok, :duplicate} -> {:cont, {:ok, acc}}
        {:ok, transaction} -> {:cont, {:ok, [transaction | acc]}}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  @doc """
  Gaps worth acting on, over the statement entries given.

  Two signals only, both unambiguous:

    * `:missing_months` — competências with no statement, between each card's
      first and last. A card is only checked inside its own range, so a card
      that simply started later is never reported.
    * `:overdue` — closed statements whose due date has passed with no payment
      linked.

  Deliberately NOT reported: a statement whose total does not equal the sum of
  its lines. A cycle's credits are the previous bill's payment, so the honest
  equation needs the previous balance, which is not stored — checking without
  it flags almost every statement.
  """
  def statement_gaps(entries, today \\ Date.utc_today()) do
    %{
      missing_months: missing_months(entries),
      overdue:
        entries
        |> Enum.filter(fn e ->
          e.lifecycle == :closed and e.statement.due_date != nil and
            Date.compare(e.statement.due_date, today) == :lt
        end)
        |> Enum.sort_by(& &1.statement.due_date, Date)
    }
  end

  @doc """
  Credit-card cycles that have already closed but have no statement on record.

  A statement's competência is the month its bill falls due, so the closing that
  produced it sits one `closing_day` earlier — in the same month when `due_day`
  is later than `closing_day`, in the previous month otherwise. A competência
  whose closing is in the past is a bill the card has issued; without a row for
  it, nothing on the forecast or the statements screen accounts for that spend.
  The bill is only available the day after closing, so a cycle counts as closed
  once its closing date is strictly before `today`.

  This is the signal `statement_gaps/2` structurally cannot give: `missing_months`
  only looks *between* a card's first and last imported competência, so the cycle
  that just closed — always the newest one — is never inside that range.

  Scans the last `cycles` closed competências per card, newest first. Cards
  without both `closing_day` and `due_day` are skipped: with no cycle configured
  there is no closing date to have passed.
  """
  def closed_without_statement(%User{} = user, today \\ Date.utc_today(), cycles \\ 3) do
    accounts =
      from(a in Ownership.scope(Account, user),
        where: a.is_credit_card == true and a.is_closed == false,
        where: not is_nil(a.closing_day) and not is_nil(a.due_day),
        order_by: a.name
      )
      |> Repo.all()

    recorded =
      from(s in Ownership.scope(Statement, user), select: {s.account_id, s.competencia})
      |> Repo.all()
      |> MapSet.new()

    Enum.flat_map(accounts, fn account ->
      account
      |> closed_competencias(today, cycles)
      |> Enum.reject(&MapSet.member?(recorded, {account.id, &1}))
      |> Enum.map(
        &%{
          account: account,
          competencia: &1,
          closed_on: closing_for_competencia(&1, account.closing_day, account.due_day)
        }
      )
    end)
  end

  # The `cycles` most recent competências whose closing date is strictly before
  # `today` (the bill is issued the day after closing), newest first.
  defp closed_competencias(%{closing_day: c, due_day: d}, today, cycles) do
    latest_closing =
      case clamp_day(today.year, today.month, c) do
        this -> if Date.compare(this, today) != :lt, do: previous_closing(this, c), else: this
      end

    newest = latest_closing |> due_from_closing(c, d) |> Date.beginning_of_month()

    Enum.map(0..(cycles - 1), &months_back(newest, &1))
  end

  defp months_back(%Date{} = month, 0), do: month

  defp months_back(%Date{year: y, month: m}, back) do
    {py, pm} = previous_month(y, m)
    months_back(Date.new!(py, pm, 1), back - 1)
  end

  defp previous_closing(%Date{year: y, month: m}, closing_day) do
    {py, pm} = previous_month(y, m)
    clamp_day(py, pm, closing_day)
  end

  # Inverse of `due_from_closing/3`: the closing that a competência came from.
  defp closing_for_competencia(%Date{} = competencia, closing_day, due_day) do
    if due_day > closing_day do
      clamp_day(competencia.year, competencia.month, closing_day)
    else
      previous_closing(competencia, closing_day)
    end
  end

  defp previous_month(year, 1), do: {year - 1, 12}
  defp previous_month(year, month), do: {year, month - 1}

  defp missing_months(entries) do
    entries
    |> Enum.reject(&is_nil(&1.statement.competencia))
    |> Enum.group_by(& &1.account)
    |> Enum.flat_map(fn {account, group} ->
      present = MapSet.new(group, & &1.statement.competencia)
      {first, last} = Enum.min_max_by(group, & &1.statement.competencia, Date)

      first.statement.competencia
      |> months_through(last.statement.competencia)
      |> Enum.reject(&MapSet.member?(present, &1))
      |> Enum.map(&%{account: account, competencia: &1})
    end)
    |> Enum.sort_by(&{&1.account.name, &1.competencia}, :asc)
  end

  defp months_through(from, to) do
    Stream.iterate(from, fn d -> d |> Date.end_of_month() |> Date.add(1) end)
    |> Enum.take_while(&(Date.compare(&1, to) != :gt))
  end

  @doc """
  Groups statement entries (as returned by `list_statements/0`) per credit-card
  account. Each group carries the most recent cycle as `:current` and the
  earlier competências as `:history`, both ordered most-recent first.
  """
  def group_by_card(entries) do
    entries
    |> Enum.group_by(& &1.account.id)
    |> Enum.map(fn {_id, group} -> build_card_group(group) end)
    |> Enum.sort_by(& &1.account.name)
  end

  defp build_card_group(group) do
    [current | history] = Enum.sort_by(group, &cycle_key/1, {:desc, Date})
    %{account: current.account, current: current, history: history}
  end

  defp cycle_key(%{statement: s}), do: s.competencia || s.due_date || ~D[0001-01-01]

  @doc """
  Month-commitment metrics over the given statement entries, ignoring absorbed
  statements so their amounts are never counted twice:

    * `:total_due` — sum of the closed statements due in `today`'s month.
    * `:awaiting_count` — how many statements are closed and awaiting payment.
    * `:next_due` — the closed statement due first on or after `today`.
  """
  def hub_metrics(entries, today \\ Date.utc_today()) do
    closed = Enum.filter(entries, &(&1.lifecycle == :closed))

    %{
      total_due: total_due_in_month(closed, today),
      awaiting_count: length(closed),
      next_due: next_due(closed, today)
    }
  end

  defp total_due_in_month(closed, today) do
    closed
    |> Enum.filter(&same_month?(&1.statement.due_date, today))
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.statement.total_a_pagar))
  end

  defp same_month?(nil, _today), do: false

  defp same_month?(%Date{} = date, today),
    do: date.year == today.year and date.month == today.month

  # Every statement falling due on the earliest upcoming date, not just one of
  # them: two cards routinely share a due day, and reporting a single card there
  # understates what leaves the account that morning.
  defp next_due(closed, today) do
    closed
    |> Enum.filter(&upcoming?(&1.statement.due_date, today))
    |> Enum.min_by(& &1.statement.due_date, Date, fn -> nil end)
    |> case do
      nil ->
        nil

      %{statement: %{due_date: earliest}} ->
        closed
        |> Enum.filter(&(&1.statement.due_date == earliest))
        |> Enum.sort_by(&(&1.account && &1.account.name))
        |> next_due_summary(earliest, today)
    end
  end

  defp upcoming?(nil, _today), do: false
  defp upcoming?(%Date{} = date, today), do: Date.compare(date, today) != :lt

  defp next_due_summary(entries, due_date, today) do
    %{
      due_date: due_date,
      days_remaining: Date.diff(due_date, today),
      amount: Enum.reduce(entries, Decimal.new("0"), &Decimal.add(&2, &1.amount)),
      statements:
        Enum.map(
          entries,
          &%{
            account_name: &1.account && &1.account.name,
            amount: &1.amount,
            statement_id: &1.statement.id
          }
        )
    }
  end

  @doc """
  Returns the statement (fatura) settled by the given bank transaction, or
  `nil` when that transaction does not pay any statement.

  Used by the transaction edit modal to warn that editing the payment would
  affect a reconciled statement.
  """
  def get_statement_paid_by(%User{}, nil), do: nil

  def get_statement_paid_by(%User{} = user, transaction_id) do
    from(s in Ownership.scope(Statement, user),
      where: s.payment_transaction_id == ^transaction_id,
      preload: [:account]
    )
    |> Repo.one()
  end

  def get_statement_detail(%User{} = user, id) do
    statement =
      case fetch_statement(user, id) do
        nil -> raise Ecto.NoResultsError, queryable: Statement
        found -> Repo.preload(found, [:account, :absorbed_by])
      end

    transactions = statement_transactions(user, id)
    line_total = Enum.reduce(transactions, Decimal.new(0), &Decimal.add(&2, &1.amount))

    payment =
      statement.payment_transaction_id &&
        Transaction
        |> Ownership.scope(user)
        |> Repo.get(statement.payment_transaction_id)
        |> Repo.preload(:account)

    %{
      statement: statement,
      account: statement.account,
      transactions: transactions,
      line_total: line_total,
      payment: payment,
      status: statement_status(statement, line_total),
      lifecycle: lifecycle_status(statement),
      amount: bill_amount(statement, line_total),
      absorbed_into: statement.absorbed_by && statement.absorbed_by.competencia,
      absorbed_by_id: statement.absorbed_by_statement_id,
      absorbed: absorbed_groups(user, id)
    }
  end

  @doc """
  The cycles folded into this statement, each with its own lines, oldest first.

  The absorbing bill is the one that gets paid, so its screen is where someone
  goes to see what they are paying for -- and until this it showed only its own
  lines, with the absorbed months' spend nowhere but on screens the hub marks
  "Incorporada". Keeping each cycle's lines under its own heading answers the
  question the flat list could not: which month a charge came from.
  """
  def absorbed_groups(%User{} = user, statement_id) do
    from(s in Ownership.scope(Statement, user),
      where: s.absorbed_by_statement_id == ^statement_id,
      order_by: [asc: s.competencia, asc: s.due_date]
    )
    |> Repo.all()
    |> Enum.map(fn absorbed ->
      transactions = statement_transactions(user, absorbed.id)
      line_total = Enum.reduce(transactions, Decimal.new(0), &Decimal.add(&2, &1.amount))

      %{
        statement: absorbed,
        transactions: transactions,
        line_total: line_total,
        amount: bill_amount(absorbed, line_total)
      }
    end)
  end

  # A statement's amount is in the bill convention -- positive when money is
  # owed, negative for a credit -- the way `total_a_pagar` is typed or imported.
  # Card lines run the other way (a purchase is negative), so without a total
  # the amount is their sum negated.
  defp bill_amount(%Statement{total_a_pagar: nil}, line_total), do: Decimal.negate(line_total)
  defp bill_amount(%Statement{total_a_pagar: total}, _line_total), do: total

  def link_payment(%User{} = user, %Statement{id: id}, payment_id) do
    with %Statement{} = statement <- fetch_statement(user, id),
         true <- all_transactions_owned?(user, [payment_id]) do
      now = DateTime.utc_now() |> DateTime.truncate(:second)

      Multi.new()
      |> Multi.update_all(
        :children,
        from(t in Ownership.scope(Transaction, user),
          where: t.import_batch_id in ^covered_statement_ids(user, statement)
        ),
        set: [parent_transaction_id: payment_id, updated_at: now]
      )
      |> categorize_payment(user, payment_id, now)
      |> Multi.update(
        :statement,
        Statement.changeset(statement, %{payment_transaction_id: payment_id})
      )
      |> Repo.transaction()
      |> case do
        {:ok, %{statement: s}} -> {:ok, s}
        {:error, _, reason, _} -> {:error, reason}
      end
    else
      _ -> {:error, :not_found}
    end
  end

  # Linking a transaction to a bill IS the statement that it is a card payment,
  # so it is filed as one. Candidates are no longer filtered by category, which
  # means the payment reaching this point is often categorized as something
  # else -- or as nothing.
  #
  # Only the parent `cartao-de-credito` is applied: picking a per-card child
  # would be guessing at which card, and the link already records that.
  # A payment already somewhere in the subtree is left alone, so a more
  # specific child the operator chose by hand is not overwritten.
  defp categorize_payment(multi, user, payment_id, now) do
    case CashLens.Categories.get_category_by_slug(user, "cartao-de-credito") do
      nil ->
        multi

      category ->
        keep = CashLens.Categories.get_category_ids_with_children(user, category.id)

        Multi.update_all(
          multi,
          :payment_category,
          from(t in Ownership.scope(Transaction, user),
            where: t.id == ^payment_id,
            where: is_nil(t.category_id) or t.category_id not in ^keep
          ),
          set: [category_id: category.id, updated_at: now]
        )
    end
  end

  def unlink_payment(%User{} = user, %Statement{id: id}) do
    case fetch_statement(user, id) do
      nil ->
        {:error, :not_found}

      statement ->
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        Multi.new()
        |> Multi.update_all(
          :children,
          from(t in Ownership.scope(Transaction, user),
            where: t.import_batch_id in ^covered_statement_ids(user, statement)
          ),
          set: [parent_transaction_id: nil, updated_at: now]
        )
        |> Multi.update(
          :statement,
          Statement.changeset(statement, %{payment_transaction_id: nil})
        )
        |> Repo.transaction()
        |> case do
          {:ok, %{statement: s}} -> {:ok, s}
          {:error, _, reason, _} -> {:error, reason}
        end
    end
  end

  @doc """
  Payment transactions that could settle a statement, ranked nearest-match
  first: smallest `| |amount| - total_a_pagar |`, tie-broken by the smallest
  distance between the transaction date and the due date. Candidates are the
  transactions categorized as `cartao-de-credito`, on an account other than the
  statement's, not already parented by another payment, and **not already
  reconciled against some other statement**.

  This is the full list behind "Vincular pagamento manualmente", so it is
  deliberately permissive: being ranked first here does not make a candidate
  good enough to be offered for one-click reconciliation. That judgement is
  `suggest_payment/1`'s.
  """
  # How far either side of the due date a transaction may sit and still be
  # listed. Generous on the early side, because a bill is often paid as soon as
  # it closes, which can be well over a month before it is due.
  @candidate_days_before 45
  @candidate_days_after 30

  # The list is sorted nearest-first, so a cap costs nothing in practice and
  # keeps a few hundred rows out of the DOM.
  @candidate_limit 50

  def payment_candidates(%User{} = user, %Statement{id: id} = statement) do
    if statement_owned?(user, id), do: ranked_candidates(user, statement), else: []
  end

  defp statement_owned?(user, id) do
    Repo.exists?(from(s in Ownership.scope(Statement, user), where: s.id == ^id))
  end

  defp ranked_candidates(user, statement) do
    reconciled =
      from(s in Ownership.scope(Statement, user),
        where: not is_nil(s.payment_transaction_id),
        select: s.payment_transaction_id
      )

    accounts = Ownership.scope(Account, user)

    from(t in Ownership.scope(Transaction, user),
      join: a in ^accounts,
      on: a.id == t.account_id,
      # Money settling a bill leaves a bank account, so: a debit, and never on
      # another card. Category is deliberately NOT consulted -- a payment that
      # was never categorized as a card payment is exactly the one the operator
      # needs to find here.
      where: t.amount < 0,
      where: not a.is_credit_card and not a.is_order_ledger,
      # A paired internal transfer is money moved between the operator's own
      # accounts, not a bill being settled. Without this, the transfer that
      # funds a payment ties with the payment itself -- same date, same amount
      # -- and can win the suggestion.
      where: is_nil(t.transfer_key),
      where: is_nil(t.parent_transaction_id),
      where: t.id not in subquery(reconciled),
      preload: [:account]
    )
    |> within_candidate_window(statement)
    |> Repo.all()
    |> Enum.sort_by(&candidate_rank(&1, statement))
    |> Enum.take(@candidate_limit)
  end

  @doc """
  Transactions filed under the `cartao-de-credito` subtree that no statement
  points at, newest first.

  "Claims" means either relationship a statement can have with a transaction:
  pointing at it as its payment (`payment_transaction_id`), or carrying it as
  one of its own cycle lines (`import_batch_id`). A credit inside a card —
  the "Pagamento da fatura de junho" line — is claimed by the second, and is
  not an orphan at all: it is the receipt for a bill, printed on the next one.

  Children of a reconciled payment (`parent_transaction_id`) are left out too,
  being already accounted for by their parent.

  What remains is the thing worth acting on: money that left an account as a
  card payment and that no bill in the system accounts for.
  """
  def unlinked_card_payments(%User{} = user) do
    case credit_card_category_ids(user) do
      [] ->
        []

      category_ids ->
        reconciled =
          from(s in Ownership.scope(Statement, user),
            where: not is_nil(s.payment_transaction_id),
            select: s.payment_transaction_id
          )

        from(t in Ownership.scope(Transaction, user),
          where: t.category_id in ^category_ids,
          where: is_nil(t.parent_transaction_id),
          where: is_nil(t.import_batch_id),
          where: t.id not in subquery(reconciled),
          order_by: [desc: t.date, desc: t.inserted_at],
          preload: [:account]
        )
        |> Repo.all()
    end
  end

  # The whole `cartao-de-credito` subtree, matching what
  # `CashLens.CreditCards.Matcher` does.
  defp credit_card_category_ids(user) do
    case CashLens.Categories.get_category_by_slug(user, "cartao-de-credito") do
      nil -> []
      category -> CashLens.Categories.get_category_ids_with_children(user, category.id)
    end
  end

  defp within_candidate_window(query, %Statement{due_date: nil}), do: query

  defp within_candidate_window(query, %Statement{due_date: due}) do
    query
    |> where([t], t.date >= ^Date.add(due, -@candidate_days_before))
    |> where([t], t.date <= ^Date.add(due, @candidate_days_after))
  end

  # A payment leaves the current account, so its amount is negative while
  # `total_a_pagar` is positive. Comparing them unsigned would make
  # `|amount - total|` equal `|amount| + total`, which — `total` being fixed for
  # a given statement — ranks by the SMALLEST payment rather than the closest
  # one: the exact payment of a R$ 11.938,58 bill would lose to any smaller
  # unrelated one. The magnitude is what has to be compared.
  defp candidate_rank(%Transaction{} = transaction, %Statement{} = statement) do
    {amount_distance(transaction, statement), date_distance(transaction, statement)}
  end

  defp amount_distance(%Transaction{} = transaction, %Statement{total_a_pagar: nil}),
    do: transaction.amount |> Decimal.abs() |> Decimal.to_float()

  defp amount_distance(%Transaction{} = transaction, %Statement{total_a_pagar: total}) do
    transaction.amount
    |> Decimal.abs()
    |> Decimal.sub(total)
    |> Decimal.abs()
    |> Decimal.to_float()
  end

  defp date_distance(%Transaction{}, %Statement{due_date: nil}), do: 0

  defp date_distance(%Transaction{} = transaction, %Statement{due_date: due}),
    do: abs(Date.diff(transaction.date, due))

  # An exact payment may sit this far either side of the due date.
  @exact_window_days 10

  # A late payment carries a fine, so it is larger than the bill and lands
  # after the due date. These two bound how late and how much larger.
  @late_window_days 30
  @late_overpay_ceiling Decimal.new("1.20")

  @doc """
  The payment to offer for one-click reconciliation, or `nil`.

  Two tiers, tried in order, because the suggestion is one click away from
  writing a reconciliation:

  1. **Exact** — the amount equals the statement's total and the payment is
     within #{@exact_window_days} days either side of the due date.
  2. **Late** — the payment lands *after* the due date, within
     #{@late_window_days} days of it, for *more* than the total but no more
     than 20% over. That is the shape of a bill paid late: fine and interest
     push the amount up, never down. A payment for less than the total is a
     partial payment, not a settlement, and is never suggested.

  Within each tier the nearest-amount candidate wins, since
  `payment_candidates/1` is already ranked.

  A statement with no total or no due date gets no suggestion at all, and
  anything outside both tiers stays reachable under "Vincular pagamento
  manualmente", which lists every candidate. Announcing a weak match under
  "Pagamento Detectado no Extrato Bancário!" is worse than announcing nothing.
  """
  def suggest_payment(%User{}, %Statement{total_a_pagar: nil}), do: nil
  def suggest_payment(%User{}, %Statement{due_date: nil}), do: nil

  def suggest_payment(%User{} = user, %Statement{} = statement) do
    candidates = payment_candidates(user, statement)

    Enum.find(candidates, &exact_match?(&1, statement)) ||
      Enum.find(candidates, &late_match?(&1, statement))
  end

  defp exact_match?(%Transaction{} = transaction, %Statement{} = statement) do
    Decimal.equal?(Decimal.abs(transaction.amount), statement.total_a_pagar) and
      date_distance(transaction, statement) <= @exact_window_days
  end

  defp late_match?(%Transaction{} = transaction, %Statement{} = statement) do
    days_late = Date.diff(transaction.date, statement.due_date)
    paid = Decimal.abs(transaction.amount)
    ceiling = Decimal.mult(statement.total_a_pagar, @late_overpay_ceiling)

    days_late > 0 and days_late <= @late_window_days and
      Decimal.gt?(paid, statement.total_a_pagar) and
      Decimal.compare(paid, ceiling) != :gt
  end

  @doc """
  Wipes a credit-card account's imported data ahead of a clean re-import:
  deletes its `credit_card_statements` and all its `transactions`. Returns
  `{deleted_statements, deleted_transactions}`.
  """
  def reset_account_statements(%User{} = user, account_id) do
    if account_owned?(user, account_id) do
      {stmts, _} =
        from(s in Ownership.scope(Statement, user), where: s.account_id == ^account_id)
        |> Repo.delete_all()

      {txns, _} =
        from(t in Ownership.scope(Transaction, user), where: t.account_id == ^account_id)
        |> Repo.delete_all()

      {stmts, txns}
    else
      {:error, :not_found}
    end
  end

  defp account_owned?(user, account_id) do
    case Ecto.UUID.cast(account_id) do
      {:ok, id} -> Repo.exists?(from(a in Ownership.scope(Account, user), where: a.id == ^id))
      :error -> false
    end
  end

  @doc """
  Marks `statement` as absorbed by `target`, by hand.

  `absorb_pending/1` only folds a cycle in when the arithmetic proves it — the
  boleto's total minus its own lines equals the sum of what is pending. A real
  statement often does not balance that cleanly: a rounding difference, a credit
  the parser read as a line, a cycle the card rolled over for its own reasons.
  Those are the ones that need saying so by hand.

  Refuses to absorb a statement into itself, across cards, into one that is
  itself absorbed — a chain would leave the first statement pointing at something
  that no longer stands on its own — or backwards in time: a cycle rolls its
  balance forward onto a later bill, never onto one that closed before it.
  """
  def absorb_into(%User{} = user, %Statement{id: id}, %Statement{id: target_id}) do
    with %Statement{} = statement <- fetch_statement(user, id),
         %Statement{} = target <- fetch_statement(user, target_id) do
      do_absorb_into(statement, target)
    else
      nil -> {:error, :not_found}
    end
  end

  defp do_absorb_into(%Statement{id: id}, %Statement{id: id}), do: {:error, :same_statement}

  defp do_absorb_into(%Statement{} = statement, %Statement{} = target) do
    cond do
      statement.account_id != target.account_id ->
        {:error, :different_account}

      not is_nil(target.absorbed_by_statement_id) ->
        {:error, :target_absorbed}

      earlier_or_same_cycle?(target, statement) ->
        {:error, :target_earlier}

      true ->
        statement
        |> Ecto.Changeset.change(%{absorbed_by_statement_id: target.id})
        |> Repo.update()
    end
  end

  @doc """
  Undoes an absorption, manual or automatic, putting the statement back on its
  own feet.
  """
  def release_absorption(%User{} = user, %Statement{id: id}) do
    case fetch_statement(user, id) do
      nil ->
        {:error, :not_found}

      statement ->
        statement
        |> Ecto.Changeset.change(%{absorbed_by_statement_id: nil})
        |> Repo.update()
    end
  end

  @doc """
  Statements of the same card that `statement` could be folded into: a later
  cycle on that account that is not itself absorbed, nearest competência first.

  Only later ones, because absorption is a rollover: the balance a cycle did
  not settle shows up on the next bill. Offering an earlier cycle invited
  recording it the wrong way round, which then reads as a bill that was paid
  before it existed.
  """
  def absorption_targets(%User{} = user, %Statement{} = statement) do
    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^statement.account_id,
      where: s.id != ^statement.id,
      where: is_nil(s.absorbed_by_statement_id),
      order_by: [asc: s.competencia, asc: s.due_date]
    )
    |> Repo.all()
    |> Enum.reject(&earlier_or_same_cycle?(&1, statement))
  end

  # Which cycle comes first, by competência, falling back to the due date when
  # a statement has no competência of its own.
  defp earlier_or_same_cycle?(target, statement) do
    case {statement_cycle(target), statement_cycle(statement)} do
      {nil, _} -> false
      {_, nil} -> false
      {a, b} -> Date.compare(a, b) != :gt
    end
  end

  defp statement_cycle(%Statement{competencia: nil, due_date: due}), do: due
  defp statement_cycle(%Statement{competencia: competencia}), do: competencia

  @doc """
  Absorbs a boleto's eligible earlier pending statements when the accounts
  reconcile exactly: `boleto.total_a_pagar - |sum(boleto items)| == Σ
  eligible_pending.total_a_pagar`. Stamps each absorbed statement with
  `absorbed_by_statement_id = boleto.id` and returns them. Returns [] for
  non-boletos, boletos without a total, or when the sum does not match.
  """
  def absorb_pending(%User{}, %Statement{due_date: nil}), do: []
  def absorb_pending(%User{}, %Statement{total_a_pagar: nil}), do: []

  def absorb_pending(%User{} = user, %Statement{} = boleto) do
    pending = eligible_pending(user, boleto)

    if pending == [] do
      []
    else
      line_total = user |> statement_transactions(boleto.id) |> sum_amounts()
      rolled = Decimal.sub(boleto.total_a_pagar, Decimal.abs(line_total))

      sum_pending =
        Enum.reduce(pending, Decimal.new(0), &Decimal.add(&2, &1.total_a_pagar || Decimal.new(0)))

      if Decimal.equal?(rolled, sum_pending) do
        now = DateTime.utc_now() |> DateTime.truncate(:second)
        ids = Enum.map(pending, & &1.id)

        from(s in Ownership.scope(Statement, user), where: s.id in ^ids)
        |> Repo.update_all(set: [absorbed_by_statement_id: boleto.id, updated_at: now])

        pending
      else
        []
      end
    end
  end

  defp eligible_pending(user, %Statement{} = boleto) do
    from(s in Ownership.scope(Statement, user),
      where: s.account_id == ^boleto.account_id,
      where: is_nil(s.due_date),
      where: is_nil(s.absorbed_by_statement_id),
      where: not is_nil(s.competencia),
      where: s.competencia < ^boleto.competencia
    )
    |> Repo.all()
  end

  defp sum_amounts(transactions) do
    Enum.reduce(transactions, Decimal.new(0), &Decimal.add(&2, &1.amount))
  end

  # Statement ids whose transactions a boleto's payment covers: the boleto
  # itself plus every statement absorbed into it.
  defp covered_statement_ids(user, %Statement{} = boleto) do
    absorbed =
      from(s in Ownership.scope(Statement, user),
        where: s.absorbed_by_statement_id == ^boleto.id,
        select: s.id
      )
      |> Repo.all()

    [boleto.id | absorbed]
  end

  @doc """
  Applies `absorb_pending/1` to every existing boleto in chronological order,
  propagating an already-linked payment to newly-absorbed transactions.
  Returns the number of statements newly absorbed. Idempotent.
  """
  def reconcile_pending(%User{} = user) do
    boletos =
      from(s in Ownership.scope(Statement, user),
        where: not is_nil(s.due_date),
        order_by: [asc: s.competencia, asc: s.inserted_at]
      )
      |> Repo.all()

    Enum.reduce(boletos, 0, fn boleto, count ->
      case absorb_pending(user, boleto) do
        [] ->
          count

        absorbed ->
          relink_payment(user, boleto)
          count + length(absorbed)
      end
    end)
  end

  defp relink_payment(_user, %{payment_transaction_id: nil}), do: :ok

  defp relink_payment(user, boleto), do: link_payment(user, boleto, boleto.payment_transaction_id)

  @doc """
  Best-effort billing-cycle estimate from the account's imported boletos:
  `due_day` = most common Vencimento day, `closing_day` = 7 days earlier
  (wrapped into 1..31). Nils when there are no boletos. The user confirms.
  """
  def estimate_cycle(account) do
    days =
      from(s in Ownership.scope(Statement, %User{id: account.user_id}),
        where: s.account_id == ^account.id and not is_nil(s.due_date),
        select: s.due_date
      )
      |> Repo.all()
      |> Enum.map(& &1.day)

    case days do
      [] ->
        %{closing_day: nil, due_day: nil}

      days ->
        due_day = mode(days)
        closing = due_day - @closing_offset
        closing_day = if closing < 1, do: closing + 30, else: closing
        %{closing_day: closing_day, due_day: due_day}
    end
  end

  @doc """
  Recomputes competência for statements on credit-card accounts that have a
  cycle, via `competencia_for/3`. Updates only when it changes; returns the
  count updated. Idempotent. Boletos (with due_date) resolve to their due month
  either way.
  """
  def recompute_competencia(%User{} = user) do
    accounts =
      from(a in Ownership.scope(Account, user),
        where: a.is_credit_card == true and not is_nil(a.closing_day) and not is_nil(a.due_day)
      )
      |> Repo.all()

    Enum.reduce(accounts, 0, fn account, count ->
      statements =
        from(s in Ownership.scope(Statement, user), where: s.account_id == ^account.id)
        |> Repo.all()

      Enum.reduce(statements, count, &recompute_statement_competencia(user, &1, &2, account))
    end)
  end

  defp recompute_statement_competencia(user, s, acc, account) do
    meta = %{
      due_date: s.due_date,
      competencia: s.due_date && Date.beginning_of_month(s.due_date)
    }

    new_comp = competencia_for(account, meta, statement_transactions(user, s.id))

    if new_comp && new_comp != s.competencia do
      {:ok, _} = update_statement_competencia(s, new_comp)
      acc + 1
    else
      acc
    end
  end

  defp update_statement_competencia(%Statement{} = s, competencia) do
    s |> Statement.changeset(%{competencia: competencia}) |> Repo.update()
  end

  defp mode(list) do
    list
    |> Enum.frequencies()
    |> Enum.max_by(fn {_value, count} -> count end)
    |> elem(0)
  end
end
