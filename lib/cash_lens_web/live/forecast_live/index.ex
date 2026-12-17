defmodule CashLensWeb.ForecastLive.Index do
  use CashLensWeb, :live_view
  use CashLensWeb.RlsScopedLive

  alias CashLens.Accounts
  alias CashLens.ExchangeRates
  alias CashLens.Forecast
  alias CashLens.Transactions.AmountInput
  alias CashLensWeb.BankruptcyCard

  import CashLensWeb.BankruptcyCard, only: [bankruptcy_card: 1]

  @ruler_days 90
  @horizon_days 365
  @not_found "Conta recorrente não encontrada."

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:modal_mode, nil)
     |> assign(:edit_item, nil)
     |> assign(:form_params, %{})
     |> assign(:form_error, nil)
     |> assign_sync_refresh()
     |> assign_projection()}
  end

  # The ruler (90 days), the minimum KPI (30 days) and the 12-month KPI are three
  # date slices of ONE projection. The windows are deliberately different: 30 days
  # is the short-term risk gauge, 90 days is the forward visibility of the ruler.
  defp sync_flash(%{created: 0, updated: 0, deactivated: 0}),
    do: "Histórico sincronizado: nada mudou."

  defp sync_flash(%{created: created, updated: updated, deactivated: deactivated}) do
    "Histórico sincronizado: #{created} incluídas, #{updated} atualizadas, " <>
      "#{deactivated} desativadas."
  end

  # This screen shows what a background sync changes, so it hands the flash hook
  # the way to rebuild itself (see CashLensWeb.RecurringSyncFlash).
  defp assign_sync_refresh(socket) do
    Phoenix.Component.assign(socket, :recurring_sync_refresh, &assign_projection/1)
  end

  defp assign_projection(socket) do
    user = socket.assigns.current_user
    today = Date.utc_today()

    items =
      Forecast.list_recurring_items(user)
      |> Enum.sort_by(&Forecast.next_occurrence_date(&1.day_of_month, today), Date)

    # The accounts are read here once so the starting balance's conversion note
    # (CL-113) names the same accounts the projection sums; the rates are read
    # with their quote dates and handed down as well.
    accounts = Accounts.list_accounts(user)

    cash_currencies =
      accounts
      |> Enum.reject(&(&1.is_credit_card or &1.is_order_ledger))
      |> Enum.map(& &1.currency)

    rate_details = ExchangeRates.rate_details_for(user, cash_currencies)

    projection =
      Forecast.project(user, @horizon_days, today,
        accounts: accounts,
        rates: ExchangeRates.rates_of(rate_details)
      )

    income_date = Forecast.next_income_date(projection)
    income_balance = Forecast.balance_on(projection, Date.add(income_date, -1))
    ruler_occurrences = Forecast.ruler_occurrences(projection, @ruler_days)

    socket
    |> assign(:today, today)
    |> assign(:items, items)
    |> assign(:projection, projection)
    |> assign(:cash_currencies, cash_currencies)
    |> assign(:rate_details, rate_details)
    |> assign(:ruler_occurrences, ruler_occurrences)
    |> assign(:critical_date, critical_date(ruler_occurrences))
    |> assign(BankruptcyCard.assigns_from(user, projection, @horizon_days, today))
    |> assign(:chart_points, chart_points(projection))
    |> assign(:income_date, income_date)
    |> assign(:income_balance, income_balance)
    |> assign(:candidate_categories, Forecast.list_categories_without_recurring_item(user))
    |> assign(:baseline_rate, Forecast.variable_baseline_rate(user))
  end

  defp critical_date([]), do: nil

  defp critical_date(occurrences) do
    occurrences
    |> Enum.min_by(& &1.balance_after, &(Decimal.compare(&1, &2) != :gt))
    |> Map.fetch!(:date)
  end

  @impl true
  def handle_event("sync_all", _params, socket) do
    result = Forecast.sync_all(socket.assigns.current_user)
    {:noreply, socket |> assign_projection() |> put_flash(:info, sync_flash(result))}
  end

  @impl true
  def handle_event("open_edit", %{"id" => id}, socket) do
    with_item(socket, id, fn item ->
      {:noreply,
       socket
       |> assign(:modal_mode, :edit)
       |> assign(:edit_item, item)
       |> assign(:form_error, nil)
       |> assign(:form_params, %{
         "label" => item.label,
         "day_of_month" => to_string(item.day_of_month),
         "amount" => AmountInput.to_input_value(item.amount)
       })}
    end)
  end

  @impl true
  def handle_event("open_new", _params, socket) do
    case socket.assigns.candidate_categories do
      [] ->
        {:noreply, socket}

      [first | _rest] ->
        {:noreply,
         socket
         |> assign(:modal_mode, :new)
         |> assign(:edit_item, nil)
         |> assign(:form_error, nil)
         |> assign(:form_params, %{
           "category_id" => first.id,
           "label" => first.name,
           "day_of_month" => "",
           "amount" => ""
         })}
    end
  end

  @impl true
  def handle_event("close_modal", _params, socket) do
    {:noreply, close_modal(socket)}
  end

  @impl true
  def handle_event("form_changed", params, socket) do
    {:noreply, assign(socket, :form_params, merge_form_params(socket, params))}
  end

  @impl true
  def handle_event("save_item", params, socket) do
    params = AmountInput.normalize_params(params, ["amount"])

    socket
    |> assign(:form_params, merge_form_params(socket, params))
    |> persist_item(socket.assigns.edit_item, params)
  end

  @impl true
  def handle_event("resync_item", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with_item(socket, id, fn item ->
      case Forecast.resync_item(user, item) do
        {:ok, _} ->
          {:noreply, socket |> close_modal() |> assign_projection()}

        {:error, :not_found} ->
          {:noreply, put_flash(socket, :error, @not_found)}

        {:error, :insufficient_history} ->
          {:noreply, assign(socket, :form_error, "Histórico insuficiente para ressincronizar.")}

        {:error, :no_recent_occurrence} ->
          {:noreply,
           assign(
             socket,
             :form_error,
             "Sem ocorrência desde antes do mês passado: não dá para ressincronizar uma conta que parou de aparecer."
           )}
      end
    end)
  end

  @impl true
  def handle_event("toggle_salary", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with_item(socket, id, fn item ->
      if item.is_salary,
        do: Forecast.unset_salary(user, item),
        else: Forecast.set_as_salary(user, item)

      {:noreply, assign_projection(socket)}
    end)
  end

  @impl true
  def handle_event("toggle_active", %{"id" => id}, socket) do
    user = socket.assigns.current_user

    with_item(socket, id, fn item ->
      {:ok, _} = Forecast.toggle_active(user, item)
      {:noreply, assign_projection(socket)}
    end)
  end

  # A forged or stale id is answered with a flash, never a crash and never a
  # write: the item has to be one of the logged-in user's.
  defp with_item(socket, id, fun) do
    case Forecast.fetch_recurring_item(socket.assigns.current_user, id) do
      {:ok, item} -> fun.(item)
      {:error, :not_found} -> {:noreply, put_flash(socket, :error, @not_found)}
    end
  end

  # An existing item goes through manual_update/2, which already forces
  # manually_edited. A new one must carry the same flag, or the next press of this
  # screen's own "Sincronizar Histórico" would overwrite the typed values.
  defp persist_item(socket, nil, params) do
    attrs = %{
      "category_id" => params["category_id"],
      "label" => params["label"],
      "day_of_month" => params["day_of_month"],
      "amount" => params["amount"],
      "manually_edited" => true
    }

    case Forecast.create_recurring_item(socket.assigns.current_user, attrs) do
      {:ok, _item} -> {:noreply, socket |> close_modal() |> assign_projection()}
      {:error, _changeset} -> {:noreply, assign(socket, :form_error, "Valores inválidos.")}
    end
  end

  defp persist_item(socket, item, params) do
    attrs = %{
      "day_of_month" => params["day_of_month"],
      "amount" => params["amount"],
      "is_salary" => Map.has_key?(params, "is_salary")
    }

    case Forecast.manual_update(socket.assigns.current_user, item, attrs) do
      {:ok, _} -> {:noreply, socket |> close_modal() |> assign_projection()}
      {:error, :not_found} -> {:noreply, socket |> close_modal() |> put_flash(:error, @not_found)}
      {:error, _changeset} -> {:noreply, assign(socket, :form_error, "Valores inválidos.")}
    end
  end

  defp close_modal(socket) do
    socket
    |> assign(:modal_mode, nil)
    |> assign(:edit_item, nil)
    |> assign(:form_error, nil)
    |> assign(:form_params, %{})
  end

  # Picking another category re-fills the label with its name; typing in any other
  # field leaves the label alone.
  defp merge_form_params(socket, params) do
    previous = socket.assigns.form_params
    merged = Map.merge(previous, Map.take(params, ~w(category_id label day_of_month amount)))

    if (socket.assigns.modal_mode == :new and params["category_id"]) &&
         params["category_id"] != previous["category_id"] do
      Map.put(merged, "label", category_name(socket, params["category_id"]))
    else
      merged
    end
  end

  defp category_name(socket, category_id) do
    socket.assigns.candidate_categories
    |> Enum.find(&(&1.id == category_id))
    |> case do
      # coveralls-ignore-next-line — defensive: the select only offers candidate categories.
      nil -> ""
      category -> category.name
    end
  end

  defp field(assigns_params, key), do: Map.get(assigns_params, key, "")

  defp signed_amount(amount) do
    if Decimal.positive?(amount) do
      "+ #{format_currency(amount)}"
    else
      format_currency(amount)
    end
  end

  defp amount_class(amount) do
    if Decimal.positive?(amount), do: "text-success", else: "text-error"
  end

  defp ruler_date(%Date{} = date, today) do
    label = "#{String.pad_leading(to_string(date.day), 2, "0")} #{month_abbrev(date.month)}"

    case Date.diff(date, today) do
      0 -> "#{label} (Hoje)"
      1 -> "#{label} (Amanhã)"
      _ -> label
    end
  end

  defp month_abbrev(month), do: month |> month_label() |> String.capitalize()

  defp end_month(%Date{} = date), do: Calendar.strftime(date, "%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-6 space-y-8 max-w-7xl mx-auto">
      <div class="flex flex-col md:flex-row md:items-center justify-between gap-4 pb-2 border-b border-base-300">
        <div>
          <h1 class="text-2xl font-black uppercase tracking-tight">
            Previsão de Fluxo de Caixa & Liquidez
          </h1>
          <p class="text-xs opacity-50 mt-1">
            Projeção do saldo disponível em contas correntes com base nos lançamentos recorrentes cadastrados.
          </p>
        </div>
        <div class="flex items-center gap-4 shrink-0">
          <div id="forecast-starting-balance" class="text-right">
            <div class="flex items-center gap-2">
              <span class="text-xs opacity-60 font-medium">Saldo Atual em Contas:</span>
              <strong class="text-base font-black">
                {format_currency(@projection.starting_balance)}
              </strong>
            </div>
            <.conversion_note_line
              currencies={@cash_currencies}
              rates={@rate_details}
              class="block"
            />
          </div>
          <%!--
            The sync runs by itself after every import now, so the button is a
            manual re-run, not the only way in. It no longer needs a paragraph
            explaining when to press it.
          --%>
          <button
            phx-click="sync_all"
            class="btn btn-sm btn-outline rounded-xl font-bold shrink-0 gap-1.5"
          >
            <.icon name="hero-arrow-path" class="size-4" /> Sincronizar Histórico
          </button>
        </div>
      </div>

      <%!-- Three projection KPIs. No record count is displayed on this screen. --%>
      <div class="grid grid-cols-1 md:grid-cols-2 gap-4">
        <div
          class="card bg-base-100 border border-base-300 shadow-sm rounded-2xl p-5"
          data-role="kpi-pre-salary"
        >
          <span class="text-[11px] font-black uppercase tracking-wider opacity-50">
            Saldo Pré-Salário
          </span>
          <div class="flex items-baseline justify-between mt-1">
            <span class={[
              "text-2xl font-black",
              if(Decimal.negative?(@income_balance), do: "text-error", else: "text-primary")
            ]}>
              {format_currency(@income_balance)}
            </span>
          </div>
          <span class="text-[11px] opacity-60 font-medium mt-1 block">
            Projetado para {format_date(Date.add(@income_date, -1))}, véspera do salário ({format_date(
              @income_date
            )})
          </span>
        </div>

        <.bankruptcy_card
          bankruptcy={@bankruptcy}
          trough={@trough}
          volatility={@volatility}
          final_balance={@final_balance}
          shortfall={@shortfall}
          salary_marked?={@salary_marked?}
        />
      </div>

      <%!--
        The daily curve over the whole 12-month horizon. The ruler below it
        details the next 90 days event by event; this is the shape those events
        add up to, and where the balance crosses zero.
      --%>
      <div
        class="card bg-base-100 border border-base-300 shadow-sm rounded-2xl p-6 space-y-4"
        data-role="balance-chart"
      >
        <div>
          <h2 class="text-xs font-black uppercase tracking-wider">
            Saldo Projetado Dia a Dia (12 Meses)
          </h2>
          <p class="text-[11px] opacity-50 mt-0.5">
            {cond do
              @bankruptcy.date ->
                "A curva cruza zero em #{format_date(@bankruptcy.date)}"

              @trough ->
                "A curva não cruza zero; o ponto mais baixo é " <>
                  "#{format_currency(@trough.balance)} em #{format_date(@trough.date)}"

              true ->
                "A curva não cruza zero no horizonte"
            end}
          </p>
        </div>
        <div class="w-full h-64">
          <canvas
            id="forecast-balance-chart"
            phx-hook="ForecastChart"
            phx-update="ignore"
            data-points={@chart_points}
            data-zero-date={@bankruptcy.date && Date.to_iso8601(@bankruptcy.date)}
            data-trough-date={@trough && Date.to_iso8601(@trough.date)}
          >
          </canvas>
        </div>
      </div>

      <%!-- Liquidity ruler: one single horizontally scrollable row --%>
      <div
        class="card bg-base-100 border border-base-300 shadow-sm rounded-2xl p-6 space-y-4 overflow-hidden"
        data-role="ruler"
      >
        <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
          <div>
            <h2 class="text-xs font-black uppercase tracking-wider">
              Régua Temporal de Liquidez (Próximos 90 Dias)
            </h2>
            <p class="text-xs opacity-50">
              Acompanhe dia a dia o impacto dos vencimentos recorrentes, das faturas de cartão e das recorrências temporárias no saldo em conta. Role para o lado para ver mais adiante.
            </p>
            <p class="text-[11px] opacity-50 mt-1">
              <strong>Recorrência temporária</strong>: financiamento ou consórcio pago fora do cartão — tem fim conhecido e mostra a posição da parcela. Parcelas de cartão não aparecem aqui: elas já estão dentro da fatura.
            </p>
            <div
              :if={@baseline_rate}
              class="text-[11px] opacity-60 mt-2 rounded-xl bg-base-200/60 px-3 py-2 space-y-1"
              data-role="baseline-note"
            >
              <p>
                Os saldos abaixo já descontam uma média de gasto variável de <strong>{format_currency(@baseline_rate.monthly)}/mês</strong>. É uma estimativa, não um lançamento: por isso não aparece como evento na régua.
              </p>
              <p class="font-mono" data-role="baseline-math">
                {format_currency(@baseline_rate.total)} ÷ {@baseline_rate.days} dias =
                <strong>{format_currency(@baseline_rate.daily)}/dia</strong>
                × 30 = {format_currency(@baseline_rate.monthly)}/mês
              </p>
              <p>
                Soma de tudo que saiu das contas-correntes entre {format_date(@baseline_rate.since)} e {format_date(
                  @baseline_rate.until
                )} fora o que já está modelado aqui: contas fixas, faturas de cartão e transferências entre as suas contas.
              </p>
            </div>
          </div>
          <span class="text-xs font-semibold opacity-50">Ordenado por data de liquidação</span>
        </div>

        <div class="relative pt-2 pb-2 min-w-0">
          <div
            class="flex flex-nowrap items-stretch gap-3 overflow-x-auto pb-3"
            data-role="ruler-strip"
          >
            <div
              :for={occ <- @ruler_occurrences}
              data-role="ruler-event"
              class={[
                "w-[198px] shrink-0 rounded-2xl border p-3 space-y-2 flex flex-col",
                ruler_card_class(occ, @critical_date)
              ]}
            >
              <%!-- 1. date --%>
              <div class="flex items-center justify-between">
                <span class="text-xs font-black">{ruler_date(occ.date, @today)}</span>
                <span class={[
                  "w-2.5 h-2.5 rounded-full",
                  if(Decimal.positive?(occ.item.amount), do: "bg-success", else: "bg-error")
                ]}>
                </span>
              </div>

              <div class="space-y-0.5">
                <%!-- 2. reason, carrying the variant marker --%>
                <div class="flex items-center gap-1.5">
                  <.icon
                    :if={Map.get(occ, :origin)}
                    name="hero-credit-card"
                    class="size-3.5 text-secondary shrink-0"
                  />
                  <.icon
                    :if={Map.get(occ, :commitment)}
                    name="hero-clock"
                    class="size-3.5 text-info shrink-0"
                  />
                  <span class="text-xs font-bold truncate" title={occ.item.label}>
                    {occ.item.label}
                  </span>
                </div>
                <span
                  :if={Map.get(occ, :origin)}
                  class="badge badge-sm badge-secondary text-[10px] font-black"
                >
                  Fatura de cartão
                </span>
                <span
                  :if={Map.get(occ, :commitment)}
                  class="badge badge-sm badge-info text-[10px] font-black"
                >
                  Recorrência temporária
                </span>
                <span
                  :if={occ.item.is_salary}
                  class="badge badge-sm badge-success text-[10px] font-black"
                >
                  Salário
                </span>

                <%!-- 3. the event's own amount --%>
                <span
                  data-role="ruler-amount"
                  class={["block text-xs font-bold font-mono", amount_class(occ.item.amount)]}
                >
                  {signed_amount(occ.item.amount)}
                </span>

                <%!-- Installment disclosure, right under the amount it qualifies --%>
                <.installment_disclosure
                  :if={disclose_installments?(occ)}
                  total={occ.installment_total}
                  groups={occ.installment_groups}
                />

                <.commitment_detail :if={Map.get(occ, :commitment)} commitment={occ.commitment} />

                <span
                  :if={occ.date == @critical_date}
                  class="badge badge-sm badge-warning text-[10px] font-black"
                >
                  Ponto crítico
                </span>
              </div>

              <%!--
                4. and 5. the "Saldo após" label and the dominant running balance.
                `mt-auto` pins it to the card's floor, so the balances line up
                across a strip whose cards carry different numbers of badges.
              --%>
              <div class="mt-auto pt-2 border-t border-base-300/60">
                <span class="block text-[10px] font-bold uppercase tracking-wider opacity-50">
                  Saldo após
                </span>
                <strong
                  data-role="ruler-balance"
                  class="block text-lg font-black leading-tight font-mono"
                >
                  {format_currency(occ.balance_after)}
                </strong>
              </div>
            </div>

            <div :if={@ruler_occurrences == []} class="py-8 opacity-50 text-xs italic">
              Nenhum lançamento previsto nos próximos 90 dias.
            </div>
          </div>
        </div>
      </div>

      <%!-- Registered recurring items. No count is rendered next to the heading. --%>
      <div class="space-y-4">
        <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-2">
          <h2 class="text-xs font-black uppercase tracking-wider" data-role="items-heading">
            Lançamentos Recorrentes Cadastrados
          </h2>
          <div class="flex items-center gap-3 flex-wrap">
            <span :if={@candidate_categories == []} class="text-xs opacity-60">
              Todas as categorias já possuem um lançamento recorrente
            </span>
            <span :if={@candidate_categories != []} class="text-xs opacity-60">
              Detectados a partir do histórico ou criados manualmente.
            </span>
            <button
              phx-click="open_new"
              disabled={@candidate_categories == []}
              class="btn btn-sm btn-primary rounded-xl font-bold gap-1.5"
            >
              <.icon name="hero-plus" class="size-4" /> Novo Item Recorrente
            </button>
          </div>
        </div>

        <div
          class="bg-base-100 border border-base-300 rounded-2xl shadow-sm overflow-hidden divide-y divide-base-200"
          data-role="items-list"
        >
          <div
            :for={item <- @items}
            data-role="recurring-item"
            class={[
              "p-4 flex flex-col sm:flex-row sm:items-center justify-between gap-4",
              !item.active && "opacity-40"
            ]}
          >
            <div class="flex items-center gap-4">
              <div class={[
                "w-10 h-10 rounded-xl font-black text-xs flex flex-col items-center justify-center leading-none",
                if(Decimal.positive?(item.amount),
                  do: "bg-success/10 text-success",
                  else: "bg-error/10 text-error"
                )
              ]}>
                <span class="text-[9px] uppercase font-bold opacity-75">Dia</span>
                <span class="text-sm font-extrabold">{item.day_of_month}</span>
              </div>
              <div>
                <div class="flex items-center gap-2 flex-wrap">
                  <span class="text-sm font-bold">{item.label}</span>
                  <span
                    :if={item.is_salary}
                    class="badge badge-sm badge-success text-[10px] font-black"
                  >
                    Salário Principal
                  </span>
                  <span :if={item.manually_edited} class="badge badge-sm badge-ghost text-[10px]">
                    Manual
                  </span>
                </div>
                <span class="text-xs opacity-50">
                  {if item.active, do: "Ativo", else: "Inativo"}
                </span>
              </div>
            </div>

            <div class="flex items-center gap-4 self-end sm:self-center">
              <span class={["text-sm font-black font-mono", amount_class(item.amount)]}>
                {signed_amount(item.amount)}
              </span>
              <div class="flex items-center gap-1">
                <button
                  phx-click="toggle_salary"
                  phx-value-id={item.id}
                  class="btn btn-ghost btn-xs p-1"
                  aria-label="Marcar como salário principal"
                >
                  <.icon
                    name="hero-banknotes"
                    class={["size-4", if(item.is_salary, do: "text-success", else: "opacity-40")]}
                  />
                </button>
                <button
                  phx-click="open_edit"
                  phx-value-id={item.id}
                  class="btn btn-ghost btn-xs p-1"
                  aria-label="Editar"
                >
                  <.icon name="hero-pencil" class="size-4" />
                </button>
                <button
                  phx-click="toggle_active"
                  phx-value-id={item.id}
                  class="btn btn-ghost btn-xs p-1"
                  aria-label={if item.active, do: "Desativar", else: "Ativar"}
                >
                  <.icon
                    name={if item.active, do: "hero-check-circle", else: "hero-x-circle"}
                    class={["size-5", if(item.active, do: "text-success", else: "opacity-40")]}
                  />
                </button>
              </div>
            </div>
          </div>

          <div :if={@items == []} class="text-center py-10 opacity-50 text-xs italic">
            Nenhum lançamento recorrente cadastrado.
          </div>
        </div>
      </div>
    </div>

    <.modal :if={@modal_mode} id="item-modal" show on_cancel={JS.push("close_modal")}>
      <div class="p-2">
        <div class="mb-6">
          <h2 class="text-xl font-black uppercase tracking-tight">
            {if @modal_mode == :new, do: "Novo Item Recorrente", else: @edit_item.label}
          </h2>
          <p class="text-xs opacity-50 mt-0.5">
            {if @modal_mode == :new,
              do:
                "Informe a categoria, o dia habitual e o valor. O item fica fora da sincronização com o histórico.",
              else: "Ajuste o valor estimado e o dia habitual de liquidação."}
          </p>
        </div>

        <p :if={@form_error} class="alert alert-error text-xs font-bold mb-4">{@form_error}</p>

        <form phx-submit="save_item" phx-change="form_changed" class="space-y-4">
          <div :if={@modal_mode == :new} class="form-control">
            <label class="label">
              <span class="label-text font-semibold text-xs opacity-75">Categoria</span>
            </label>
            <select
              name="category_id"
              class="select select-bordered w-full rounded-2xl bg-base-200 border-none"
            >
              <option
                :for={category <- @candidate_categories}
                value={category.id}
                selected={category.id == field(@form_params, "category_id")}
              >
                {category.name}
              </option>
            </select>
            <span class="text-[11px] opacity-50 mt-1">
              Cada categoria admite um único lançamento recorrente.
            </span>
          </div>

          <div :if={@modal_mode == :new} class="form-control">
            <label class="label">
              <span class="label-text font-semibold text-xs opacity-75">Descrição</span>
            </label>
            <input
              type="text"
              name="label"
              value={field(@form_params, "label")}
              class="input input-bordered w-full rounded-2xl bg-base-200 border-none"
              required
            />
          </div>

          <div class="form-control">
            <label class="label">
              <span class="label-text font-semibold text-xs opacity-75">Dia do Mês (1-31)</span>
            </label>
            <input
              type="number"
              name="day_of_month"
              min="1"
              max="31"
              value={field(@form_params, "day_of_month")}
              class="input input-bordered w-full rounded-2xl bg-base-200 border-none"
              required
            />
          </div>

          <div class="form-control">
            <label class="label">
              <span class="label-text font-semibold text-xs opacity-75">Valor Médio (R$)</span>
              <span class="label-text-alt opacity-50 text-[10px]">
                positivo = receita, negativo = despesa
              </span>
            </label>
            <input
              type="text"
              inputmode="decimal"
              phx-hook="MoneyMask"
              id="forecast-item-amount"
              name="amount"
              value={money_input_value(field(@form_params, "amount"))}
              class="input input-bordered w-full rounded-2xl bg-base-200 border-none font-mono font-bold"
              required
            />
          </div>

          <%!-- The salary marker is global (it clears every other row), so it is only
                offered on an existing item, never at creation. --%>
          <div :if={@modal_mode == :edit} class="form-control">
            <label class="label cursor-pointer justify-start gap-3 p-0 pt-2">
              <input
                type="checkbox"
                name="is_salary"
                checked={@edit_item.is_salary}
                class="checkbox checkbox-primary checkbox-md rounded-lg"
              />
              <span class="label-text text-xs font-semibold opacity-75">
                Marcar como Salário Principal
              </span>
            </label>
          </div>

          <div class="flex flex-col sm:flex-row gap-3 pt-4">
            <button type="submit" class="btn btn-primary btn-md rounded-2xl font-black flex-1">
              Salvar
            </button>
            <button
              type="button"
              phx-click="close_modal"
              class="btn btn-ghost btn-md rounded-2xl flex-1"
            >
              Cancelar
            </button>
          </div>
        </form>

        <button
          :if={@modal_mode == :edit}
          phx-click="resync_item"
          phx-value-id={@edit_item.id}
          class="btn btn-outline btn-md w-full rounded-2xl font-bold gap-2 mt-6"
        >
          <.icon name="hero-arrow-path" class="size-4" /> Ressincronizar com Histórico
        </button>
      </div>
    </.modal>
    """
  end

  attr :commitment, :map, required: true

  defp commitment_detail(assigns) do
    ~H"""
    <span class="block text-[10px] font-semibold text-info">
      Parcela {@commitment.parcel_number}/{@commitment.installments}
      <%= if @commitment.parcel_number == @commitment.installments do %>
        • encerra o compromisso
      <% else %>
        • termina em {end_month(@commitment.ends_on)}
      <% end %>
    </span>
    <span
      :if={@commitment.parcel_number == @commitment.installments}
      class="badge badge-sm badge-success text-[10px] font-black"
    >
      Última parcela
    </span>
    """
  end

  attr :total, :any, required: true
  attr :groups, :list, required: true

  defp installment_disclosure(assigns) do
    ~H"""
    <details class="text-[11px]">
      <summary class="cursor-pointer text-secondary font-semibold">
        dos quais {format_currency(@total)} são parcelas
      </summary>
      <div class="rounded-xl bg-base-200/60 border border-base-300 px-2 py-1 mt-1 divide-y divide-base-300">
        <div :for={group <- @groups} class="flex items-start justify-between gap-2 py-1">
          <div class="min-w-0">
            <span class="block text-[11px] font-bold truncate">{group.description}</span>
            <span :if={group.parcel_number} class="block text-[10px] opacity-60">
              Parcela {group.parcel_number}/{group.installments}
            </span>
          </div>
          <span class="text-[11px] font-black text-error whitespace-nowrap">
            {format_currency(group.parcel_value)}
          </span>
        </div>
      </div>
    </details>
    """
  end

  # Only an :estimado bill discloses installments: a :boleto is a real imported
  # statement and no breakdown is computed for it.
  defp disclose_installments?(occ) do
    Map.get(occ, :origin) == :estimado and Decimal.positive?(occ.installment_total)
  end

  # How close the projection puts us to running out of money, over the whole
  # 12-month horizon.
  #
  # The thresholds are inclusive at their lower end: 120 days away is already
  # `:near`, not `:distant`, because "more than 120 days" does not include 120;
  # 60 days is `:near` for the same reason. A date that is today or past (the
  # balance is already at or below zero) yields a non-positive difference and
  # lands in `:critical`.
  # Chart.js reads plain numbers, so the Decimal balances are rendered as
  # strings and parsed client-side -- `Decimal.to_float/1` here would round the
  # cents of a large balance before they ever reach the chart.
  defp chart_points(projection) do
    projection
    |> Forecast.daily_balances(@horizon_days)
    |> Enum.map(&%{date: Date.to_iso8601(&1.date), balance: Decimal.to_string(&1.balance)})
    |> Jason.encode!()
  end

  defp ruler_card_class(occ, critical_date) do
    cond do
      occ.date == critical_date -> "border-warning bg-warning/10"
      Map.get(occ, :origin) -> "border-secondary/30 bg-secondary/5"
      Map.get(occ, :commitment) -> "border-info/30 bg-info/5"
      Decimal.positive?(occ.item.amount) -> "border-success/30 bg-success/5"
      true -> "border-base-300 bg-base-200/40"
    end
  end
end
