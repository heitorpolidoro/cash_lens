defmodule CashLens.Accounts do
  @moduledoc """
  The Accounts context.
  """

  import Ecto.Query, warn: false
  alias CashLens.Accounting
  alias CashLens.Ownership
  alias CashLens.Repo

  alias CashLens.Accounts.Account
  alias CashLens.ExchangeRates
  alias CashLens.Users.User
  alias CashLens.Workers.RefreshExchangeRatesWorker

  @doc """
  Returns the list of the user's accounts.

  Pass `include_closed: false` to leave closed (archived) accounts out.
  """
  def list_accounts(%User{} = user, opts \\ []) do
    Account
    |> Ownership.scope(user)
    |> in_display_order()
    |> filter_closed(opts)
    |> Repo.all()
  end

  @doc """
  Returns the bank accounts and digital wallets (`is_credit_card: false` and
  `is_order_ledger: false`), in the order the user arranged.

  Pass `include_closed: false` to leave closed (archived) accounts out.
  """
  def list_bank_accounts(%User{} = user, opts \\ []) do
    from(a in Account, where: a.is_credit_card == false and a.is_order_ledger == false)
    |> Ownership.scope(user)
    |> in_display_order()
    |> filter_closed(opts)
    |> Repo.all()
  end

  @doc """
  Returns the credit-card accounts (`is_credit_card: true`), in the order the
  user arranged.

  Pass `include_closed: false` to leave closed (archived) accounts out.
  """
  def list_credit_cards(%User{} = user, opts \\ []) do
    from(a in Account, where: a.is_credit_card == true)
    |> Ownership.scope(user)
    |> in_display_order()
    |> filter_closed(opts)
    |> Repo.all()
  end

  # The order the user arranged, then everything never placed, by name. Name
  # last so a new account lands somewhere predictable instead of wherever
  # Postgres felt like putting it -- which is what every list did before there
  # was a position at all.
  defp in_display_order(query) do
    order_by(query, [a], asc_nulls_last: a.position, asc: a.name)
  end

  @doc """
  Writes the given ids' order, as positions 0..n.

  Takes the whole list rather than "move this one up" so the caller's screen is
  the source of truth: the rows it is looking at, in the order it wants them.
  A per-account swap would have to guess what sits beside an account that was
  never placed, and two accounts could hold the same position forever.

  Accounts not named here keep whatever position they had, and ids that are not
  the user's accounts are skipped.
  """
  def reorder_accounts(%User{} = user, ids) when is_list(ids) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    Repo.transaction(fn ->
      ids
      |> Enum.with_index()
      |> Enum.each(fn {id, position} ->
        from(a in Account, where: a.id == ^id)
        |> Ownership.scope(user)
        |> Repo.update_all(set: [position: position, updated_at: now])
      end)
    end)

    :ok
  end

  @doc """
  The same list with one account moved one place towards `:up` or `:down`.

  Pure: it answers "what would the new order be", and `reorder_accounts/2`
  writes it. At either end the list comes back unchanged, so a button at the
  top of the list is a no-op rather than an error.
  """
  def move(accounts, account_id, direction) when direction in [:up, :down] do
    case Enum.find_index(accounts, &(&1.id == account_id)) do
      nil -> accounts
      index -> swap(accounts, index, target_index(index, direction, length(accounts)))
    end
  end

  defp target_index(index, :up, _length), do: index - 1
  defp target_index(index, :down, _length), do: index + 1

  defp swap(accounts, _index, target) when target < 0, do: accounts

  defp swap(accounts, index, target) do
    if target >= length(accounts) do
      accounts
    else
      moved = Enum.at(accounts, index)
      displaced = Enum.at(accounts, target)

      accounts
      |> List.replace_at(index, displaced)
      |> List.replace_at(target, moved)
    end
  end

  defp filter_closed(query, opts) do
    if Keyword.get(opts, :include_closed, true) do
      query
    else
      where(query, [a], a.is_closed == false)
    end
  end

  @doc """
  Returns the list of active (non-closed) accounts.
  """
  def list_active_accounts(%User{} = user) do
    Account
    |> Ownership.scope(user)
    |> where([a], a.is_closed == false)
    |> Repo.all()
  end

  @doc """
  Calculates the total balance across all accounts, in BRL: each account's
  balance is converted at the latest stored rate of its currency, and a
  currency without a rate is left out (`CashLens.ExchangeRates`).
  """
  def get_total_balance(%User{} = user) do
    sums =
      Account
      |> Ownership.scope(user)
      |> group_by([a], a.currency)
      |> select([a], {sum(a.balance), a.currency})
      |> Repo.all()

    ExchangeRates.sum_in_brl(sums, ExchangeRates.rates_for(user, Enum.map(sums, &elem(&1, 1))))
  end

  @doc """
  The distinct non-BRL currencies of the user's accounts, closed ones included,
  sorted.
  """
  def foreign_currencies(%User{} = user) do
    Account
    |> Ownership.scope(user)
    |> where([a], a.currency != "BRL")
    |> distinct(true)
    |> select([a], a.currency)
    |> order_by([a], a.currency)
    |> Repo.all()
  end

  @doc """
  Gets a single account.

  Raises `Ecto.NoResultsError` if the Account does not exist.

  ## Examples

      iex> get_account!(user, 123)
      %Account{}

      iex> get_account!(user, 456)
      ** (Ecto.NoResultsError)

  """
  def get_account!(%User{} = user, id) do
    Account |> Ownership.scope(user) |> Repo.get!(id)
  end

  @doc """
  Gets an account by its exact name.
  """
  def get_account_by_name(%User{} = user, name) do
    Account |> Ownership.scope(user) |> Repo.get_by(name: name)
  end

  @doc """
  Finds accounts matching a bank and name pair, case-insensitively.
  Returns a list so callers can distinguish 0, 1, or ambiguous (2+) matches.
  """
  def find_accounts_by_bank_and_name(%User{} = user, bank, name) do
    b = bank |> String.trim() |> String.downcase()
    n = name |> String.trim() |> String.downcase()

    from(a in Account,
      where: fragment("lower(?)", a.bank) == ^b and fragment("lower(?)", a.name) == ^n
    )
    |> Ownership.scope(user)
    |> Repo.all()
  end

  @doc """
  Fetches multiple accounts by name in a single query. Returns a map of name => account.
  """
  def get_accounts_by_names(%User{} = user, names) do
    from(a in Account, where: a.name in ^names)
    |> Ownership.scope(user)
    |> Repo.all()
    |> Map.new(fn a -> {a.name, a} end)
  end

  @doc """
  Creates an account owned by `user`; a `user_id` in `attrs` is ignored.

  ## Examples

      iex> create_account(user, %{field: value})
      {:ok, %Account{}}

      iex> create_account(user, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_account(%User{} = user, attrs) do
    %Account{user_id: user.id}
    |> Account.changeset(attrs)
    |> Repo.insert()
    |> refresh_rates_if_foreign()
  end

  # An account saved in a currency other than BRL needs that currency's rate
  # before any total can count it, so a refresh is queued right away.
  defp refresh_rates_if_foreign({:ok, %Account{currency: currency}} = result)
       when currency != "BRL" do
    RefreshExchangeRatesWorker.enqueue()
    result
  end

  defp refresh_rates_if_foreign(result), do: result

  @doc """
  Updates one of the user's accounts; `{:error, :not_found}` for anyone else's.

  ## Examples

      iex> update_account(user, account, %{field: new_value})
      {:ok, %Account{}}

      iex> update_account(user, account, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_account(%User{} = user, %Account{id: id}, attrs) do
    case fetch_owned(user, id) do
      nil ->
        {:error, :not_found}

      account ->
        account
        |> Account.changeset(attrs)
        |> validate_zero_balance_on_close(user, account)
        |> Repo.update()
        |> refresh_rates_if_foreign()
    end
  end

  @close_nonzero_message "não é possível encerrar uma conta com saldo diferente de zero"

  # Closing a non-zero account makes totals diverge (CL-119): only the move to
  # closed is checked, so reopening and editing a closed account stay free.
  defp validate_zero_balance_on_close(changeset, user, %Account{is_closed: false} = account) do
    if Ecto.Changeset.get_change(changeset, :is_closed) == true and
         not Decimal.equal?(closing_balance(changeset, user, account), Decimal.new(0)) do
      Ecto.Changeset.add_error(changeset, :is_closed, @close_nonzero_message)
    else
      changeset
    end
  end

  defp validate_zero_balance_on_close(changeset, _user, _account), do: changeset

  # The account's current balance: the latest `Balance` row's `final_balance`,
  # or the initial balance when no row exists yet.
  defp current_balance(user, account) do
    case Accounting.get_latest_balance_for_account(user, account.id) do
      %{final_balance: final_balance} when not is_nil(final_balance) -> final_balance
      _ -> account.balance || Decimal.new("0")
    end
  end

  # The current balance after this update: an initial balance changed in the
  # same call shifts every chained balance by the same amount.
  defp closing_balance(changeset, user, account) do
    original_initial = account.balance || Decimal.new(0)
    new_initial = Ecto.Changeset.get_field(changeset, :balance) || original_initial

    user
    |> current_balance(account)
    |> Decimal.add(Decimal.sub(new_initial, original_initial))
  end

  defp fetch_owned(user, id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Account |> Ownership.scope(user) |> Repo.get(uuid)
      :error -> nil
    end
  end

  @doc """
  Returns `%{account: %Account{}, balance: Decimal.t()}` entries for the subset
  of `account_ids` belonging to `user` that are closed (`is_closed: true`),
  non-order-ledger (`is_order_ledger: false`), and currently hold a non-zero
  balance.

  Reads each account's latest monthly balance (`final_balance`), falling back
  to `account.balance || 0` when no balance row exists.
  """
  def closed_with_nonzero_balance(%User{} = user, account_ids) when is_list(account_ids) do
    case valid_account_ids(account_ids) do
      [] ->
        []

      ids ->
        from(a in Account,
          where: a.id in ^ids and a.is_closed == true and a.is_order_ledger == false
        )
        |> Ownership.scope(user)
        |> in_display_order()
        |> Repo.all()
        |> Enum.flat_map(&nonzero_balance_entry(user, &1))
    end
  end

  defp valid_account_ids(account_ids) do
    account_ids
    |> Enum.flat_map(fn id ->
      case Ecto.UUID.cast(id) do
        {:ok, uuid} -> [uuid]
        :error -> []
      end
    end)
    |> Enum.uniq()
  end

  defp nonzero_balance_entry(user, account) do
    balance = current_balance(user, account)

    if Decimal.equal?(balance, Decimal.new("0")) do
      []
    else
      [%{account: account, balance: balance}]
    end
  end

  @doc """
  Reactivates a closed account owned by `user` (`is_closed: false`) and rebuilds
  its monthly balance chain through the current month.

  Returns `{:ok, updated_account}`, `{:error, :not_found}`, or `{:error, changeset}`.
  """
  def reactivate_account(%User{} = user, account_id) do
    case fetch_owned(user, account_id) do
      nil ->
        {:error, :not_found}

      account ->
        with {:ok, updated} <- update_account(user, account, %{is_closed: false}) do
          Accounting.rebuild_account_balances(user, updated.id)
          {:ok, updated}
        end
    end
  end

  @doc """
  Deletes one of the user's accounts; `{:error, :not_found}` for anyone else's.

  ## Examples

      iex> delete_account(user, account)
      {:ok, %Account{}}

      iex> delete_account(user, account)
      {:error, %Ecto.Changeset{}}

  """
  def delete_account(%User{} = user, %Account{id: id}) do
    case fetch_owned(user, id) do
      nil -> {:error, :not_found}
      account -> do_delete_account(user, account)
    end
  end

  defp do_delete_account(user, account) do
    Repo.transaction(fn ->
      CashLens.Accounting.Balance
      |> Ownership.scope(user)
      |> where([b], b.account_id == ^account.id)
      |> Repo.delete_all()

      CashLens.Transactions.Transaction
      |> Ownership.scope(user)
      |> where([t], t.account_id == ^account.id)
      |> Repo.delete_all()

      case Repo.delete(account) do
        {:ok, deleted} -> deleted
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking account changes.

  ## Examples

      iex> change_account(account)
      %Ecto.Changeset{data: %Account{}}

  """
  def change_account(%Account{} = account, attrs \\ %{}) do
    Account.changeset(account, attrs)
  end

  @doc """
  The accounts `account` may be linked to: the user's own non-card accounts that
  are not themselves linked, other than `account`. A main account that already
  has members cannot be linked, so it has no candidates.
  """
  def link_candidates(%User{} = user, %Account{} = account) do
    if account.is_credit_card or account.is_order_ledger or
         Account.has_members?(account.id, user.id) do
      []
    else
      from(a in Account,
        where:
          a.is_credit_card == false and a.is_order_ledger == false and
            is_nil(a.linked_to_account_id) and
            a.id != ^(account.id || Ecto.UUID.generate())
      )
      |> Ownership.scope(user)
      |> in_display_order()
      |> Repo.all()
    end
  end

  @doc """
  Arranges `items` (anything carrying an account) into display entries, keeping
  the order of the first appearance of each entry.

  Returns `{:single, item}` or `{:group, %{name: name, main: item, members:
  items}}`. A group needs the main account and at least one linked account among
  `items` (and, when `period_fun` is given, in the same period); otherwise the
  items stay singles. The name is the main account's `group_name` when filled,
  else the main account's name; the main comes first among the members.
  """
  def group_rows(items, account_fun, period_fun \\ fn _ -> nil end) do
    key = fn item ->
      account = account_fun.(item)
      {account && (account.linked_to_account_id || account.id), period_fun.(item)}
    end

    buckets = Enum.group_by(items, key)

    {entries, _seen} =
      Enum.reduce(items, {[], MapSet.new()}, fn item, {acc, seen} ->
        k = key.(item)
        add_entry(group_for(Map.fetch!(buckets, k), k, account_fun), item, k, {acc, seen})
      end)

    Enum.reverse(entries)
  end

  defp add_entry(nil, item, _key, {acc, seen}), do: {[{:single, item} | acc], seen}

  defp add_entry(group, _item, key, {acc, seen}) do
    if MapSet.member?(seen, key),
      do: {acc, seen},
      else: {[{:group, group} | acc], MapSet.put(seen, key)}
  end

  defp group_for([_, _ | _] = bucket, {main_id, _}, account_fun) when not is_nil(main_id) do
    case Enum.find(bucket, &(account_id(account_fun.(&1)) == main_id)) do
      nil ->
        nil

      main ->
        %{
          name: group_name(account_fun.(main)),
          main: main,
          members: [main | List.delete(bucket, main)]
        }
    end
  end

  defp group_for(_bucket, _key, _account_fun), do: nil

  defp account_id(nil), do: nil
  defp account_id(account), do: account.id

  defp group_name(%Account{group_name: name, name: fallback}) do
    if is_binary(name) and String.trim(name) != "", do: String.trim(name), else: fallback
  end
end
