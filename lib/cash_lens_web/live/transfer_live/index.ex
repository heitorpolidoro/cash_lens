defmodule CashLensWeb.TransferLive.Index do
  @moduledoc """
  Transfers Center: reconciles movements between the user's own accounts.

  The page is a two-tab reconciliation panel — transfers still waiting for a
  counterpart, and the already reconciled history — fed by the automatic pairing
  suggestions from the `Transactions` context.
  """
  use CashLensWeb, :live_view

  alias CashLens.Accounts
  alias CashLens.Transactions
  alias CashLensWeb.ReactivateAccountModal

  @tabs ~w(pending history)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Transferências")
     |> assign(:tab, "pending")
     |> assign(:link_origin, nil)
     |> assign(:link_candidates, [])
     |> assign(:mirror_origin, nil)
     |> assign(:mirror_form, to_form(%{}))
     |> assign(:reactivate_accounts, [])
     |> assign(:accounts, Accounts.list_active_accounts(socket.assigns.current_user))
     |> load_data()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    {:noreply, assign(socket, :tab, normalize_tab(params["tab"]))}
  end

  defp normalize_tab(tab) when tab in @tabs, do: tab
  defp normalize_tab(_), do: "pending"

  @impl true
  def handle_event("confirm_pair", %{"a" => id_a, "b" => id_b}, socket) do
    user = socket.assigns.current_user

    case Transactions.link_transfer_pair(user, id_a, id_b) do
      {:ok, _} ->
        account_ids = transaction_account_ids(user, [id_a, id_b])

        {:noreply,
         socket
         |> put_flash(:success, "Transferência vinculada!")
         |> load_data()
         |> ReactivateAccountModal.queue(account_ids)}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Transação não encontrada.")}
    end
  end

  @impl true
  def handle_event("confirm_all", _params, socket) do
    account_ids =
      Enum.flat_map(socket.assigns.suggestions, fn {out, inc} ->
        [out.account_id, inc.account_id]
      end)

    Enum.each(socket.assigns.suggestions, fn {out, inc} ->
      Transactions.link_transfer_pair(socket.assigns.current_user, out.id, inc.id)
    end)

    count = length(socket.assigns.suggestions)

    {:noreply,
     socket
     |> put_flash(:success, "#{count} transferências vinculadas!")
     |> load_data()
     |> ReactivateAccountModal.queue(account_ids)}
  end

  @impl true
  def handle_event("open_link_modal", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    case Transactions.get_transaction(user, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Transação não encontrada.")}

      origin ->
        {:noreply,
         socket
         |> assign(:link_origin, origin)
         |> assign(:link_candidates, Transactions.list_transfer_link_candidates(user, origin))}
    end
  end

  @impl true
  def handle_event("link_candidate", %{"id" => candidate_id}, socket) do
    user = socket.assigns.current_user
    origin = socket.assigns.link_origin

    case Transactions.link_transfer_pair(user, origin.id, candidate_id) do
      {:ok, _} ->
        account_ids = [origin.account_id | transaction_account_ids(user, [candidate_id])]

        {:noreply,
         socket
         |> close_modals()
         |> put_flash(:success, "Transferência vinculada!")
         |> load_data()
         |> ReactivateAccountModal.queue(account_ids)}

      {:error, :not_found} ->
        {:noreply, socket |> close_modals() |> put_flash(:error, "Transação não encontrada.")}
    end
  end

  @impl true
  def handle_event("open_mirror_modal", %{"id" => id}, socket) do
    case Transactions.get_transaction(socket.assigns.current_user, id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Transação não encontrada.")}

      origin ->
        {:noreply,
         socket
         |> assign(:mirror_origin, origin)
         |> assign(:mirror_form, to_form(%{}))}
    end
  end

  @impl true
  def handle_event("create_mirror", %{"account_id" => account_id}, socket) do
    origin = socket.assigns.mirror_origin

    case Transactions.create_mirror_transaction(
           socket.assigns.current_user,
           origin.id,
           account_id
         ) do
      {:ok, mirror} ->
        {:noreply,
         socket
         |> close_modals()
         |> put_flash(:success, "Transação espelho criada e vinculada!")
         |> load_data()
         |> ReactivateAccountModal.queue([origin.account_id, mirror.account_id])}

      {:error, reason} ->
        {:noreply, socket |> close_modals() |> put_flash(:error, mirror_error_message(reason))}
    end
  end

  @impl true
  def handle_event("mark_external", %{"id" => id}, socket) do
    set_external(socket, id, true, "Marcada como transferência externa.")
  end

  @impl true
  def handle_event("unmark_external", %{"id" => id}, socket) do
    set_external(socket, id, false, "Transferência voltou para os pendentes.")
  end

  @impl true
  def handle_event("close_modal", _params, socket) do
    {:noreply, close_modals(socket)}
  end

  @impl true
  def handle_event("unlink", %{"key" => key}, socket) do
    case Transactions.unlink_transfer_pair(socket.assigns.current_user, key) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:success, "Transferência desvinculada.") |> load_data()}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Transferência não encontrada.")}
    end
  end

  @impl true
  def handle_info({:account_reactivated, account}, socket) do
    {:noreply,
     socket
     |> ReactivateAccountModal.pop(account.id)
     |> assign(:accounts, Accounts.list_active_accounts(socket.assigns.current_user))
     |> load_data()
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

  defp transaction_account_ids(user, ids) do
    Enum.map(ids, fn id ->
      case Transactions.get_transaction(user, id) do
        %{account_id: account_id} -> account_id
        _ -> nil
      end
    end)
  end

  defp mirror_error_message(:same_account),
    do: "Não é possível criar o espelho na mesma conta da transação original."

  defp mirror_error_message(:already_linked),
    do: "Esta transação já faz parte de um par conciliado."

  defp mirror_error_message(:not_found), do: "Transação ou conta não encontrada."

  defp mirror_error_message(_), do: "Não foi possível criar a transação espelho."

  defp set_external(socket, id, external?, message) do
    case Transactions.set_external_transfer(socket.assigns.current_user, id, external?) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:success, message) |> load_data()}

      {:error, :not_found} ->
        {:noreply, put_flash(socket, :error, "Transação não encontrada.")}
    end
  end

  defp close_modals(socket) do
    socket
    |> assign(:link_origin, nil)
    |> assign(:link_candidates, [])
    |> assign(:mirror_origin, nil)
  end

  defp load_data(socket) do
    user = socket.assigns.current_user
    suggestions = Transactions.list_transfer_suggestions(user)
    unmatched = Transactions.list_unmatched_transfers_without_suggestion(user, suggestions)

    socket
    |> assign(:suggestions, suggestions)
    |> assign(:unmatched, unmatched)
    |> assign(:linked, Transactions.list_linked_transfer_pairs(user))
    |> assign(:external, Transactions.list_external_transfers(user))
    |> assign(:pending_count, length(suggestions) * 2 + length(unmatched))
  end

  defp account_name(nil), do: "-"
  defp account_name(account), do: "#{account.bank} - #{account.name}"

  defp pluralize(1, singular, _plural), do: "1 #{singular}"
  defp pluralize(count, _singular, plural), do: "#{count} #{plural}"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-6 space-y-6 max-w-5xl mx-auto">
      <div
        id="transfers-header"
        class="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-4 border-b border-base-300"
      >
        <div>
          <h1 class="text-2xl font-black tracking-tight">Central de Transferências</h1>
          <p class="text-xs opacity-50 mt-1">
            Concilie movimentações entre suas contas próprias para anular a dupla contagem contábil.
          </p>
        </div>
        <.link navigate={~p"/automation?tab=transfers"} class="btn btn-outline btn-sm">
          <.icon name="hero-cog-6-tooth" class="size-4" /> Regras de Transferência
        </.link>
      </div>

      <div id="pending-pairs-card" class="bg-base-100 rounded-2xl p-5 border border-warning/40">
        <div class="flex items-center justify-between mb-1">
          <span class="text-xs font-bold uppercase tracking-wider text-warning">
            Pares Pendentes
          </span>
          <span :if={@pending_count > 0} class="badge badge-warning badge-outline badge-sm">
            Ação Necessária
          </span>
        </div>
        <div class="text-2xl font-black text-warning">
          {pluralize(@pending_count, "transação", "transações")}
        </div>
        <p class="text-xs opacity-50 mt-1">
          Débitos ou créditos sem a contrapartida confirmada
        </p>
      </div>

      <div
        :if={@suggestions != []}
        id="transfer-suggestions"
        class="bg-primary/5 border border-primary/30 rounded-2xl p-5 space-y-4"
      >
        <div class="flex items-center justify-between gap-4">
          <div>
            <h2 class="text-sm font-black">
              Pares Sugeridos pelo Algoritmo ({pluralize(
                length(@suggestions),
                "par encontrado",
                "pares encontrados"
              )})
            </h2>
            <p class="text-xs opacity-50">
              Saídas e entradas de mesmo valor identificadas em datas próximas.
            </p>
          </div>
          <button
            phx-click="confirm_all"
            class="btn btn-primary btn-sm"
            data-confirm={"Confirmar todos os #{length(@suggestions)} pares?"}
          >
            Confirmar Todos
          </button>
        </div>

        <div class="space-y-2.5">
          <div
            :for={{tx_out, tx_in} <- @suggestions}
            id={"suggestion-#{tx_out.id}"}
            class="bg-base-100 p-4 rounded-xl border border-primary/20 flex flex-col md:flex-row md:items-center justify-between gap-4 text-xs"
          >
            <div class="flex flex-wrap items-center gap-3">
              <div>
                <span class="font-bold block">{account_name(tx_out.account)}</span>
                <span class="opacity-50">
                  {format_date(tx_out.date)} · {tx_out.description}
                </span>
              </div>
              <span class="font-mono font-bold text-error">
                {format_currency(tx_out.amount)}
              </span>
              <span class="text-primary font-black">➔</span>
              <div>
                <span class="font-bold block">{account_name(tx_in.account)}</span>
                <span class="opacity-50">
                  {format_date(tx_in.date)} · {tx_in.description}
                </span>
              </div>
              <span class="font-mono font-bold text-success">
                {format_currency(tx_in.amount)}
              </span>
            </div>
            <button
              class="btn btn-primary btn-xs"
              phx-click="confirm_pair"
              phx-value-a={tx_out.id}
              phx-value-b={tx_in.id}
            >
              Confirmar Par
            </button>
          </div>
        </div>
      </div>

      <div class="bg-base-100 rounded-2xl border border-base-300 overflow-hidden">
        <div class="flex items-center border-b border-base-300 px-6 pt-3 gap-6 text-xs font-bold">
          <.link
            id="tab-pending"
            patch={~p"/transfers?tab=pending"}
            class={["pb-3 border-b-2", tab_class(@tab == "pending")]}
          >
            Pendentes de Pareamento ({@pending_count})
          </.link>
          <.link
            id="tab-history"
            patch={~p"/transfers?tab=history"}
            class={["pb-3 border-b-2", tab_class(@tab == "history")]}
          >
            Histórico Conciliado ({length(@linked)})
          </.link>
        </div>

        <div :if={@tab == "pending"} class="p-2">
          <div
            :if={@unmatched == [] and @suggestions == []}
            class="px-6 py-12 text-center opacity-40 text-sm"
          >
            Nenhuma transferência pendente de pareamento.
          </div>

          <table :if={@unmatched != []} id="pending-transfers" class="table table-sm w-full text-xs">
            <thead class="bg-base-200/50">
              <tr>
                <th>Data</th>
                <th>Conta</th>
                <th>Descrição</th>
                <th class="text-right">Valor</th>
                <th class="text-right">Ação</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={tx <- @unmatched} id={"pending-#{tx.id}"} class="hover">
                <td class="font-mono opacity-60 whitespace-nowrap">{format_date(tx.date)}</td>
                <td class="font-bold">{account_name(tx.account)}</td>
                <td class="truncate max-w-xs">{tx.description}</td>
                <td class={[
                  "text-right font-mono font-black",
                  if(Decimal.negative?(tx.amount), do: "text-error", else: "text-success")
                ]}>
                  {format_currency(tx.amount)}
                </td>
                <td class="text-right">
                  <div class="flex items-center justify-end gap-2">
                    <button
                      class="btn btn-outline btn-xs"
                      phx-click="open_link_modal"
                      phx-value-id={tx.id}
                    >
                      Vincular Manualmente
                    </button>
                    <button
                      class="btn btn-ghost btn-xs"
                      phx-click="open_mirror_modal"
                      phx-value-id={tx.id}
                      title="Criar a transação correspondente na conta de destino"
                    >
                      + Criar Espelho
                    </button>
                    <button
                      id={"mark-external-#{tx.id}"}
                      class="btn btn-ghost btn-xs"
                      phx-click="mark_external"
                      phx-value-id={tx.id}
                      title="A outra ponta está numa conta fora do Cash Lens"
                    >
                      Transferência Externa
                    </button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>

        <div :if={@tab == "history"} class="p-2">
          <div :if={@linked == []} class="px-6 py-12 text-center opacity-40 text-sm">
            Nenhuma transferência conciliada ainda.
          </div>

          <table :if={@linked != []} id="reconciled-transfers" class="table table-sm w-full text-xs">
            <thead class="bg-base-200/50">
              <tr>
                <th>Data</th>
                <th>Fluxo de Transferência</th>
                <th class="text-right">Valor Conciliado</th>
                <th class="text-right">Status</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={{tx_out, tx_in} <- @linked} id={"linked-#{tx_out.id}"} class="hover">
                <td class="font-mono opacity-60 whitespace-nowrap">{format_date(tx_out.date)}</td>
                <td>
                  <div class="flex items-center gap-2">
                    <span class="font-bold">{account_name(tx_out.account)}</span>
                    <span class="text-primary font-bold">➔</span>
                    <span class="font-bold">{account_name(tx_in.account)}</span>
                  </div>
                </td>
                <td class="text-right font-mono font-black">
                  {format_currency(Decimal.abs(tx_out.amount))}
                </td>
                <td class="text-right">
                  <button
                    class="btn btn-ghost btn-xs text-error"
                    phx-click="unlink"
                    phx-value-key={tx_out.transfer_key}
                    data-confirm="Desvincular este par de transferência?"
                  >
                    <.icon name="hero-link-slash" class="size-3" /> Desvincular
                  </button>
                </td>
              </tr>
            </tbody>
          </table>

          <div :if={@external != []} class="mt-6">
            <h3 class="px-2 pb-2 text-xs font-bold uppercase opacity-60">
              Transferências Externas
            </h3>
            <table id="external-transfers" class="table table-sm w-full text-xs">
              <tbody>
                <tr :for={tx <- @external} id={"external-#{tx.id}"} class="hover">
                  <td class="font-mono opacity-60 whitespace-nowrap">{format_date(tx.date)}</td>
                  <td class="font-bold">{account_name(tx.account)}</td>
                  <td class="truncate max-w-xs">{tx.description}</td>
                  <td class="text-right font-mono font-black">{format_currency(tx.amount)}</td>
                  <td class="text-right">
                    <button
                      id={"unmark-external-#{tx.id}"}
                      class="btn btn-ghost btn-xs"
                      phx-click="unmark_external"
                      phx-value-id={tx.id}
                    >
                      Voltar para Pendentes
                    </button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </div>
      </div>

      <.modal :if={@link_origin} id="manual-link-modal" show on_cancel={JS.push("close_modal")}>
        <div class="p-2">
          <h2 class="text-xl font-black mb-1">Vincular Manualmente</h2>
          <p class="text-xs opacity-60 mb-6">
            {format_date(@link_origin.date)} · {@link_origin.description} ·
            <span class="font-mono font-bold">{format_currency(@link_origin.amount)}</span>
          </p>

          <div :if={@link_candidates == []} class="text-center py-10 opacity-40 italic text-sm">
            Nenhum candidato encontrado para esta transferência.
          </div>

          <div class="space-y-2 max-h-96 overflow-y-auto pr-2">
            <button
              :for={candidate <- @link_candidates}
              type="button"
              phx-click="link_candidate"
              phx-value-id={candidate.transaction.id}
              class="w-full text-left flex items-center justify-between gap-4 p-3 border border-base-300 rounded-xl hover:border-primary hover:bg-primary/5 transition-all text-xs"
            >
              <div class="flex flex-col">
                <span class="font-bold">{candidate.transaction.description}</span>
                <span class="opacity-50">
                  {format_date(candidate.transaction.date)} · {account_name(
                    candidate.transaction.account
                  )}
                </span>
              </div>
              <div class="text-right whitespace-nowrap">
                <span class="font-mono font-black block">
                  {format_currency(candidate.transaction.amount)}
                </span>
                <span class="opacity-60">
                  Δ {format_currency(candidate.amount_diff)} · {pluralize(
                    candidate.day_diff,
                    "dia",
                    "dias"
                  )}
                </span>
              </div>
            </button>
          </div>
        </div>
      </.modal>

      <.modal :if={@mirror_origin} id="mirror-modal" show on_cancel={JS.push("close_modal")}>
        <div class="p-2">
          <h2 class="text-xl font-black mb-1">Criar Transação Espelho</h2>
          <p class="text-xs opacity-60 mb-6">
            Cria a contrapartida de {format_currency(Decimal.negate(@mirror_origin.amount))} na conta
            de destino e vincula as duas transações.
          </p>

          <.form for={@mirror_form} id="mirror-form" phx-submit="create_mirror" class="space-y-6">
            <div class="form-control w-full">
              <label class="label" for="mirror-account-id">
                <span class="label-text font-bold">Conta de Destino</span>
              </label>
              <select
                id="mirror-account-id"
                name="account_id"
                class="select select-bordered w-full"
                required
              >
                <option value="">Selecione a conta de destino</option>
                <option
                  :for={account <- Enum.reject(@accounts, &(&1.id == @mirror_origin.account_id))}
                  value={account.id}
                >
                  {account_label(account)}
                </option>
              </select>
            </div>

            <.button phx-disable-with="Criando..." variant="primary" class="w-full">
              Criar e Vincular
            </.button>
          </.form>
        </div>
      </.modal>

      <.live_component
        :if={@reactivate_accounts != []}
        module={ReactivateAccountModal}
        id="reactivate-account-modal-component"
        current_user={@current_user}
        entries={@reactivate_accounts}
      />
    </div>
    """
  end

  defp tab_class(true), do: "border-primary text-primary"
  defp tab_class(false), do: "border-transparent opacity-60 hover:opacity-100"
end
