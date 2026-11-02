defmodule CashLensWeb.TransactionLive.RefundOrderLinkComponent do
  @moduledoc """
  The "Pedido Mercado Livre" modal of `/transactions` (CL-86): links a credit
  to the Mercado Livre order it reverses through
  `CashLens.MercadoLivre.Refunds`.

  Linked, it shows the order with **Desvincular**; otherwise the suggestions
  (**Vincular** / **Rejeitar**) and a search over the orders whose remaining
  amount covers the credit. Every outcome is reported to the parent as
  `{:refund_order_changed, refund_id, flash_kind, message, close?}`, so the
  parent updates the row and shows the flash; a refused link keeps the modal
  open.
  """
  use CashLensWeb, :live_component

  alias CashLens.MercadoLivre.Refunds
  alias CashLens.Transactions

  @impl true
  def render(assigns) do
    ~H"""
    <div id={@id}>
      <.modal :if={@show && @refund} id={"#{@id}-modal"} show on_cancel={JS.push("close_modal")}>
        <div class="p-2">
          <h2 class="text-2xl font-black mb-2 uppercase tracking-tighter text-warning">
            Pedido Mercado Livre
          </h2>
          <div class="bg-base-200 rounded-xl p-3 mb-5 flex items-center justify-between">
            <div>
              <div class="text-[9px] font-bold uppercase opacity-50 mb-0.5">
                {format_date(@refund.date)} — {account_name(@refund)}
              </div>
              <div class="font-black text-sm">{@refund.description}</div>
              <div class="text-[10px] opacity-60">
                Categoria atual: {category_name(@refund)}
              </div>
            </div>
            <div class="font-black text-success text-lg">{format_currency(@refund.amount)}</div>
          </div>

          <%= if @linked_order do %>
            <h3 class="text-[10px] font-black uppercase opacity-50 mb-2">Estorno do pedido</h3>
            <.order_card order={@linked_order} role="linked-order">
              <button
                type="button"
                phx-click="unlink_order"
                phx-target={@myself}
                class="btn btn-xs btn-outline btn-error"
              >
                Desvincular
              </button>
            </.order_card>
            <p class="text-[10px] opacity-50">
              A categoria do estorno acompanha a do pedido. Desvincular mantém a categoria atual.
            </p>
          <% else %>
            <h3 class="text-[10px] font-black uppercase opacity-50 mb-2">
              Sugestões — mesmo valor, até 180 dias antes
            </h3>
            <div
              :if={@suggestions == []}
              class="text-center py-4 opacity-40 italic text-sm border-2 border-dashed border-base-300 rounded-xl"
            >
              Nenhuma sugestão para este crédito.
            </div>
            <.order_card :for={order <- @suggestions} order={order} role="suggestion">
              <.link_button order={order} myself={@myself} />
              <button
                type="button"
                phx-click="reject_order"
                phx-target={@myself}
                phx-value-order-id={order.id}
                class="btn btn-xs btn-outline btn-error"
              >
                Rejeitar
              </button>
            </.order_card>
            <p :if={@suggestions != []} class="text-[10px] opacity-50 mb-1">
              Ao vincular, o estorno passa para a categoria do pedido.
            </p>

            <h3 class="text-[10px] font-black uppercase opacity-50 mb-2 mt-5">Buscar pedido</h3>
            <div class="relative mb-3">
              <div class="absolute inset-y-0 left-0 pl-3 flex items-center pointer-events-none">
                <.icon name="hero-magnifying-glass" class="size-4 opacity-30" />
              </div>
              <input
                type="text"
                placeholder="Buscar por descrição ou valor..."
                class="input input-bordered w-full pl-10 h-11 rounded-2xl bg-base-200 border-none"
                phx-keyup="order_search"
                phx-target={@myself}
                phx-debounce="300"
                value={@search}
              />
            </div>
            <div class="max-h-60 overflow-y-auto pr-2">
              <div :if={@search_results == []} class="text-center py-6 opacity-40 italic text-sm">
                Nenhum pedido com valor restante suficiente.
              </div>
              <.order_card :for={order <- @search_results} order={order} role="search-result">
                <.link_button order={order} myself={@myself} />
              </.order_card>
            </div>
          <% end %>
        </div>
      </.modal>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :role, :string, required: true
  slot :inner_block, required: true

  defp order_card(assigns) do
    ~H"""
    <div
      data-role={@role}
      class="flex items-center justify-between p-3 border-2 border-base-300 rounded-xl mb-2"
    >
      <div class="flex flex-col">
        <span class="text-[9px] font-bold uppercase opacity-50">
          {format_date(@order.date)} — {account_name(@order)}
        </span>
        <span class="font-black text-sm">{@order.description}</span>
        <span class={[
          "text-[9px] font-black uppercase",
          if(@order.category, do: "text-info", else: "text-warning")
        ]}>
          {category_name(@order, "Sem categoria")}
        </span>
      </div>
      <div class="text-right">
        <div class="font-black text-error">{format_currency(@order.amount)}</div>
        <div class="flex gap-1 justify-end mt-1">{render_slot(@inner_block)}</div>
      </div>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :myself, :any, required: true

  defp link_button(assigns) do
    ~H"""
    <button
      type="button"
      phx-click="link_order"
      phx-target={@myself}
      phx-value-order-id={@order.id}
      class="btn btn-xs btn-success"
    >
      Vincular
    </button>
    """
  end

  @impl true
  def update(assigns, socket) do
    previous_id = socket.assigns[:refund] && socket.assigns.refund.id
    was_shown = Map.get(socket.assigns, :show, false)
    socket = assign(socket, Map.take(assigns, [:id, :show, :current_user]))

    refund_id = assigns[:refund] && assigns.refund.id

    cond do
      not assigns.show or is_nil(refund_id) ->
        {:ok, assign(socket, refund: nil, linked_order: nil, suggestions: [], search: "")}

      was_shown and refund_id == previous_id ->
        {:ok, socket}

      true ->
        {:ok, socket |> assign(:search, "") |> load(refund_id)}
    end
  end

  @impl true
  def handle_event("order_search", %{"value" => search}, socket) do
    {:noreply, socket |> assign(:search, search) |> load_search()}
  end

  def handle_event("link_order", %{"order-id" => order_id}, socket) do
    %{current_user: user, refund: refund} = socket.assigns

    case Refunds.link(user, refund.id, order_id) do
      {:ok, _} ->
        notify(refund, :success, "Estorno vinculado ao pedido.", false)
        {:noreply, load(socket, refund.id)}

      {:error, reason} ->
        notify(refund, :error, link_error(reason), false)
        {:noreply, load(socket, refund.id)}
    end
  end

  def handle_event("unlink_order", _params, socket) do
    %{current_user: user, refund: refund} = socket.assigns

    case Refunds.unlink(user, refund.id) do
      {:ok, _} ->
        notify(refund, :success, "Vínculo removido. O estorno manteve a categoria atual.", true)

      {:error, _} ->
        notify(refund, :error, "Não foi possível desvincular o estorno.", false)
    end

    {:noreply, socket}
  end

  def handle_event("reject_order", %{"order-id" => order_id}, socket) do
    %{current_user: user, refund: refund} = socket.assigns

    case Refunds.reject(user, refund.id, order_id) do
      {:ok, _} ->
        notify(refund, :success, "Sugestão rejeitada; não será sugerida novamente.", false)

      {:error, _} ->
        notify(refund, :error, "Pedido não encontrado.", false)
    end

    {:noreply, load(socket, refund.id)}
  end

  defp notify(refund, kind, message, close?) do
    send(self(), {:refund_order_changed, refund.id, kind, message, close?})
  end

  defp link_error(:exceeds_order_amount), do: "O estorno excede o valor restante do pedido."
  defp link_error(:already_linked), do: "Este crédito já está vinculado a um pedido."
  defp link_error(:not_linkable), do: "Este crédito não pode ser vinculado a um pedido."
  defp link_error(:not_found), do: "Pedido não encontrado."
  defp link_error(_other), do: "Falha ao vincular o estorno."

  # Reads the refund afresh (the row may be stale) with what the modal shows.
  defp load(socket, refund_id) do
    user = socket.assigns.current_user

    case Transactions.get_transaction(user, refund_id) do
      nil ->
        assign(socket, refund: nil, linked_order: nil, suggestions: [], search_results: [])

      refund ->
        socket
        |> assign(:refund, refund)
        |> assign(:linked_order, Refunds.linked_order(user, refund))
        |> assign(:suggestions, Refunds.suggestions(user, refund))
        |> load_search()
    end
  end

  defp load_search(socket) do
    %{current_user: user, refund: refund, search: search} = socket.assigns
    assign(socket, :search_results, Refunds.search_orders(user, refund, search))
  end

  defp account_name(%{account: %{name: name}}), do: name
  defp account_name(_tx), do: ""

  defp category_name(tx, default \\ "Sem categoria")
  defp category_name(%{category: %{name: name}}, _default), do: name
  defp category_name(_tx, default), do: default
end
