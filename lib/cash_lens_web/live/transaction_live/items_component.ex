defmodule CashLensWeb.TransactionLive.ItemsComponent do
  @moduledoc """
  The **Itens** section of the transaction detail modal (`/transactions/:id`,
  CL-90).

  Loads the transaction's items once on mount, keeps an open add/edit form
  across parent re-renders (for example when a category is created elsewhere),
  and talks only to `CashLens.Transactions.Items`.
  """

  use CashLensWeb, :live_component

  alias CashLens.Categories.Category
  alias CashLens.Transactions.AmountInput
  alias CashLens.Transactions.Items
  alias CashLens.Transactions.TransactionItem

  @impl true
  def update(%{transaction: transaction, current_user: user} = assigns, socket) do
    if socket.assigns[:transaction_id] == transaction.id do
      summary = Items.summarize(transaction.amount, socket.assigns.items)

      {:ok,
       socket
       |> assign(assigns)
       |> assign(:summary, summary)}
    else
      items = Items.list_items(user, transaction)
      summary = Items.summarize(transaction.amount, items)

      {:ok,
       socket
       |> assign(assigns)
       |> assign(:transaction_id, transaction.id)
       |> assign(:items, items)
       |> assign(:summary, summary)
       |> close_form()}
    end
  end

  @impl true
  def handle_event("add_item", _params, socket) do
    summary = socket.assigns.summary

    prefill =
      if summary.status in [:empty, :partial],
        do: AmountInput.to_input_value(summary.remaining),
        else: ""

    item = %TransactionItem{
      user_id: socket.assigns.current_user.id,
      transaction_id: socket.assigns.transaction.id
    }

    changeset = Items.change_item(item, %{})

    {:noreply,
     socket
     |> assign(:mode, :add)
     |> assign(:editing_id, nil)
     |> assign(:editing_item, item)
     |> assign(:form, to_form(changeset, as: :item))
     |> assign(:amount_input, prefill)
     |> assign(:amount_kind, AmountInput.kind(prefill))
     |> assign(:amount_error, nil)}
  end

  @impl true
  def handle_event("edit_item", %{"id" => id}, socket) do
    case own_item(socket, id) do
      nil ->
        send(self(), {:component_error, "Item não encontrado."})
        {:noreply, socket}

      item ->
        raw = AmountInput.to_input_value(item.amount)
        changeset = Items.change_item(item, %{})

        {:noreply,
         socket
         |> assign(:mode, :edit)
         |> assign(:editing_id, item.id)
         |> assign(:editing_item, item)
         |> assign(:form, to_form(changeset, as: :item))
         |> assign(:amount_input, raw)
         |> assign(:amount_kind, AmountInput.kind(raw))
         |> assign(:amount_error, nil)}
    end
  end

  @impl true
  def handle_event("cancel_item", _params, socket) do
    {:noreply, close_form(socket)}
  end

  @impl true
  def handle_event("validate_item", %{"item" => params}, socket) do
    {socket, params} = take_amount(socket, params)

    changeset =
      socket.assigns.editing_item
      |> Items.change_item(params)
      |> Map.put(:action, :validate)

    {:noreply, assign(socket, :form, to_form(changeset, as: :item))}
  end

  @impl true
  def handle_event("save_item", %{"item" => params}, socket) do
    {socket, params} = take_amount(socket, params)

    if socket.assigns.amount_error do
      changeset =
        socket.assigns.editing_item
        |> Items.change_item(params)
        |> Map.put(:action, :validate)

      {:noreply, assign(socket, :form, to_form(changeset, as: :item))}
    else
      persist_item(socket, socket.assigns.mode, params)
    end
  end

  @impl true
  def handle_event("delete_item", %{"id" => id}, socket) do
    case own_item(socket, id) do
      nil ->
        send(self(), {:component_error, "Item não encontrado."})
        {:noreply, socket}

      item ->
        {:ok, _} = Items.delete_item(socket.assigns.current_user, item)
        socket = reload_items(socket)

        socket =
          if socket.assigns.editing_id == item.id,
            do: close_form(socket),
            else: socket

        {:noreply, socket}
    end
  end

  defp persist_item(socket, :add, params) do
    case Items.create_item(
           socket.assigns.current_user,
           socket.assigns.transaction,
           params
         ) do
      {:ok, _item} ->
        {:noreply, socket |> reload_items() |> close_form()}

      {:error, :not_found} ->
        send(self(), {:component_error, "Transação não encontrada."})
        {:noreply, socket}

      {:error, changeset} ->
        {:noreply, assign(socket, :form, to_form(changeset, as: :item))}
    end
  end

  defp persist_item(socket, :edit, params) do
    case own_item(socket, socket.assigns.editing_id) do
      nil ->
        send(self(), {:component_error, "Item não encontrado."})
        {:noreply, socket}

      item ->
        case Items.update_item(socket.assigns.current_user, item, params) do
          {:ok, _item} ->
            {:noreply, socket |> reload_items() |> close_form()}

          {:error, :not_found} ->
            send(self(), {:component_error, "Item não encontrado."})
            {:noreply, socket}

          {:error, changeset} ->
            {:noreply, assign(socket, :form, to_form(changeset, as: :item))}
        end
    end
  end

  defp own_item(socket, id) do
    case Items.get_item(socket.assigns.current_user, id) do
      %TransactionItem{transaction_id: tx_id} = item
      when tx_id == socket.assigns.transaction.id ->
        item

      _ ->
        nil
    end
  end

  defp reload_items(socket) do
    items = Items.list_items(socket.assigns.current_user, socket.assigns.transaction)
    summary = Items.summarize(socket.assigns.transaction.amount, items)

    socket
    |> assign(:items, items)
    |> assign(:summary, summary)
  end

  defp close_form(socket) do
    socket
    |> assign(:mode, nil)
    |> assign(:editing_id, nil)
    |> assign(:editing_item, nil)
    |> assign(:form, nil)
    |> assign(:amount_input, "")
    |> assign(:amount_kind, :neutral)
    |> assign(:amount_error, nil)
  end

  defp take_amount(socket, params) do
    raw = Map.get(params, "amount", "")

    {value, error} =
      case AmountInput.parse(raw) do
        {:ok, decimal} -> {decimal, nil}
        :empty -> {nil, nil}
        :error -> {nil, "Valor inválido"}
      end

    socket =
      socket
      |> assign(:amount_input, raw)
      |> assign(:amount_kind, AmountInput.kind(raw))
      |> assign(:amount_error, error)

    {socket, Map.put(params, "amount", value)}
  end

  defp category_name(_categories, nil), do: nil

  defp category_name(categories, category_id) do
    case Enum.find(categories, &(&1.id == category_id)) do
      nil -> nil
      category -> Category.full_name(category)
    end
  end

  defp amount_text_class(:expense), do: "text-error"
  defp amount_text_class(:income), do: "text-success"
  defp amount_text_class(_neutral), do: "text-base-content"

  defp amount_hint(:expense), do: "Despesa (Saída)"
  defp amount_hint(:income), do: "Receita (Entrada)"
  defp amount_hint(_neutral), do: "Informe o valor com sinal"

  defp amount_errors(_form, error) when is_binary(error), do: []
  defp amount_errors(%{source: %{action: nil}}, nil), do: []

  defp amount_errors(form, nil) do
    Enum.map(form[:amount].errors, &translate_error/1)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <section
      id="transaction-items"
      data-status={@summary.status}
      class="space-y-3 rounded-2xl border border-base-300 bg-base-200/40 p-4"
    >
      <div class="flex items-center justify-between gap-2">
        <h3 class="text-xs font-black uppercase tracking-wider text-base-content/60">
          Itens
          <span
            :if={@items != []}
            class="ml-1 rounded-full bg-base-300 px-2 py-0.5 text-[10px] text-base-content/80"
          >
            {length(@items)}
          </span>
        </h3>
        <button
          :if={is_nil(@mode)}
          id="add-transaction-item"
          type="button"
          phx-click="add_item"
          phx-target={@myself}
          class="btn btn-xs btn-outline border-base-300 bg-base-100 rounded-xl gap-1"
        >
          <.icon name="hero-plus" class="size-3.5" /> Adicionar item
        </button>
      </div>

      <p :if={@items == [] and is_nil(@mode)} class="text-xs text-base-content/60">
        Nenhum item registrado. Detalhe o que esta transação pagou.
      </p>

      <ul
        :if={@items != [] or @mode == :add}
        id="transaction-items-list"
        class="divide-y divide-base-300"
      >
        <%= for item <- @items do %>
          <%= if @mode == :edit and @editing_id == item.id do %>
            <li class="py-2">
              <.item_form
                form={@form}
                mode={@mode}
                categories={@categories}
                amount_input={@amount_input}
                amount_kind={@amount_kind}
                amount_error={@amount_error}
                myself={@myself}
              />
            </li>
          <% else %>
            <% cat = category_name(@categories, item.category_id) %>
            <li id={"transaction-item-#{item.id}"} class="flex items-center gap-3 py-2">
              <div class="min-w-0 flex-1">
                <p class="truncate text-sm font-medium">{item.description}</p>
                <p class={[
                  "truncate text-xs",
                  if(cat, do: "text-base-content/60", else: "text-base-content/40 italic")
                ]}>
                  {cat || "Sem categoria"}
                </p>
              </div>
              <span class={[
                "shrink-0 font-mono text-sm font-bold",
                if(Decimal.negative?(item.amount), do: "text-error", else: "text-success")
              ]}>
                {format_currency(item.amount)}
              </span>
              <div class="flex shrink-0 items-center gap-1">
                <button
                  id={"edit-transaction-item-#{item.id}"}
                  type="button"
                  phx-click="edit_item"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  aria-label="Editar item"
                  class="btn btn-ghost btn-xs px-1.5"
                >
                  <.icon name="hero-pencil" class="size-4" />
                </button>
                <button
                  id={"delete-transaction-item-#{item.id}"}
                  type="button"
                  phx-click="delete_item"
                  phx-value-id={item.id}
                  phx-target={@myself}
                  data-confirm="Remover este item?"
                  aria-label="Remover item"
                  class="btn btn-ghost btn-xs text-error px-1.5"
                >
                  <.icon name="hero-trash" class="size-4" />
                </button>
              </div>
            </li>
          <% end %>
        <% end %>

        <li :if={@mode == :add} class="py-2">
          <.item_form
            form={@form}
            mode={@mode}
            categories={@categories}
            amount_input={@amount_input}
            amount_kind={@amount_kind}
            amount_error={@amount_error}
            myself={@myself}
          />
        </li>
      </ul>

      <div :if={@items != []} class="space-y-1 border-t border-base-300 pt-3 text-sm">
        <div class="flex items-center justify-between">
          <span class="text-base-content/70">Soma dos itens</span>
          <span id="transaction-items-sum" class="font-mono font-bold">
            {format_currency(@summary.items_total)}
          </span>
        </div>
        <div class="flex flex-wrap items-center justify-between gap-2">
          <span class="text-base-content/70">Restante</span>
          <span class="flex items-center gap-2">
            <span id="transaction-items-remaining" class="font-mono font-bold">
              {format_currency(@summary.remaining)}
            </span>
            <span id="transaction-items-status" data-status={@summary.status}>
              <%= cond do %>
                <% @summary.status == :complete -> %>
                  <span class="inline-flex items-center gap-1 rounded-full bg-success/15 px-2.5 py-1 text-xs font-bold text-success">
                    <.icon name="hero-check-circle" class="size-3.5" /> Totalmente detalhada
                  </span>
                <% @summary.status == :over -> %>
                  <span class="inline-flex items-center gap-1 rounded-full bg-error/15 px-2.5 py-1 text-xs font-bold text-error">
                    <.icon name="hero-exclamation-triangle" class="size-3.5" />
                    Itens excedem a transação em {format_currency(Decimal.abs(@summary.remaining))}
                  </span>
                <% true -> %>
                  <span class="inline-flex items-center gap-1 rounded-full bg-warning/15 px-2.5 py-1 text-xs font-bold text-warning">
                    <.icon name="hero-clock" class="size-3.5" /> Falta detalhar
                  </span>
              <% end %>
            </span>
          </span>
        </div>
      </div>
    </section>
    """
  end

  attr :form, :any, required: true
  attr :mode, :atom, required: true
  attr :categories, :list, required: true
  attr :amount_input, :string, required: true
  attr :amount_kind, :atom, required: true
  attr :amount_error, :any, required: true
  attr :myself, :any, required: true

  defp item_form(assigns) do
    ~H"""
    <.form
      :let={f}
      for={@form}
      id="transaction-item-form"
      phx-target={@myself}
      phx-change="validate_item"
      phx-submit="save_item"
      class="space-y-3 rounded-xl border border-primary/40 bg-base-100 p-3"
    >
      <p class="text-xs font-black uppercase tracking-wider text-primary">
        {if @mode == :edit, do: "Editar item", else: "Novo item"}
      </p>

      <div class="grid grid-cols-1 gap-3 sm:grid-cols-[1fr_11rem]">
        <div>
          <.input
            field={f[:description]}
            type="text"
            label="Descrição"
            autocomplete="off"
            placeholder="Ex.: Fone Bluetooth"
          />
        </div>

        <div class="form-control w-full mb-4">
          <label class="label justify-between" for="item-amount-input">
            <span class="label-text font-bold">Valor (R$)</span>
            <span
              id="item-amount-hint"
              data-kind={@amount_kind}
              class={["text-xs font-bold", amount_text_class(@amount_kind)]}
            >
              {amount_hint(@amount_kind)}
            </span>
          </label>
          <input
            type="text"
            id="item-amount-input"
            name="item[amount]"
            phx-hook="MoneyMask"
            value={@amount_input}
            inputmode="decimal"
            autocomplete="off"
            placeholder="-80,00"
            class={[
              "input input-bordered w-full font-mono font-bold",
              amount_text_class(@amount_kind)
            ]}
          />
          <p :if={@amount_error} class="mt-1 flex gap-2 items-center text-xs text-error">
            <.icon name="hero-exclamation-circle" class="size-4" />
            {@amount_error}
          </p>
          <.error :for={msg <- amount_errors(@form, @amount_error)}>{msg}</.error>
        </div>
      </div>

      <div>
        <.input
          field={f[:category_id]}
          type="select"
          label="Categoria"
          options={Enum.map(@categories, &{Category.full_name(&1), &1.id})}
          prompt="(Sem categoria)"
        />
        <p class="-mt-2 text-[11px] text-base-content/60">
          Informativa: os relatórios continuam usando a categoria da transação.
        </p>
      </div>

      <p class="text-[11px] text-base-content/60">
        Use o mesmo sinal da transação (despesa com <b>-</b>, ex.: -80,00).
      </p>

      <div class="flex justify-end gap-2 border-t border-base-200 pt-3">
        <button
          type="button"
          phx-click="cancel_item"
          phx-target={@myself}
          class="btn btn-ghost btn-sm"
        >
          Cancelar
        </button>
        <button type="submit" class="btn btn-primary btn-sm">
          Salvar item
        </button>
      </div>
    </.form>
    """
  end
end
