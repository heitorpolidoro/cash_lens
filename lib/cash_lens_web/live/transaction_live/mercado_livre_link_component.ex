defmodule CashLensWeb.TransactionLive.MercadoLivreLinkComponent do
  @moduledoc """
  The **Pedidos Mercado Livre** section of the transaction detail modal
  (`/transactions/:id`, CL-88), rendered only for a Mercado Livre paying line
  (`CashLens.MercadoLivre.paying_line?/2`).

  Lists the orders linked to the line and the user's unlinked orders near its
  date, links a ticked selection through `MercadoLivre.link_orders/3` and
  unlinks an order through `MercadoLivre.unlink_order/2`. Success messages go
  to the parent as `{:ml_link_flash, message}`.
  """

  use CashLensWeb, :live_component

  alias CashLens.MercadoLivre

  @link_error "Não foi possível vincular os pedidos."
  @unlink_error "Não foi possível desvincular o pedido."

  @impl true
  def update(%{transaction: transaction} = assigns, socket) do
    if socket.assigns[:transaction_id] == transaction.id do
      {:ok, assign(socket, assigns)}
    else
      {:ok,
       socket
       |> assign(assigns)
       |> assign(:transaction_id, transaction.id)
       |> assign(:ticked, [])
       |> assign(:error, nil)
       |> load_orders()}
    end
  end

  @impl true
  def handle_event("tick", params, socket) do
    {:noreply,
     socket
     |> assign(:ticked, ticked_ids(params))
     |> assign(:error, nil)}
  end

  @impl true
  def handle_event("link", params, socket) do
    case ticked_ids(params) do
      [] ->
        {:noreply, socket}

      ids ->
        socket = assign(socket, :ticked, ids)
        %{current_user: user, transaction: line} = socket.assigns

        case MercadoLivre.link_orders(user, line.id, ids) do
          {:ok, _orders} ->
            send(self(), {:ml_link_flash, "Pedidos vinculados."})

            {:noreply, socket |> assign(:ticked, []) |> assign(:error, nil) |> load_orders()}

          {:error, :amount_mismatch} ->
            {:noreply, assign(socket, :error, mismatch_message(socket))}

          {:error, _reason} ->
            {:noreply, assign(socket, :error, @link_error)}
        end
    end
  end

  @impl true
  def handle_event("unlink", %{"id" => id}, socket) do
    %{current_user: user, linked: linked} = socket.assigns

    with true <- Enum.any?(linked, &(&1.id == id)),
         {:ok, _order} <- MercadoLivre.unlink_order(user, id) do
      send(self(), {:ml_link_flash, "Pedido desvinculado."})

      {:noreply,
       socket
       |> assign(:ticked, [])
       |> assign(:error, nil)
       |> load_orders()}
    else
      _ -> {:noreply, assign(socket, :error, @unlink_error)}
    end
  end

  # Ids come from the client: only well-formed UUIDs go on, and
  # `MercadoLivre.link_orders/3` resolves them for the current user.
  defp ticked_ids(params) do
    params
    |> Map.get("order_ids", [])
    |> List.wrap()
    |> Enum.filter(&uuid?/1)
    |> Enum.uniq()
  end

  defp uuid?(value), do: is_binary(value) and match?({:ok, _}, Ecto.UUID.cast(value))

  defp load_orders(socket) do
    %{current_user: user, transaction: line} = socket.assigns
    linked = MercadoLivre.list_linked_orders(user, line)

    socket
    |> assign(:linked, linked)
    |> assign(:linked_total, sum(linked))
    |> assign(:remainder, MercadoLivre.remainder(line, linked))
    |> assign(:candidates, MercadoLivre.list_candidate_orders(user, line))
  end

  defp sum(orders), do: Enum.reduce(orders, Decimal.new("0"), &Decimal.add(&2, &1.amount))

  defp ticked_total(%{ticked: ticked, candidates: candidates}) do
    candidates |> Enum.filter(&(&1.id in ticked)) |> sum()
  end

  defp mismatch_message(socket) do
    "A soma dos pedidos selecionados (#{format_currency(ticked_total(socket.assigns))}) " <>
      "não fecha com o restante da linha (#{format_currency(socket.assigns.remainder)})."
  end

  defp exact?(order, remainder), do: Decimal.equal?(order.amount, remainder)

  @impl true
  def render(assigns) do
    assigns =
      assigns
      |> assign(:selected_total, ticked_total(assigns))
      |> assign(:fully_linked?, Decimal.equal?(assigns.remainder, 0))

    ~H"""
    <section
      id="ml-link-section"
      class="space-y-4 rounded-2xl border border-warning/40 bg-warning/5 p-4"
    >
      <div class="flex items-center justify-between gap-3">
        <h3 class="flex items-center gap-2 text-xs font-black uppercase tracking-wider text-base-content/70">
          <.icon name="hero-shopping-bag" class="size-4 text-warning" /> Pedidos Mercado Livre
        </h3>
        <div class="text-right text-[11px] leading-tight">
          <div>
            Linha
            <span id="ml-line-total" class="font-mono font-bold">
              {format_currency(@transaction.amount)}
            </span>
          </div>
          <div>
            Vinculado
            <span id="ml-linked-total" class="font-mono font-bold">
              {format_currency(@linked_total)}
            </span>
          </div>
          <div>
            Restante
            <span
              id="ml-remainder"
              class={[
                "font-mono font-black",
                if(@fully_linked?, do: "text-success", else: "text-warning")
              ]}
            >
              {format_currency(@remainder)}
            </span>
          </div>
        </div>
      </div>

      <div>
        <p class="mb-1 text-[10px] font-bold uppercase text-base-content/50">Vinculados</p>
        <ul id="ml-linked-orders" class="space-y-2">
          <li :if={@linked == []} class="py-2 text-xs italic text-base-content/50">
            Nenhum pedido vinculado.
          </li>
          <li
            :for={order <- @linked}
            id={"ml-linked-#{order.id}"}
            class="flex items-center gap-3 rounded-xl border border-base-300 bg-base-100 p-2"
          >
            <.icon name="hero-link" class="size-4 shrink-0 text-success" />
            <.order_text order={order} exact={false} />
            <span class="shrink-0 font-mono text-sm font-bold text-error">
              {format_currency(order.amount)}
            </span>
            <button
              id={"ml-unlink-#{order.id}"}
              type="button"
              phx-click="unlink"
              phx-value-id={order.id}
              phx-target={@myself}
              class="btn btn-xs btn-outline btn-error rounded-lg"
            >
              Desvincular
            </button>
          </li>
        </ul>
      </div>

      <.form
        for={%{}}
        as={:ml}
        id="ml-link-form"
        phx-target={@myself}
        phx-change="tick"
        phx-submit="link"
        class="space-y-3"
      >
        <div>
          <p class="mb-1 text-[10px] font-bold uppercase text-base-content/50">
            Pedidos sem vínculo perto desta data
          </p>
          <ul id="ml-candidate-orders" class="max-h-64 space-y-2 overflow-y-auto pr-1">
            <li
              :if={@fully_linked?}
              class="flex items-center gap-1 py-2 text-xs font-bold text-success"
            >
              <.icon name="hero-check-circle" class="size-4" />
              Todos os pedidos desta linha já estão vinculados.
            </li>
            <li
              :if={not @fully_linked? and @candidates == []}
              class="py-2 text-xs italic text-base-content/50"
            >
              Nenhum pedido sem vínculo perto desta data.
            </li>
            <li :for={order <- if(@fully_linked?, do: [], else: @candidates)}>
              <label class={[
                "flex items-center gap-3 rounded-xl border p-2",
                if(exact?(order, @remainder),
                  do: "border-success/60 bg-success/10",
                  else: "border-base-300 bg-base-100"
                )
              ]}>
                <input
                  type="checkbox"
                  id={"ml-candidate-#{order.id}"}
                  name="order_ids[]"
                  value={order.id}
                  checked={order.id in @ticked}
                  class="checkbox checkbox-sm checkbox-warning"
                />
                <.order_text order={order} exact={exact?(order, @remainder)} />
                <span class="shrink-0 font-mono text-sm font-bold text-error">
                  {format_currency(order.amount)}
                </span>
              </label>
            </li>
          </ul>
        </div>

        <div
          :if={@error}
          id="ml-link-error"
          class="flex items-start gap-2 rounded-xl border border-error/40 bg-error/10 p-3 text-xs font-bold text-error"
        >
          <.icon name="hero-exclamation-triangle" class="size-4 shrink-0" />
          <span>{@error}</span>
        </div>

        <div
          :if={not @fully_linked?}
          class="flex items-center justify-between gap-3 border-t border-warning/30 pt-2"
        >
          <p class="text-xs">
            Selecionado
            <span
              id="ml-selected-total"
              class={[
                "font-mono font-bold",
                (@ticked != [] and Decimal.equal?(@selected_total, @remainder)) && "text-success"
              ]}
            >
              {format_currency(@selected_total)}
            </span>
            de <span class="font-mono font-bold">{format_currency(@remainder)}</span>
          </p>
          <button
            id="ml-link-btn"
            type="submit"
            disabled={@ticked == []}
            class="btn btn-sm btn-warning rounded-xl gap-1"
          >
            <.icon name="hero-link" class="size-4" /> Vincular
          </button>
        </div>
      </.form>
    </section>
    """
  end

  attr :order, :any, required: true
  attr :exact, :boolean, required: true

  defp order_text(assigns) do
    ~H"""
    <div class="min-w-0 flex-1">
      <p class="text-[10px] font-bold uppercase text-base-content/50">
        {format_date(@order.date)}
        <span :if={@exact} class="text-success">· valor exato do restante</span>
      </p>
      <p class="truncate text-sm font-bold">{@order.description}</p>
    </div>
    """
  end
end
