defmodule CashLensWeb.ReactivateAccountModal do
  @moduledoc """
  Reusable confirmation modal prompting the user to reactivate one or more
  closed accounts whose balance became non-zero after a manual mutation.

  Parent LiveViews keep a `@reactivate_accounts` queue (via `queue/2`, `pop/2`,
  and `pop_head/1`) and handle:
    * `{:account_reactivated, updated_account}`
    * `{:account_reactivation_dismissed, account_id}`
    * `{:account_reactivation_error, message}`
  """

  use CashLensWeb, :live_component

  alias CashLens.Accounts
  alias Phoenix.Component

  @doc """
  Checks `account_ids` for closed accounts owned by the socket's `current_user`
  that currently have a non-zero balance, and appends any not already queued to
  `:reactivate_accounts`.
  """
  def queue(socket, account_ids) when is_list(account_ids) do
    existing = Map.get(socket.assigns, :reactivate_accounts, [])
    existing_ids = MapSet.new(existing, & &1.account.id)

    new_entries =
      socket.assigns.current_user
      |> Accounts.closed_with_nonzero_balance(account_ids)
      |> Enum.reject(&MapSet.member?(existing_ids, &1.account.id))

    Component.assign(socket, :reactivate_accounts, existing ++ new_entries)
  end

  @doc """
  Removes the entry for `account_id` from `:reactivate_accounts`.
  """
  def pop(socket, account_id) do
    remaining =
      socket.assigns
      |> Map.get(:reactivate_accounts, [])
      |> Enum.reject(&(&1.account.id == account_id))

    Component.assign(socket, :reactivate_accounts, remaining)
  end

  @doc """
  Drops the head entry from `:reactivate_accounts`.
  """
  def pop_head(socket) do
    remaining =
      case Map.get(socket.assigns, :reactivate_accounts, []) do
        [_head | tail] -> tail
        [] -> []
      end

    Component.assign(socket, :reactivate_accounts, remaining)
  end

  @impl true
  def update(%{entries: entries} = assigns, socket) do
    count = length(entries)
    prev_total = socket.assigns[:queue_total] || 0
    queue_total = if count > prev_total or count == 0, do: count, else: prev_total
    queue_index = if queue_total > 0, do: queue_total - count + 1, else: 0

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:queue_total, queue_total)
     |> assign(:queue_index, queue_index)}
  end

  @impl true
  def handle_event("confirm", _params, socket) do
    case socket.assigns.entries do
      [%{account: account} | _] ->
        case Accounts.reactivate_account(socket.assigns.current_user, account.id) do
          {:ok, updated_account} ->
            send(self(), {:account_reactivated, updated_account})

          {:error, _reason} ->
            send(self(), {:account_reactivation_error, "Não foi possível reativar a conta."})
        end

      [] ->
        :ok
    end

    {:noreply, socket}
  end

  @impl true
  def handle_event("dismiss", _params, socket) do
    case socket.assigns.entries do
      [%{account: account} | _] ->
        send(self(), {:account_reactivation_dismissed, account.id})

      [] ->
        :ok
    end

    {:noreply, socket}
  end

  @impl true
  def render(assigns) do
    entry = List.first(assigns.entries)
    assigns = assign(assigns, :entry, entry)

    ~H"""
    <div id={@id}>
      <.modal
        :if={@entry}
        id="reactivate-account-modal"
        show
        on_cancel={JS.push("dismiss", target: @myself)}
      >
        <div class="p-2 text-center">
          <div class="w-16 h-16 bg-warning/15 text-warning rounded-full flex items-center justify-center mx-auto mb-5">
            <.icon name="hero-arrow-path" class="size-8" />
          </div>

          <span
            :if={@queue_total > 1}
            id="reactivate-account-queue-badge"
            class="inline-block mb-2 px-2.5 py-0.5 rounded-full bg-base-200 text-base-content/70 text-[10px] font-black uppercase tracking-wider"
          >
            Conta {@queue_index} de {@queue_total}
          </span>

          <h2 class="text-2xl font-black mb-2">
            Reativar conta encerrada?
          </h2>

          <p class="text-sm text-base-content/70 mb-5 leading-relaxed">
            A conta <strong class="text-base-content">{@entry.account.name}</strong>
            <span :if={@entry.account.bank && @entry.account.bank != ""}>
              ({@entry.account.bank})
            </span>
            está encerrada, mas ficou com saldo de <strong class="font-mono text-base-content">{format_currency(@entry.balance)}</strong>.
          </p>

          <div class="bg-base-200/60 border border-base-300 rounded-2xl p-3.5 text-xs text-base-content/70 mb-7 text-left flex items-start gap-2.5">
            <.icon name="hero-information-circle" class="size-4 text-primary shrink-0 mt-0.5" />
            <span>
              Ao reativar, a conta voltará a ficar ativa e seus saldos mensais serão recalculados até o mês atual.
            </span>
          </div>

          <div class="flex flex-col sm:flex-row gap-3">
            <button
              type="button"
              phx-click="confirm"
              phx-target={@myself}
              data-modal-default
              class="btn btn-primary btn-lg flex-1 rounded-2xl"
            >
              Sim, Reativar Conta
            </button>
            <button
              type="button"
              phx-click="dismiss"
              phx-target={@myself}
              class="btn btn-ghost btn-lg flex-1 rounded-2xl"
            >
              Manter Encerrada
            </button>
          </div>
        </div>
      </.modal>
    </div>
    """
  end
end
