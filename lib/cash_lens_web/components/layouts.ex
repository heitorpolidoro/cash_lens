defmodule CashLensWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use CashLensWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @doc """
  The sidebar navigation, grouped in the four semantic domains of the app.

  Every entry points at a route that really exists in `CashLensWeb.Router` —
  a menu entry for a route that would 404 is worse than no entry at all.

  `match_prefix` marks entries that stay highlighted on their nested routes
  (e.g. `/accounts/new` keeps "Contas & Cartões" active). An entry without it
  is only ever active on an exact path match, which is what the dashboard
  needs so it does not light up on every screen.

  Every entry has a `badge` count, `0` for none. Only "Central de Importação"
  carries one: `pending_imports`, the possible duplicates still waiting for
  review (CL-102). The count is passed in, never queried here.
  """
  def nav_groups(today \\ Date.utc_today(), pending_imports \\ 0) do
    [
      %{
        title: "Visão Geral",
        items: [
          nav_item("Painel Principal", "/", "hero-home"),
          nav_item("Extrato Geral", "/transactions", "hero-list-bullet", "/transactions"),
          nav_item("Saldos Contábeis", "/balances", "hero-banknotes", "/balances"),
          nav_item(
            "Fechamento & Comparativo",
            "/months/#{today.year}/#{today.month}",
            "hero-calendar-days",
            "/months"
          )
        ]
      },
      %{
        title: "Conciliação & Importação",
        items: [
          nav_item("Faturas de Cartão", "/statements", "hero-credit-card", "/statements"),
          nav_item("Transferências", "/transfers", "hero-arrows-right-left", "/transfers"),
          nav_item("Reembolsos", "/reimbursements", "hero-receipt-refund", "/reimbursements"),
          "Central de Importação"
          |> nav_item("/imports", "hero-arrow-down-tray", "/imports")
          |> Map.put(:badge, pending_imports)
        ]
      },
      %{
        title: "Planejamento",
        items: [
          nav_item("Contas Parceladas", "/installments", "hero-squares-2x2", "/installments"),
          nav_item("Previsão de Caixa", "/forecast", "hero-arrow-trending-up", "/forecast")
        ]
      },
      %{
        title: "Cadastros & Sistema",
        items: [
          nav_item("Contas & Cartões", "/accounts", "hero-building-office-2", "/accounts"),
          nav_item("Categorias", "/categories", "hero-tag", "/categories"),
          nav_item(
            "Contas Recorrentes",
            "/recurring_items",
            "hero-arrow-path-rounded-square",
            "/recurring_items"
          ),
          nav_item(
            "Automações & Regras",
            "/automation",
            "hero-adjustments-horizontal",
            "/automation"
          ),
          nav_item("Banco de Dados", "/admin/db", "hero-circle-stack", "/admin/db"),
          nav_item("Minha Conta", "/account", "hero-user-circle", "/account")
        ]
      }
    ]
  end

  defp nav_item(label, path, icon, match_prefix \\ nil),
    do: %{label: label, path: path, icon: icon, match_prefix: match_prefix, badge: 0}

  @doc """
  The number of possible duplicates waiting for review, as assigned by
  `CashLensWeb.PendingImportCount` (LiveViews), `CashLensWeb.Plugs.PendingImportCount`
  (controller renders) or the `/imports` LiveView itself; `0` when unset.
  """
  def pending_import_count(assigns) do
    case assigns[:pending_import_count] do
      count when is_integer(count) and count > 0 -> count
      _ -> 0
    end
  end

  @doc "The text a nav badge shows: the count, capped at `99+`."
  def badge_text(count) when count > 99, do: "99+"
  def badge_text(count), do: Integer.to_string(count)

  @doc """
  The path the layout should consider "current".

  LiveViews get it from the `:current_path` assign set by
  `CashLensWeb.ActivePath`; plain controller renders fall back to the conn.
  """
  def current_path(assigns) do
    cond do
      is_binary(assigns[:current_path]) -> assigns[:current_path]
      match?(%Plug.Conn{}, assigns[:conn]) -> assigns.conn.request_path
      true -> nil
    end
  end

  @doc """
  The financial assistant panel (`CashLensWeb.AssistantPanelLive`), rendered
  from the LiveView's `socket` on live screens — sticky, so live navigation
  keeps it — and from the `conn` on controller renders (the dashboard,
  `/account`).

  A LiveView rendered from a conn gets a generated element id, so there it sits
  in a `#assistant-panel` wrapper; from a socket the LiveView's own element is
  `#assistant-panel`.
  """
  attr :socket, :any, default: nil
  attr :conn, :any, default: nil

  def assistant_panel(%{socket: %Phoenix.LiveView.Socket{}} = assigns) do
    ~H"""
    {live_render(@socket, CashLensWeb.AssistantPanelLive, id: "assistant-panel", sticky: true)}
    """
  end

  def assistant_panel(%{conn: %Plug.Conn{}} = assigns) do
    ~H"""
    <div id="assistant-panel">{live_render(@conn, CashLensWeb.AssistantPanelLive)}</div>
    """
  end

  def assistant_panel(assigns), do: ~H""

  @doc """
  Where the global "Nova Transação" button points from the current screen.

  A screen about a single account -- a statement, an account's own page -- sets
  `:new_transaction_account_id`, and the form then opens with that account
  already chosen. Typing the card again was the most common first step of every
  charge entered by hand, and getting it wrong files the charge on the bank
  account instead.
  """
  def new_transaction_path(assigns) do
    case assigns[:new_transaction_account_id] do
      nil -> ~p"/transactions/new"
      id -> ~p"/transactions/new?for_account=#{id}"
    end
  end

  @doc """
  Whether a nav item should be rendered as the active route.
  """
  def nav_active?(_item, nil), do: false

  def nav_active?(item, current_path) do
    item.path == current_path or
      (is_binary(item.match_prefix) and
         (item.match_prefix == current_path or
            String.starts_with?(current_path, item.match_prefix <> "/")))
  end

  @doc """
  The `{group title, screen label}` breadcrumb for the current path, or `nil`
  when the path is not one of the mapped screens.
  """
  def nav_breadcrumb(current_path, today \\ Date.utc_today()) do
    Enum.find_value(nav_groups(today), fn group ->
      case Enum.find(group.items, &nav_active?(&1, current_path)) do
        nil -> nil
        item -> {group.title, item.label}
      end
    end)
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />
      <.flash kind={:success} flash={@flash} />
    </div>
    """
  end

  def theme_toggle(assigns) do
    ~H"""
    <div class="card relative flex flex-row items-center border-2 border-base-300 bg-base-300 rounded-full">
      <button
        class="flex p-2 cursor-pointer"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="light"
      >
        <.icon name="hero-sun-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
      <button
        class="flex p-2 cursor-pointer"
        phx-click={JS.dispatch("phx:set-theme")}
        data-phx-theme="dark"
      >
        <.icon name="hero-moon-micro" class="size-4 opacity-75 hover:opacity-100" />
      </button>
    </div>
    """
  end
end
