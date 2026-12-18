defmodule CashLensWeb.TransactionLive.Index do
  use CashLensWeb, :live_view
  use CashLensWeb.RlsScopedLive

  alias CashLens.Accounts
  alias CashLens.Categories
  alias CashLens.Categories.Category
  alias CashLens.ExchangeRates
  alias CashLens.MercadoLivre
  alias CashLens.Transactions
  alias CashLens.Transactions.CategorySuggester
  alias CashLens.Transactions.Transaction
  alias CashLensWeb.ReactivateAccountModal
  alias CashLensWeb.TransactionLive.Filters

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Categories.subscribe(socket.assigns.current_user)
    accounts = Accounts.list_accounts(socket.assigns.current_user)

    {:ok,
     socket
     |> assign(:page_title, "Transações")
     |> assign(:show_quick_category_modal, false)
     |> assign(:show_reimbursement_modal, false)
     |> assign(:show_refund_order_modal, false)
     |> assign(:refund_order_credit, nil)
     |> assign(:show_transfer_modal, false)
     |> assign(:show_quick_transfer_modal, false)
     |> assign(:show_notes_modal, false)
     |> assign(:transfer_pair_view, nil)
     |> assign(:editing_transaction, nil)
     |> assign(:transfer_origin, nil)
     |> assign(:pending_transfers, [])
     |> assign(:quick_transfer_form, to_form(%{}))
     |> assign(:reimbursement_credit, nil)
     |> assign(:reimbursement_search, "")
     |> assign(:pending_reimbursements, [])
     |> assign(:bulk_confirmation, nil)
     |> assign(:bulk_selected_ids, MapSet.new())
     |> assign(:bulk_create_rule, false)
     |> assign(:bulk_rule_keyword, "")
     |> assign(:bulk_rule_conflicts, [])
     |> assign(:pending_transaction_id, nil)
     |> assign(
       :category_form,
       to_form(
         Categories.change_category(%Category{
           default_reimbursable: false,
           user_id: socket.assigns.current_user.id
         })
       )
     )
     |> assign(:quick_category_parent, nil)
     |> assign(:auto_categorizing, false)
     |> assign(:filtered_count, nil)
     |> assign(:filters_active?, false)
     |> assign(:summary, Transactions.empty_filtered_summary())
     |> assign(:transfer_pairs, %{})
     |> assign(:reimbursement_pairs, %{})
     |> assign(:reimbursement_pair_view, nil)
     |> assign(:confirm_modal, nil)
     |> assign(:reactivate_accounts, [])
     |> assign(:accounts, accounts)
     |> assign_currencies(accounts)
     |> assign(:categories, Categories.list_categories(socket.assigns.current_user))
     |> assign(:filters, Filters.defaults())
     |> assign(:page, 1)
     |> assign(:end_of_list?, false)
     |> assign(:stream_loaded?, false)
     |> assign(:form_action, nil)
     |> assign(:form_transaction, nil)
     |> assign(:show_transaction, nil)
     |> assign(:show_paying_line?, false)
     |> assign(:return_to, nil)
     |> assign(:url_query, [])
     |> assign(
       :pending_count,
       Transactions.count_pending_transactions(socket.assigns.current_user)
     )
     |> assign(:statement_health, Transactions.statement_health(socket.assigns.current_user))
     |> assign(
       :installment_groups,
       CashLens.Installments.list_installment_groups(socket.assigns.current_user)
     )
     |> assign(:installment_suggestions, %{})
     |> assign_transfer_category_id()}
  end

  # Each account's currency, so a row is formatted in its own currency without
  # needing its account preloaded, and the stored rates with their quote dates
  # for the detail modal's BRL equivalent (CL-113). No rate query when every
  # account is in BRL.
  defp assign_currencies(socket, accounts) do
    socket
    |> assign(:account_currencies, Map.new(accounts, &{&1.id, &1.currency}))
    |> assign(
      :rate_details,
      ExchangeRates.rate_details_for(
        socket.assigns.current_user,
        Enum.map(accounts, & &1.currency)
      )
    )
  end

  @doc "The currency `transaction` is in: its account's, BRL when unknown."
  def transaction_currency(account_currencies, %{account_id: account_id}),
    do: Map.get(account_currencies, account_id) || "BRL"

  def transaction_currency(_account_currencies, _transaction), do: "BRL"

  @impl true
  def handle_params(params, _url, socket) do
    {return_to, params} = Map.pop(params, "return_to")
    # `:id` addresses the overlaid show/edit modal — it is never a filter.
    {id, params} = Map.pop(params, "id")
    # Which account the new-transaction form should open on. A param of its own
    # rather than the `account_id` filter, so arriving from a statement does not
    # silently leave the list behind the modal filtered to that card.
    {for_account, filters_param} = Map.pop(params, "for_account")

    previous_filters = socket.assigns.filters
    # The URL alone holds the filters (every filter event patches it), so none
    # is carried over from before, and only whitelisted, valid values get in.
    filters = Filters.from_params(filters_param)

    socket =
      socket
      |> assign(:filters, filters)
      |> assign(:return_to, return_to)
      |> assign(:url_query, url_query(filters, return_to))
      |> maybe_refresh_stream(filters, previous_filters)
      |> apply_action(socket.assigns.live_action, id, for_account)

    {:noreply, socket}
  end

  # Opening or closing a modal is a `live_patch`, and `handle_params` runs for
  # it exactly like it does for a filter deep link. Rebuilding the stream here
  # unconditionally would drop every page the user scrolled in and snap the
  # statement back to the top, so page 1 is only re-fetched on the first
  # `handle_params` after mount or when the URL actually changed the filters.
  defp maybe_refresh_stream(socket, filters, previous_filters) do
    if socket.assigns.stream_loaded? and filters == previous_filters do
      socket
    else
      socket
      |> refresh_transactions_page1(filters)
      |> assign(:stream_loaded?, true)
    end
  end

  # Where every filter event ends: the new filters go to the URL of whatever
  # is open (the list or one of its modals), replacing the history entry rather
  # than adding one per change, and `handle_params` reads them back from there.
  defp patch_filters(socket, filters) do
    query = url_query(filters, socket.assigns.return_to)
    {:noreply, push_patch(socket, to: current_path(socket.assigns, query), replace: true)}
  end

  defp current_path(%{live_action: :new}, query), do: ~p"/transactions/new?#{query}"

  defp current_path(%{live_action: :show, show_transaction: %Transaction{} = tx}, query),
    do: ~p"/transactions/#{tx}?#{query}"

  defp current_path(%{live_action: :edit, form_transaction: %Transaction{} = tx}, query),
    do: ~p"/transactions/#{tx}/edit?#{query}"

  defp current_path(_assigns, query), do: ~p"/transactions?#{query}"

  # The list behind the modals, where closing or saving one goes back to.
  defp list_path(socket), do: ~p"/transactions?#{socket.assigns.url_query}"

  # The query every link of the screen carries, so opening or closing a modal
  # keeps the list as it is: the filters and `return_to`, when there is one,
  # in alphabetical key order.
  defp url_query(filters, return_to) when is_binary(return_to) and return_to != "",
    do: Enum.sort([{"return_to", return_to} | Filters.to_query(filters)])

  defp url_query(filters, _return_to), do: Filters.to_query(filters)

  defp apply_action(socket, :new, _id, for_account) do
    socket
    |> assign(:page_title, "Nova Transação")
    |> assign(:form_action, :new)
    # An id from the URL only ever chooses an option in the account select, which
    # no longer exists for one that is not an account -- so an unknown or
    # malformed id lands on the old behaviour of opening with none chosen, and
    # never on the insert, which takes the account from what was submitted.
    |> assign(:form_transaction, %Transaction{
      user_id: socket.assigns.current_user.id,
      date: Date.utc_today(),
      account_id: for_account
    })
    |> assign(:show_transaction, nil)
  end

  defp apply_action(socket, :edit, id, _for_account) do
    case Transactions.get_transaction(socket.assigns.current_user, id) do
      nil ->
        transaction_not_found(socket)

      transaction ->
        socket
        |> assign(:page_title, "Editar Transação")
        |> assign(:form_action, :edit)
        |> assign(:form_transaction, transaction)
        |> assign(
          :accounts,
          with_account(socket.assigns.current_user, socket.assigns.accounts, transaction)
        )
        |> assign(:show_transaction, nil)
    end
  end

  defp apply_action(socket, :show, id, _for_account) do
    case Transactions.get_transaction(socket.assigns.current_user, id) do
      nil ->
        transaction_not_found(socket)

      transaction ->
        socket
        |> assign(:page_title, "Detalhes da Transação")
        |> assign(:form_action, nil)
        |> assign(:form_transaction, nil)
        |> assign(:show_transaction, transaction)
        |> assign(
          :show_paying_line?,
          MercadoLivre.paying_line?(socket.assigns.current_user, transaction)
        )
    end
  end

  defp apply_action(socket, _index, _id, _for_account) do
    socket
    |> assign(:page_title, "Transações")
    |> assign(:form_action, nil)
    |> assign(:form_transaction, nil)
    |> assign(:show_transaction, nil)
  end

  # A transaction that does not exist, or is somebody else's, is the same thing
  # to the caller: back to the list, without rendering anything about it.
  defp transaction_not_found(socket) do
    socket
    |> put_flash(:error, "Transação não encontrada.")
    |> push_navigate(to: ~p"/transactions")
  end

  # Resolves a transaction id from an event to the user's own transaction; an id
  # that is not theirs (forged or stale) is an error flash and nothing else.
  defp with_own_transaction(socket, id, fun) do
    case Transactions.get_transaction(socket.assigns.current_user, id) do
      nil -> {:noreply, put_flash(socket, :error, "Transação não encontrada.")}
      tx -> fun.(tx)
    end
  end

  # A transaction may sit on a closed account that the select no longer lists;
  # without this the edit modal would silently re-point it somewhere else.
  defp with_account(_user, accounts, %{account_id: nil}), do: accounts

  defp with_account(user, accounts, transaction) do
    if Enum.any?(accounts, &(&1.id == transaction.account_id)) do
      accounts
    else
      [Accounts.get_account!(user, transaction.account_id) | accounts]
    end
  end

  defp assign_transfer_category_id(socket) do
    id =
      case Categories.get_category_by_slug(socket.assigns.current_user, "transfer") do
        nil -> nil
        cat -> cat.id
      end

    assign(socket, :transfer_category_id, id)
  end

  @impl true
  def handle_event("unmark_reimbursable", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with_own_transaction(socket, id, fn tx ->
      # If it has a link key, we must clear it from both transactions in the pair
      if tx.reimbursement_link_key do
        unlink_reimbursement_pair(user, tx.reimbursement_link_key)

        {:noreply,
         socket
         |> put_flash(:success, "Vínculo de reembolso removido.")
         |> refresh_transactions_page1(socket.assigns.filters)}
      else
        {:ok, updated} = clear_reimbursement(user, tx)

        {:noreply, stream_update_transaction(socket, updated)}
      end
    end)
  end

  @impl true
  def handle_event("load_installment_suggestion", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn tx ->
      tx = annotate_one(socket, tx)

      {suggestion, memo} =
        resolve_installment_suggestion(
          socket.assigns.current_user,
          socket.assigns.installment_suggestions,
          id,
          tx
        )

      {:noreply,
       socket
       |> assign(:installment_suggestions, memo)
       |> stream_insert(:transactions, %{tx | installment_suggestion: suggestion})}
    end)
  end

  @impl true
  def handle_event("link_installment", %{"id" => id, "group_id" => group_id}, socket) do
    with_own_transaction(socket, id, fn tx ->
      socket = forget_installment_suggestion(socket, id)
      user = socket.assigns.current_user

      # A group id that is not the user's own (forged event) links nothing.
      group =
        try do
          CashLens.Installments.get_group_with_progress(user, group_id)
        rescue
          Ecto.NoResultsError -> nil
        end

      result =
        if group do
          Transactions.update_transaction(user, tx, %{
            installment_group_id: group_id,
            installment_number: group.paid_count + 1
          })
        else
          {:error, :not_found}
        end

      case result do
        {:ok, updated_tx} ->
          # Reload so the installment_group association is preloaded for rendering.
          {:noreply,
           socket
           |> put_flash(:success, "Vinculado a #{group.description_pattern}!")
           |> stream_insert(
             :transactions,
             annotate_one(
               socket,
               Transactions.get_transaction!(socket.assigns.current_user, updated_tx.id)
             )
           )}

        {:error, _} ->
          {:noreply, put_flash(socket, :error, "Falha ao vincular.")}
      end
    end)
  end

  @impl true
  def handle_event("unlink_installment", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn tx ->
      socket = forget_installment_suggestion(socket, id)

      {:ok, updated_tx} =
        Transactions.update_transaction(socket.assigns.current_user, tx, %{
          installment_group_id: nil,
          installment_number: nil
        })

      {:noreply, stream_update_transaction(socket, updated_tx)}
    end)
  end

  @impl true
  def handle_event("mark_reimbursable", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn tx ->
      {:ok, updated} =
        Transactions.update_transaction(socket.assigns.current_user, tx, %{
          reimbursement_status: "pending"
        })

      {:noreply, stream_update_transaction(socket, updated)}
    end)
  end

  @impl true
  def handle_event("open_reimbursement_link", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn credit_tx ->
      {:noreply,
       socket
       |> assign(:show_reimbursement_modal, true)
       |> assign(:reimbursement_credit, credit_tx)}
    end)
  end

  @impl true
  def handle_event("open_refund_order_link", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn credit_tx ->
      {:noreply,
       socket
       |> assign(:show_refund_order_modal, true)
       |> assign(:refund_order_credit, credit_tx)}
    end)
  end

  @impl true
  def handle_event("open_transfer_link", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn origin_tx ->
      {:noreply,
       socket
       |> assign(:show_transfer_modal, true)
       |> assign(:transfer_origin, origin_tx)
       |> update_transfer_linker_list()}
    end)
  end

  @impl true
  def handle_event("open_notes", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn transaction ->
      {:noreply,
       socket
       |> assign(:show_notes_modal, true)
       |> assign(:editing_transaction, transaction)}
    end)
  end

  @impl true
  def handle_event("save_notes", %{"tx_id" => id, "notes" => notes}, socket) do
    with_own_transaction(socket, id, fn transaction ->
      case Transactions.update_transaction(socket.assigns.current_user, transaction, %{
             notes: notes
           }) do
        {:ok, updated_tx} ->
          {:noreply,
           socket
           |> assign(:show_notes_modal, false)
           |> assign(:editing_transaction, nil)
           |> put_flash(:success, "Notas atualizadas!")
           |> stream_update_transaction(updated_tx)}

        {:error, _changeset} ->
          {:noreply, put_flash(socket, :error, "Falha ao atualizar notas.")}
      end
    end)
  end

  @impl true
  def handle_event("open_quick_category", %{"name" => name, "id" => tx_id}, socket) do
    suggested_name = name |> String.split(" ") |> Enum.map_join(" ", &String.capitalize/1)

    new_category = %Category{
      name: suggested_name,
      default_reimbursable: false,
      user_id: socket.assigns.current_user.id
    }

    {:noreply,
     socket
     |> assign(:show_quick_category_modal, true)
     |> assign(:pending_transaction_id, tx_id)
     |> assign(:quick_category_parent, nil)
     |> assign(:category_form, to_form(Categories.change_category(new_category)))}
  end

  @impl true
  def handle_event("close_transaction_modal", _params, socket) do
    {:noreply, push_patch(socket, to: list_path(socket))}
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply,
     socket
     |> assign(:show_quick_category_modal, false)
     |> assign(:show_reimbursement_modal, false)
     |> assign(:show_refund_order_modal, false)
     |> assign(:refund_order_credit, nil)
     |> assign(:show_transfer_modal, false)
     |> assign(:show_quick_transfer_modal, false)
     |> assign(:show_notes_modal, false)
     |> assign(:editing_transaction, nil)
     |> assign(:ai_result, nil)
     |> assign(:ai_loading, false)
     |> assign(:confirm_modal, nil)
     |> assign(:transfer_pair_view, nil)
     |> assign(:reimbursement_pair_view, nil)
     |> assign(:bulk_confirmation, nil)
     |> assign(:bulk_selected_ids, MapSet.new())}
  end

  @impl true
  def handle_event("open_transfer_pair", %{"key" => key}, socket) do
    pair =
      case Transactions.get_transfer_pairs(socket.assigns.current_user, [key]) do
        %{^key => txs} -> Enum.sort_by(txs, &Decimal.to_float(&1.amount))
        _ -> []
      end

    if pair == [] do
      {:noreply, put_flash(socket, :error, "Par de transferência não encontrado.")}
    else
      {:noreply, assign(socket, :transfer_pair_view, pair)}
    end
  end

  @impl true
  def handle_event("open_reimbursement_pair", %{"key" => key}, socket) do
    pair =
      case Transactions.get_reimbursement_pairs(socket.assigns.current_user, [key]) do
        %{^key => txs} -> txs
        _ -> []
      end

    if pair == [] do
      {:noreply, put_flash(socket, :error, "Vínculo de reembolso não encontrado.")}
    else
      {:noreply, assign(socket, :reimbursement_pair_view, pair)}
    end
  end

  @impl true
  def handle_event("unlink_transfer_pair", %{"key" => key}, socket) do
    user = socket.assigns.current_user
    pair = Transactions.get_transfer_pairs(user, [key]) |> Map.get(key, [])

    case Transactions.unlink_transfer_pair(user, key) do
      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Par de transferência não encontrado.")}

      {:ok, _} ->
        # Pairing affects each account's balance split, so rebuild the affected chains.
        pair
        |> Enum.map(& &1.account_id)
        |> Enum.uniq()
        |> Enum.each(&CashLens.Accounting.rebuild_account_balances(user, &1))

        socket =
          pair
          |> Enum.reduce(socket, fn tx, acc -> stream_update_transaction(acc, tx) end)
          |> assign(:transfer_pair_view, nil)
          |> put_flash(:success, "Transferência desvinculada.")

        {:noreply, socket}
    end
  end

  @impl true
  def handle_event(
        "update_category",
        %{"transaction_id" => id, "category_id" => category_id},
        socket
      ) do
    category_id = if category_id == "", do: nil, else: category_id

    case Transactions.update_transaction_category(socket.assigns.current_user, id, category_id) do
      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Transação não encontrada.")}

      {:ok, updated_tx} ->
        # Explicit feedback so the action is never silent — especially under the
        # "Pendentes" filter, where a just-categorized row correctly leaves the list.
        flash_msg =
          if category_id,
            do: "Categoria aplicada: #{category_name(socket, category_id)}.",
            else: "Categoria removida."

        socket =
          socket
          |> assign(:pending_count, count_pending(socket))
          |> calculate_summary()
          |> put_flash(:success, flash_msg)
          |> handle_bulk_suggestion(updated_tx, category_id)
          |> stream_update_transaction(updated_tx)

        {:noreply, socket}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Falha ao atualizar categoria: #{inspect(changeset.errors)}")}
    end
  end

  @impl true
  def handle_event("apply_bulk_category", _params, socket) do
    %{items: items, category_id: category_id} = socket.assigns.bulk_confirmation
    selected_ids = socket.assigns.bulk_selected_ids

    selected_items = Enum.filter(items, &MapSet.member?(selected_ids, &1.id))

    Enum.each(selected_items, fn item ->
      Transactions.update_transaction_category(socket.assigns.current_user, item.id, category_id)
    end)

    rule = maybe_create_rule(socket, category_id)

    {:noreply,
     socket
     |> assign(:bulk_confirmation, nil)
     |> assign(:bulk_selected_ids, MapSet.new())
     |> assign(:categories, Categories.list_categories(socket.assigns.current_user))
     |> assign(:pending_count, count_pending(socket))
     |> put_flash(:success, bulk_flash(length(selected_items), rule))
     |> refresh_transactions_page1(socket.assigns.filters)}
  end

  @impl true
  def handle_event("toggle_bulk_rule", _params, socket) do
    {:noreply, assign(socket, :bulk_create_rule, !socket.assigns.bulk_create_rule)}
  end

  @impl true
  def handle_event("update_bulk_rule_keyword", %{"value" => value}, socket) do
    {:noreply,
     socket
     |> assign(:bulk_rule_keyword, value)
     |> assign_rule_conflicts(value)}
  end

  @impl true
  def handle_event("toggle_bulk_tx", %{"id" => id}, socket) do
    selected = socket.assigns.bulk_selected_ids

    selected =
      if MapSet.member?(selected, id),
        do: MapSet.delete(selected, id),
        else: MapSet.put(selected, id)

    {:noreply, assign(socket, :bulk_selected_ids, selected)}
  end

  @impl true
  def handle_event("toggle_bulk_all", _params, socket) do
    items = socket.assigns.bulk_confirmation.items
    selected = socket.assigns.bulk_selected_ids

    new_selected =
      if MapSet.size(selected) == length(items),
        do: MapSet.new(),
        else: MapSet.new(items, & &1.id)

    {:noreply, assign(socket, :bulk_selected_ids, new_selected)}
  end

  @impl true
  def handle_event("auto_categorize_all", _params, socket) do
    send(self(), :do_auto_categorize)
    {:noreply, assign(socket, :auto_categorizing, true)}
  end

  @impl true
  def handle_event("apply_filters", %{"_target" => target} = params, socket) do
    valid_keys = Map.keys(socket.assigns.filters)

    # The category autocomplete <input> lives inside this phx-change form but has no
    # name, so its events fire apply_filters with _target ["undefined"]. Ignore any
    # change that didn't come from an actual filter field — otherwise it resets the
    # transaction stream (destroying the open dropdown) and can loop.
    case target do
      [field] when is_binary(field) ->
        if field in valid_keys,
          do: apply_filter_change(params, valid_keys, socket),
          else: {:noreply, socket}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("apply_filters", params, socket) do
    apply_filter_change(params, Map.keys(socket.assigns.filters), socket)
  end

  @impl true
  def handle_event("toggle_sort", _params, socket) do
    new_order = if socket.assigns.filters["sort_order"] == "desc", do: "asc", else: "desc"

    patch_filters(socket, Map.put(socket.assigns.filters, "sort_order", new_order))
  end

  @impl true
  def handle_event("clear_filter", %{"field" => field}, socket) do
    patch_filters(socket, Map.put(socket.assigns.filters, field, ""))
  end

  @impl true
  def handle_event("clear_filters", _params, socket) do
    patch_filters(socket, Filters.defaults())
  end

  @impl true
  def handle_event("set_date_range", %{"date_from" => from, "date_to" => to}, socket) do
    new_filters =
      socket.assigns.filters
      |> Map.put("date_from", from)
      |> Map.put("date_to", to)
      |> Map.put("date", "")

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("toggle_unmatched", _params, socket) do
    enabling = socket.assigns.filters["unmatched_transfers"] != "true"

    new_filters =
      socket.assigns.filters
      |> Map.put("unmatched_transfers", if(enabling, do: "true", else: ""))
      |> Map.put("type", "")
      |> Map.put("category_id", "")

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("prev_month", _params, socket) do
    today = Date.utc_today()

    m =
      if socket.assigns.filters["month"] == "",
        do: today.month,
        else: String.to_integer(socket.assigns.filters["month"])

    y =
      if socket.assigns.filters["year"] == "",
        do: today.year,
        else: String.to_integer(socket.assigns.filters["year"])

    {new_m, new_y} = if m == 1, do: {12, y - 1}, else: {m - 1, y}

    new_filters =
      socket.assigns.filters
      |> Map.put("month", "#{new_m}")
      |> Map.put("year", "#{new_y}")
      |> Filters.sync_period()

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("next_month", _params, socket) do
    today = Date.utc_today()

    m =
      if socket.assigns.filters["month"] == "",
        do: today.month,
        else: String.to_integer(socket.assigns.filters["month"])

    y =
      if socket.assigns.filters["year"] == "",
        do: today.year,
        else: String.to_integer(socket.assigns.filters["year"])

    {new_m, new_y} = if m == 12, do: {1, y + 1}, else: {m + 1, y}

    new_filters =
      socket.assigns.filters
      |> Map.put("month", "#{new_m}")
      |> Map.put("year", "#{new_y}")
      |> Filters.sync_period()

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("toggle_pending", _params, socket) do
    enabling = socket.assigns.filters["category_id"] != "nil"

    new_filters =
      socket.assigns.filters
      |> Map.put("category_id", if(enabling, do: "nil", else: ""))
      |> Map.put("type", "")
      |> Map.put("unmatched_transfers", "")
      |> Map.put("sort_order", if(enabling, do: "asc", else: "desc"))
      |> Map.put("month", "")
      |> Map.put("year", "")
      |> Filters.sync_period()

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("toggle_type", %{"type" => type}, socket) do
    new_type = if socket.assigns.filters["type"] == type, do: "", else: type

    new_filters =
      socket.assigns.filters
      |> Map.put("type", new_type)
      |> Map.put("category_id", "")
      |> Map.put("unmatched_transfers", "")

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_event("load-more", _params, socket) do
    if socket.assigns.end_of_list? do
      {:noreply, socket}
    else
      next_page = socket.assigns.page + 1

      items =
        Transactions.list_transactions(
          socket.assigns.current_user,
          Filters.map_filters(socket.assigns.filters),
          next_page
        )

      # A short page means the last row has been reached — stop before issuing
      # an extra empty query when the sentinel scrolls into view again.
      {:noreply,
       socket
       |> assign(:page, next_page)
       |> assign(:end_of_list?, length(items) < page_size())
       |> load_transfer_pairs(items)
       |> load_reimbursement_pairs(items)
       |> stream_insert_many(:transactions, items)}
    end
  end

  @impl true
  def handle_event("confirm_delete", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn transaction ->
      confirm = %{action: JS.push("delete", value: %{id: id}), transaction: transaction}

      {:noreply, assign(socket, :confirm_modal, confirm)}
    end)
  end

  @impl true
  def handle_event("confirm_delete_all", _params, socket) do
    confirm = %{action: JS.push("delete_all"), transaction: nil}
    {:noreply, assign(socket, :confirm_modal, confirm)}
  end

  @impl true
  def handle_event("delete", %{"id" => id}, socket) do
    with_own_transaction(socket, id, fn transaction ->
      {:ok, _} = Transactions.delete_transaction(socket.assigns.current_user, transaction)

      {:noreply,
       socket
       |> assign(:confirm_modal, nil)
       |> stream_delete(:transactions, transaction)
       |> calculate_summary()
       |> assign(:pending_count, count_pending(socket))
       |> ReactivateAccountModal.queue([transaction.account_id])}
    end)
  end

  @impl true
  def handle_event("delete_all", _params, socket) do
    Transactions.delete_all_transactions(socket.assigns.current_user)

    {:noreply,
     socket
     |> assign(:confirm_modal, nil)
     |> stream(:transactions, [], reset: true)
     |> calculate_summary()
     |> assign(:pending_count, 0)}
  end

  defp unlink_reimbursement_pair(user, link_key) do
    # Ensure we get everything
    Transactions.list_transactions(user, %{"search" => "", "reimbursement_status" => ""})
    |> Enum.filter(&(&1.reimbursement_link_key == link_key))
    |> Enum.each(&clear_reimbursement(user, &1))
  end

  defp clear_reimbursement(user, tx) do
    Transactions.update_transaction(user, tx, %{
      reimbursement_status: nil,
      reimbursement_link_key: nil
    })
  end

  defp apply_filter_change(params, valid_keys, socket) do
    safe_params = Map.take(params, valid_keys)

    new_filters =
      socket.assigns.filters
      |> Map.merge(safe_params)
      |> normalize_period(safe_params)

    patch_filters(socket, new_filters)
  end

  @impl true
  def handle_info({:transaction_saved, transaction, action}, socket) do
    handle_info({:transaction_saved, transaction, action, [transaction.account_id]}, socket)
  end

  @impl true
  def handle_info({:transaction_saved, transaction, action, account_ids}, socket) do
    message =
      if action == :new,
        do: "Transação criada com sucesso",
        else: "Transação atualizada com sucesso"

    {:noreply,
     socket
     |> put_flash(:success, message)
     |> insert_saved_transaction(transaction, action)
     |> assign(:pending_count, count_pending(socket))
     |> calculate_summary()
     |> ReactivateAccountModal.queue(account_ids)
     |> push_patch(to: list_path(socket))}
  end

  @impl true
  def handle_info({:component_error, message}, socket) do
    {:noreply,
     socket
     |> assign(:show_reimbursement_modal, false)
     |> assign(:show_transfer_modal, false)
     |> assign(:show_quick_transfer_modal, false)
     |> put_flash(:error, message)}
  end

  @impl true
  def handle_info({:ml_link_flash, message}, socket) do
    {:noreply, put_flash(socket, :success, message)}
  end

  @impl true
  def handle_info({:transaction_duplicate}, socket) do
    {:noreply,
     socket
     |> put_flash(:info, "Transação idêntica já existe — nada foi criado.")
     |> push_patch(to: list_path(socket))}
  end

  @impl true
  def handle_info(:do_auto_categorize, socket) do
    Transactions.reapply_auto_categorization(socket.assigns.current_user)

    {:noreply,
     socket
     |> assign(:auto_categorizing, false)
     |> assign(:pending_count, count_pending(socket))
     |> put_flash(:success, "Regras aplicadas!")
     |> refresh_transactions_page1(socket.assigns.filters)}
  end

  def handle_info(:reimbursement_linked, socket) do
    {:noreply,
     socket
     |> assign(:show_reimbursement_modal, false)
     |> put_flash(:success, "Reembolso vinculado e categorizado!")
     |> refresh_transactions_page1(socket.assigns.filters)}
  end

  # From `RefundOrderLinkComponent`: the refund row (and its category) may have
  # changed, so it is re-read; `close?` ends the modal, otherwise it stays open.
  @impl true
  def handle_info({:refund_order_changed, refund_id, kind, message, close?}, socket) do
    socket =
      case Transactions.get_transaction(socket.assigns.current_user, refund_id) do
        nil -> socket
        refund -> stream_update_transaction(socket, refund)
      end

    socket =
      if close?,
        do:
          socket |> assign(:show_refund_order_modal, false) |> assign(:refund_order_credit, nil),
        else: socket

    {:noreply, socket |> put_flash(kind, message) |> calculate_summary()}
  end

  @impl true
  def handle_info(:close_transfer_modal, socket) do
    {:noreply,
     socket
     |> assign(:show_transfer_modal, false)
     |> assign(:show_quick_transfer_modal, false)}
  end

  @impl true
  def handle_info({:transfer_linked, message}, socket) do
    handle_info({:transfer_linked, message, []}, socket)
  end

  @impl true
  def handle_info({:transfer_linked, message, account_ids}, socket) do
    {:noreply,
     socket
     |> assign(:show_transfer_modal, false)
     |> assign(:show_quick_transfer_modal, false)
     |> put_flash(:success, message)
     |> refresh_transactions_page1(socket.assigns.filters)
     |> ReactivateAccountModal.queue(account_ids)}
  end

  @impl true
  def handle_info({:account_reactivated, account}, socket) do
    accounts = Accounts.list_accounts(socket.assigns.current_user)

    {:noreply,
     socket
     |> ReactivateAccountModal.pop(account.id)
     |> assign(:accounts, accounts)
     |> assign_currencies(accounts)
     |> put_flash(:success, "Conta #{account.name} reativada e saldos recalculados.")}
  end

  @impl true
  def handle_info({:account_reactivation_dismissed, account_id}, socket) do
    {:noreply, ReactivateAccountModal.pop(socket, account_id)}
  end

  @impl true
  def handle_info({:account_reactivation_error, message}, socket) do
    {:noreply,
     socket
     |> ReactivateAccountModal.pop_head()
     |> put_flash(:error, message)}
  end

  @impl true
  def handle_info({:category_created, category, target_transaction_id}, socket) do
    if target_transaction_id do
      process_category_created_with_tx(socket, category, target_transaction_id)
    else
      {:noreply,
       assign(socket, :categories, Categories.list_categories(socket.assigns.current_user))}
    end
  end

  @impl true
  def handle_info({event, _category}, socket)
      when event in [:category_created, :category_updated, :category_deleted] do
    {:noreply,
     assign(socket, :categories, Categories.list_categories(socket.assigns.current_user))}
  end

  # Helpers
  defp process_category_created_with_tx(socket, category, target_transaction_id) do
    user = socket.assigns.current_user

    with {:ok, _} <-
           Transactions.update_transaction_category(user, target_transaction_id, category.id),
         %{} = tx <- Transactions.get_transaction(user, target_transaction_id) do
      apply_category_created(socket, category, tx)
    else
      _ ->
        {:noreply,
         socket
         |> assign(:show_quick_category_modal, false)
         |> assign(:categories, Categories.list_categories(user))
         |> put_flash(:error, "Transação não encontrada.")}
    end
  end

  defp apply_category_created(socket, category, tx) do
    socket =
      socket
      |> assign(:show_quick_category_modal, false)
      |> assign(:categories, Categories.list_categories(socket.assigns.current_user))
      |> assign(:pending_count, count_pending(socket))
      |> calculate_summary()
      |> put_flash(:success, "Categoria criada!")

    bulk_items = get_bulk_items_for_tx(socket.assigns.current_user, tx, category.id)

    socket =
      if Enum.any?(bulk_items) do
        selected_ids = bulk_items |> Enum.filter(&is_nil(&1.category_id)) |> MapSet.new(& &1.id)

        socket
        |> assign(:bulk_confirmation, %{
          items: bulk_items,
          category_id: category.id,
          category_name: category.name,
          description: tx.description
        })
        |> assign(:bulk_selected_ids, selected_ids)
        |> reset_bulk_rule(tx.description)
      else
        socket
      end

    socket =
      if matches_filters?(tx, socket.assigns.filters, socket.assigns.transfer_category_id),
        do: stream_insert(socket, :transactions, tx),
        else: stream_delete(socket, :transactions, tx)

    {:noreply, socket}
  end

  defp get_bulk_items_for_tx(user, tx, category_id) do
    ignore_patterns = Transactions.list_bulk_ignore_patterns(user)

    should_skip_bulk =
      Enum.any?(ignore_patterns, fn p ->
        case Regex.compile(p.pattern) do
          {:ok, re} -> Regex.run(re, tx.description || "")
          _ -> false
        end
      end)

    if should_skip_bulk do
      []
    else
      Transactions.list_transactions(user, %{"search" => tx.description})
      |> Enum.reject(&(&1.id == tx.id or &1.category_id == category_id))
    end
  end

  # The memo keeps `nil` results too, so a transaction with nothing to suggest
  # is not re-queried every time its menu is opened.
  defp resolve_installment_suggestion(user, memo, id, tx) do
    case Map.fetch(memo, id) do
      {:ok, cached} ->
        {cached, memo}

      :error ->
        suggestion = Transactions.suggest_installment_link(user, tx)
        {suggestion, Map.put(memo, id, suggestion)}
    end
  end

  # Linking or unlinking changes what the suggestion would be, so the memo entry
  # is dropped and the next menu open resolves it again.
  defp forget_installment_suggestion(socket, id) do
    update(socket, :installment_suggestions, &Map.delete(&1, id))
  end

  defp count_pending(socket),
    do: Transactions.count_pending_transactions(socket.assigns.current_user)

  # Single-row convenience over CategorySuggester.annotate/2 so streamed rows
  # never lose their suggestion pill.
  defp annotate_one(socket, tx) do
    [tx] =
      socket.assigns.current_user
      |> CategorySuggester.annotate([tx])

    tx
  end

  # A brand new row belongs at the top of the (newest first) statement; an
  # edited one goes through the filter-aware update path so it disappears when
  # the change moved it out of the current filter.
  defp insert_saved_transaction(socket, transaction, :new) do
    tx =
      annotate_one(
        socket,
        Transactions.get_transaction!(socket.assigns.current_user, transaction.id)
      )

    if matches_filters?(tx, socket.assigns.filters, socket.assigns.transfer_category_id) do
      stream_insert(socket, :transactions, tx, at: 0)
    else
      socket
    end
  end

  defp insert_saved_transaction(socket, transaction, :edit) do
    stream_update_transaction(socket, transaction)
  end

  defp stream_update_transaction(socket, tx) do
    tx =
      annotate_one(socket, Transactions.get_transaction!(socket.assigns.current_user, tx.id))

    if matches_filters?(tx, socket.assigns.filters, socket.assigns.transfer_category_id),
      do: stream_insert(socket, :transactions, tx),
      else: stream_delete(socket, :transactions, tx)
  end

  defp category_name(socket, category_id) do
    case Enum.find(socket.assigns.categories, &(&1.id == category_id)) do
      nil -> "categoria"
      cat -> Category.full_name(cat)
    end
  end

  defp handle_bulk_suggestion(socket, _tx, nil), do: socket

  defp handle_bulk_suggestion(socket, tx, category_id) do
    user = socket.assigns.current_user
    ignore_patterns = Transactions.list_bulk_ignore_patterns(user)

    if should_skip_bulk?(tx.description, ignore_patterns) do
      socket
    else
      bulk_items =
        Transactions.list_transactions_by_description(user, tx.description)
        |> Enum.reject(&(&1.id == tx.id or &1.category_id == category_id))

      if Enum.any?(bulk_items) do
        cat = Enum.find(socket.assigns.categories, &(&1.id == category_id))
        selected_ids = bulk_items |> Enum.filter(&is_nil(&1.category_id)) |> MapSet.new(& &1.id)

        socket
        |> assign(:bulk_confirmation, %{
          items: bulk_items,
          category_id: category_id,
          category_name: cat.name,
          description: tx.description
        })
        |> assign(:bulk_selected_ids, selected_ids)
        |> reset_bulk_rule(tx.description)
      else
        socket
      end
    end
  end

  # The checkbox opens unchecked every time, and the keyword starts as the
  # description the modal is about. Creating a rule is a lasting change to how
  # every future import is read, so it is never the default -- but the text is
  # editable, because the description that opened the modal is often too
  # specific to make a rule worth keeping: "Pagamento de Boleto - PORTO SEGURO
  # ADMINISTRADORA DE CONSORC" matches one boleto, while the prefix matches
  # every one of them.
  defp reset_bulk_rule(socket, description) do
    keyword = description || ""

    socket
    |> assign(:bulk_create_rule, false)
    |> assign(:bulk_rule_keyword, keyword)
    |> assign_rule_conflicts(keyword)
  end

  # A keyword another category already claims makes the import ambiguous:
  # `AutoCategorizer` matches by substring and keeps the first category the
  # database returns, in no particular order. The modal says so before the rule
  # exists, and still lets it be created -- which category should own an
  # ambiguous description is the user's call, not a validation.
  defp assign_rule_conflicts(socket, keyword) do
    category_id = socket.assigns.bulk_confirmation && socket.assigns.bulk_confirmation.category_id

    assign(
      socket,
      :bulk_rule_conflicts,
      Categories.keyword_conflicts_for(socket.assigns.current_user, keyword, category_id)
    )
  end

  defp maybe_create_rule(
         %{assigns: %{bulk_create_rule: true, bulk_rule_keyword: keyword, current_user: user}},
         id
       ) do
    # Re-read the category instead of taking it from `@categories`: the assign
    # was loaded when the page rendered, and appending to a stale `keywords`
    # would silently drop any rule added since.
    case Categories.add_keyword(user, Categories.get_category!(user, id), keyword) do
      {:ok, _updated} -> String.trim(keyword)
      {:error, _changeset} -> nil
    end
  end

  defp maybe_create_rule(_socket, _category_id), do: nil

  # The warning is read from inside the category being applied, so it names the
  # OTHER one -- the category the user is not currently choosing.
  defp bulk_conflict_other(%{category: %{id: id}, shadowed_by: other}, %{category_id: id}),
    do: other.name

  defp bulk_conflict_other(%{category: category}, _bulk), do: category.name

  defp bulk_flash(count, nil), do: "#{count} transações categorizadas!"

  defp bulk_flash(count, ""), do: bulk_flash(count, nil)

  defp bulk_flash(count, keyword) do
    "#{count} transações categorizadas. Regra criada para \"#{keyword}\"."
  end

  defp should_skip_bulk?(nil, _), do: true

  defp should_skip_bulk?(description, ignore_patterns) do
    Enum.any?(ignore_patterns, fn p ->
      case Regex.compile(p.pattern) do
        {:ok, re} -> Regex.match?(re, description)
        _ -> false
      end
    end)
  end

  defp matches_filters?(tx, filters, transfer_category_id) do
    mapped = Filters.map_filters(filters)

    category_match?(tx, mapped["category_id"]) &&
      search_match?(tx, mapped["search"]) &&
      account_match?(tx, mapped["account_id"]) &&
      type_match?(tx, mapped["type"]) &&
      unmatched_match?(tx, mapped["unmatched_transfers"], transfer_category_id)
  end

  defp category_match?(_tx, ""), do: true
  defp category_match?(tx, "nil"), do: is_nil(tx.category_id)
  defp category_match?(tx, id), do: tx.category_id == id

  defp search_match?(_tx, ""), do: true

  defp search_match?(tx, search) do
    String.contains?(String.upcase(tx.description || ""), String.upcase(search))
  end

  defp account_match?(_tx, ""), do: true
  defp account_match?(tx, account_id), do: tx.account_id == account_id

  defp type_match?(_tx, ""), do: true
  defp type_match?(tx, "debit"), do: Decimal.lt?(tx.amount, 0)
  defp type_match?(tx, "credit"), do: Decimal.gt?(tx.amount, 0)

  defp unmatched_match?(tx, "true", transfer_category_id) do
    is_nil(tx.transfer_key) && tx.category_id == transfer_category_id
  end

  defp unmatched_match?(_tx, _, _), do: true

  defp update_transfer_linker_list(socket) do
    origin_tx = socket.assigns.transfer_origin
    target_amount = Decimal.mult(origin_tx.amount, -1)

    transfer_cat = Categories.get_category_by_slug(socket.assigns.current_user, "transfer")
    transfer_cat_id = if transfer_cat, do: transfer_cat.id, else: nil

    # 1. Broad search for opposite value transactions
    # Criteria: same absolute amount (opposite signal), no transfer_key, different account, uncategorized or transfer
    candidates =
      Transactions.list_transactions(socket.assigns.current_user, %{"amount" => target_amount})
      |> Enum.filter(fn t ->
        is_nil(t.transfer_key) and
          not t.external_transfer and
          t.id != origin_tx.id and
          t.account_id != origin_tx.account_id and
          (is_nil(t.category_id) or t.category_id == transfer_cat_id)
      end)

    # 2. Sort by date proximity to origin_tx
    sorted =
      Enum.sort_by(candidates, fn t ->
        abs(Date.diff(t.date, origin_tx.date))
      end)

    assign(socket, :pending_transfers, Enum.take(sorted, 50))
  end

  defp stream_insert_many(socket, stream_name, items) do
    Enum.reduce(items, socket, fn item, acc -> stream_insert(acc, stream_name, item) end)
  end

  defp refresh_transactions_page1(socket, filters) do
    db_transactions =
      Transactions.list_transactions(
        socket.assigns.current_user,
        Filters.map_filters(filters),
        1
      )

    socket
    |> assign(:page, 1)
    |> assign(:end_of_list?, length(db_transactions) < page_size())
    |> assign(:transfer_pairs, %{})
    |> assign(:reimbursement_pairs, %{})
    |> calculate_summary()
    |> load_transfer_pairs(db_transactions)
    |> load_reimbursement_pairs(db_transactions)
    # `reset: true` is what keeps a filter change from appending to the
    # previous result set: page 1 replaces the stream wholesale.
    |> stream(:transactions, db_transactions, reset: true)
  end

  defp calculate_summary(socket) do
    mapped = Filters.map_filters(socket.assigns.filters)
    active? = Filters.active?(socket.assigns.filters)

    # The count only ever backs the filtered-summary card, so it is not worth
    # a COUNT(*) over the whole table while the health bar is the one showing.
    user = socket.assigns.current_user
    filtered_count = if active?, do: Transactions.count_transactions(user, mapped), else: nil

    summary = Transactions.get_filtered_summary(user, mapped)

    socket
    |> assign(:statement_health, Transactions.statement_health(user))
    |> assign(:filtered_count, filtered_count)
    |> assign(:filters_active?, active?)
    |> assign(:summary, summary)
  end

  defp load_reimbursement_pairs(socket, transactions) do
    keys =
      transactions
      |> Enum.map(&Map.get(&1, :reimbursement_link_key))
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    new_pairs = Transactions.get_reimbursement_pairs(socket.assigns.current_user, keys)

    assign(
      socket,
      :reimbursement_pairs,
      Map.merge(socket.assigns.reimbursement_pairs, new_pairs)
    )
  end

  # The counterpart of `tx` in its reimbursement pair — the deposit credit when
  # `tx` is the expense, the expense when `tx` is the credit. `nil` when the
  # row is unlinked or the other side isn't loaded.
  defp reimbursement_counterpart(pairs, tx) do
    case Map.get(pairs, Map.get(tx, :reimbursement_link_key)) do
      nil -> nil
      group -> Enum.find(group, &(&1.id != tx.id))
    end
  end

  defp load_transfer_pairs(socket, transactions) do
    keys =
      transactions
      |> Enum.map(& &1.transfer_key)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq()

    new_pairs = Transactions.get_transfer_pairs(socket.assigns.current_user, keys)
    assign(socket, :transfer_pairs, Map.merge(socket.assigns.transfer_pairs, new_pairs))
  end

  # The period select is a friendly face over the month/year filters: picking
  # "Todos os Períodos" (the default) clears both, so the statement opens as a
  # continuous flow instead of locked to the current month.
  defp normalize_period(filters, %{"period" => period}) do
    case String.split(period || "", "-") do
      [year, month] when byte_size(year) == 4 and byte_size(month) == 2 ->
        filters |> Map.put("year", year) |> Map.put("month", month)

      _ ->
        filters |> Map.put("period", "") |> Map.put("year", "") |> Map.put("month", "")
    end
  end

  defp normalize_period(filters, _params), do: filters

  # Last 12 months, newest first, as `{label, value}` pairs for the select.
  # A period arriving from outside that window (a deep link from the month
  # closing screen, say) is prepended so the select still shows what is
  # actually being filtered instead of silently falling back.
  defp period_options(current) do
    today = Date.utc_today()

    options =
      Enum.map(0..11, fn offset ->
        date = shift_months(today, -offset)
        {"#{month_name(date.month)} #{date.year}", "#{date.year}-#{pad2(date.month)}"}
      end)

    cond do
      current in [nil, ""] -> options
      Enum.any?(options, fn {_label, value} -> value == current end) -> options
      true -> [{period_label(current), current} | options]
    end
  end

  defp period_label(period) do
    case String.split(period, "-") do
      [year, month] -> "#{month_name(String.to_integer(month))} #{year}"
      _ -> period
    end
  end

  defp shift_months(date, offset) do
    total = date.year * 12 + (date.month - 1) + offset
    Date.new!(div(total, 12), rem(total, 12) + 1, 1)
  end

  defp pad2(month), do: month |> Integer.to_string() |> String.pad_leading(2, "0")

  defp page_size, do: Transactions.default_page_size()
end
