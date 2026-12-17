defmodule CashLensWeb.BalanceLive.Index do
  use CashLensWeb, :live_view

  alias CashLens.Accounting.BalanceAdjuster
  alias CashLens.Accounts
  alias CashLens.Transactions.AmountInput
  alias CashLensWeb.BalanceLive.BalanceData
  alias CashLensWeb.ReactivateAccountModal

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-6 space-y-6">
      <.header>
        Histórico de Saldos
        <:subtitle>
          Fechamento contábil e conciliação mês a mês por conta.
        </:subtitle>
      </.header>

      <div id="balance-filters" class="bg-base-100 rounded-2xl border border-base-300 p-4 shadow-sm">
        <form id="filter-form" phx-change="filter">
          <div class="grid grid-cols-1 sm:grid-cols-4 gap-4 items-end">
            <div class="flex flex-col gap-1">
              <label class="text-xs font-bold uppercase tracking-wider opacity-60">Ano</label>
              <select name="year" class="select select-bordered select-sm w-full">
                <option value="">Todos os anos</option>
                <option
                  :for={year <- year_options()}
                  value={year}
                  selected={@filters["year"] == to_string(year)}
                >
                  {year}
                </option>
              </select>
            </div>

            <div class="flex flex-col gap-1">
              <label class="text-xs font-bold uppercase tracking-wider opacity-60">Mês</label>
              <select name="month" class="select select-bordered select-sm w-full">
                <option value="">Todos os meses</option>
                <option
                  :for={{name, num} <- month_options()}
                  value={num}
                  selected={@filters["month"] == to_string(num)}
                >
                  {name}
                </option>
              </select>
            </div>

            <div class="flex flex-col gap-1">
              <label class="text-xs font-bold uppercase tracking-wider opacity-60">Conta</label>
              <select name="account_id" class="select select-bordered select-sm w-full">
                <option value="">Todas as contas</option>
                <option
                  :for={account <- @accounts}
                  value={account.id}
                  selected={@filters["account_id"] == to_string(account.id)}
                >
                  {account_label(account)}
                </option>
              </select>
            </div>

            <button type="button" phx-click="clear_filters" class="btn btn-ghost btn-sm rounded-xl">
              Limpar Filtros
            </button>
          </div>
        </form>
      </div>

      <p class="text-xs opacity-60 px-1">
        Clique em qualquer linha para abrir o extrato da conta. Clique no lápis para ajustar o saldo
        final sem abrir o extrato.
      </p>

      <.balance_group
        :if={@cash_balances != []}
        group="cash"
        title="Contas"
        icon="hero-banknotes"
        total_label="TOTAL EM CONTAS"
        total_noun="contas"
        entries={@cash_entries}
        totals={@totals.cash}
        currencies={Enum.map(@cash_balances, &BalanceData.currency/1)}
        rate_details={@rate_details}
      />

      <.balance_group
        :if={@card_balances != []}
        group="cards"
        title="Cartões de Crédito"
        icon="hero-credit-card"
        total_label="TOTAL EM CARTÕES"
        total_noun="cartões"
        entries={@card_entries}
        totals={@totals.cards}
        currencies={Enum.map(@card_balances, &BalanceData.currency/1)}
        rate_details={@rate_details}
      />

      <p
        :if={@cash_balances == [] and @card_balances == []}
        id="balances-empty"
        class="bg-base-100 rounded-2xl border border-base-300 shadow-sm p-6 text-center text-sm opacity-70"
      >
        Nenhum saldo encontrado para os filtros selecionados.
      </p>
    </div>

    <.modal
      :if={@adjust_modal}
      id="adjust-balance-modal"
      show
      on_cancel={JS.push("close_adjust")}
    >
      <div class="space-y-5">
        <div>
          <h2 class="text-2xl font-black">Ajustar Saldo Final</h2>
          <p class="text-sm opacity-60">
            {@adjust_modal.account_name} — {month_name(@adjust_modal.month)}/{@adjust_modal.year}
          </p>
        </div>

        <div class="grid grid-cols-2 gap-3 bg-base-200/60 rounded-2xl p-4 text-sm">
          <div>
            <span class="block text-xs opacity-60 font-semibold">Saldo Calculado Atual</span>
            <span class="font-extrabold">
              {format_currency(@adjust_modal.current_balance, @adjust_modal.currency)}
            </span>
          </div>
          <div>
            <span class="block text-xs opacity-60 font-semibold">Diferença a Lançar</span>
            <span class={["font-extrabold", difference_class(@adjust_diff)]}>
              {format_difference(@adjust_diff, @adjust_modal.currency)}
            </span>
          </div>
        </div>

        <.form
          for={@adjust_form}
          id="adjust-form"
          phx-change="validate_adjust"
          phx-submit="apply_adjust"
        >
          <label
            id="adjust-real-balance-label"
            class="flex items-center gap-2 text-xs font-bold uppercase tracking-wider mb-1.5"
          >
            <span class="opacity-70">Saldo Real no Banco (Extrato Oficial)</span>
            <span
              data-role="currency-badge"
              class="badge badge-ghost badge-sm text-[10px] font-black uppercase"
            >
              {@adjust_modal.currency}
            </span>
          </label>
          <input
            type="text"
            inputmode="decimal"
            phx-hook="MoneyMask"
            id="adjust-real-balance"
            name="adjust[real_balance]"
            value={money_input_value(@adjust_form.params["real_balance"])}
            class="input input-bordered w-full font-bold"
          />
          <p :if={@adjust_error} class="text-error text-xs mt-1">{@adjust_error}</p>

          <span class="block text-xs font-bold uppercase tracking-wider opacity-70 mt-5 mb-2">
            Tipo de Ajuste
          </span>

          <label class="flex items-start gap-3 p-3 rounded-2xl border border-base-300 cursor-pointer hover:bg-base-200/50">
            <input
              type="radio"
              name="adjust[adjust_type]"
              value="rendimento"
              checked={@adjust_form.params["adjust_type"] != "correcao"}
              class="radio radio-sm radio-primary mt-0.5"
            />
            <span>
              <span class="font-bold text-sm block">Rendimento do Mês</span>
              <span class="text-xs opacity-60 block">
                Cria uma transação de receita na categoria "Rendimentos" na data da última transação da
                conta no mês, com o valor da diferença.
              </span>
            </span>
          </label>

          <label class="flex items-start gap-3 p-3 mt-2 rounded-2xl border border-base-300 cursor-pointer hover:bg-base-200/50">
            <input
              type="radio"
              name="adjust[adjust_type]"
              value="correcao"
              checked={@adjust_form.params["adjust_type"] == "correcao"}
              class="radio radio-sm radio-primary mt-0.5"
            />
            <span>
              <span class="font-bold text-sm block">Correção de Saldo Inicial Histórico</span>
              <span class="text-xs opacity-60 block">
                Aplica a diferença no primeiro saldo de abertura desta conta e recalcula toda a
                cadeia histórica de meses.
              </span>
            </span>
          </label>

          <div class="flex gap-3 mt-6">
            <button type="submit" class="btn btn-primary flex-1 rounded-2xl">
              Aplicar Ajuste
            </button>
            <button
              type="button"
              phx-click="close_adjust"
              class="btn btn-ghost flex-1 rounded-2xl"
            >
              Cancelar
            </button>
          </div>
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
    """
  end

  attr :group, :string, required: true
  attr :title, :string, required: true
  attr :icon, :string, required: true
  attr :total_label, :string, required: true
  attr :total_noun, :string, required: true
  attr :entries, :list, required: true
  attr :totals, :map, required: true
  attr :currencies, :list, default: []
  attr :rate_details, :map, default: %{}

  # Renders one self-contained block: heading, the rows of the group and the
  # totals row that sums exactly those rows. Both groups share this markup so
  # the columns stay identical and aligned.
  defp balance_group(assigns) do
    ~H"""
    <div
      id={"balances-#{@group}"}
      class="bg-base-100 rounded-2xl border border-base-300 shadow-sm overflow-hidden"
    >
      <div class="flex items-center gap-2 px-4 pt-4 pb-2">
        <.icon name={@icon} class="size-4 opacity-60" />
        <h2 id={"balances-#{@group}-title"} class="font-black text-sm">{@title}</h2>
      </div>
      <div class="overflow-x-auto">
        <table class="table w-full text-xs">
          <thead class="bg-base-200/50">
            <tr>
              <th class="w-48">Conta</th>
              <th class="w-28">Período</th>
              <th class="text-right">Saldo Inicial</th>
              <th class="text-right text-success">Receitas</th>
              <th class="text-right text-error">Despesas</th>
              <th class="text-right text-info">Transf. Entrada</th>
              <th class="text-right text-warning">Transf. Saída</th>
              <th class="text-right font-black">Saldo Final</th>
              <th class="w-8"></th>
            </tr>
          </thead>
          <tbody id={"balances-#{@group}-rows"}>
            <%= for entry <- @entries do %>
              <%= case entry do %>
                <% {:single, balance} -> %>
                  <.balance_row balance={balance} rate_details={@rate_details} />
                <% {:group, group} -> %>
                  <.group_row group={group} />
                  <.balance_row
                    :for={balance <- group.members}
                    balance={balance}
                    rate_details={@rate_details}
                    indent
                  />
              <% end %>
            <% end %>
          </tbody>
          <tfoot class="bg-primary/5 border-t-2 border-base-300 font-black">
            <tr id={"balances-totals-#{@group}"}>
              <td class="uppercase tracking-wider text-[11px]">
                {@total_label} ({@totals.count} {@total_noun})
                <.conversion_note_line
                  currencies={@currencies}
                  rates={@rate_details}
                  class="block normal-case tracking-normal"
                />
              </td>
              <td></td>
              <td class="text-right">{format_currency(@totals.initial_balance)}</td>
              <td class="text-right text-success">{format_currency(@totals.income)}</td>
              <td class="text-right text-error">-{format_currency(@totals.expenses)}</td>
              <td class="text-right text-info">{format_currency(@totals.transfers_in)}</td>
              <td class="text-right text-warning">-{format_currency(@totals.transfers_out)}</td>
              <td class="text-right text-primary text-sm bg-primary/10">
                {format_currency(@totals.final_balance)}
              </td>
              <td></td>
            </tr>
          </tfoot>
        </table>
      </div>
    </div>
    """
  end

  attr :balance, :map, required: true
  attr :rate_details, :map, default: %{}
  attr :indent, :boolean, default: false

  # Every column in the row's own account currency (CL-113).
  defp balance_row(assigns) do
    assigns = assign(assigns, :currency, BalanceData.currency(assigns.balance))

    ~H"""
    <tr
      id={"balances-#{@balance.id}"}
      phx-click="open_statement"
      phx-value-account_id={@balance.account_id}
      phx-value-year={@balance.year}
      phx-value-month={@balance.month}
      class="hover group border-b border-base-200 cursor-pointer"
    >
      <td>
        <div class={["flex items-center gap-3", @indent && "pl-6"]}>
          <div class="avatar placeholder text-[10px]">
            <div class="w-8 rounded-full bg-base-300">
              <%= if @balance.account && @balance.account.icon && @balance.account.icon != "" do %>
                <img src={@balance.account.icon} />
              <% else %>
                <div class="flex items-center justify-center h-full w-full bg-primary text-primary-content font-bold uppercase">
                  {account_initials(@balance.account)}
                </div>
              <% end %>
            </div>
          </div>
          <span class="font-bold truncate max-w-[120px]">
            {if @balance.account, do: @balance.account.name, else: "Conta excluída"}
          </span>
          <.currency_badge currency={@currency} />
        </div>
      </td>
      <td class="font-semibold opacity-70">
        {month_abbreviation(@balance.month)} / {@balance.year}
      </td>
      <td class="text-right opacity-70">
        {format_currency(@balance.initial_balance, @currency)}
      </td>
      <td class="text-right text-success font-medium">
        {format_currency(@balance.income, @currency)}
      </td>
      <td class="text-right text-error font-medium">
        -{format_currency(@balance.expenses, @currency)}
      </td>
      <td class="text-right text-info/80">
        {format_transfer(@balance.transfers_in, @currency)}
      </td>
      <td class="text-right text-warning/80">
        {format_transfer(@balance.transfers_out, @currency)}
      </td>
      <td class="text-right font-black bg-base-200/30">
        <div class="flex items-center justify-end gap-2">
          <span>
            {format_currency(@balance.final_balance, @currency)}
            <.currency_caption
              amount={@balance.final_balance}
              currency={@currency}
              rates={@rate_details}
              kind={:short}
            />
          </span>
          <%!-- LiveView dispatches only the innermost phx-click binding, so this button
                        never triggers the row's "open_statement" navigation. --%>
          <button
            type="button"
            phx-click="open_adjust"
            phx-value-account_id={@balance.account_id}
            phx-value-year={@balance.year}
            phx-value-month={@balance.month}
            class="btn btn-ghost btn-xs px-1"
            title="Ajustar saldo desta conta"
          >
            <.icon name="hero-pencil" class="size-3.5" />
          </button>
        </div>
      </td>
      <td class="text-right opacity-30 group-hover:opacity-100">
        <.icon name="hero-chevron-right" class="size-4" />
      </td>
    </tr>
    """
  end

  attr :group, :map, required: true

  # The group's line: each column summed as it stands (internal transfers
  # included), no adjust button -- a group is not an account.
  defp group_row(assigns) do
    assigns = assign(assigns, :sums, BalanceData.totals(assigns.group.members))

    ~H"""
    <tr
      id={"balances-group-#{@group.main.account_id}-#{@group.main.year}-#{@group.main.month}"}
      class="border-b border-base-200 bg-base-200/40"
    >
      <td class="font-black truncate">{@group.name}</td>
      <td class="font-semibold opacity-70">
        {month_abbreviation(@group.main.month)} / {@group.main.year}
      </td>
      <td class="text-right opacity-70">{format_currency(@sums.initial_balance)}</td>
      <td class="text-right text-success font-medium">{format_currency(@sums.income)}</td>
      <td class="text-right text-error font-medium">-{format_currency(@sums.expenses)}</td>
      <td class="text-right text-info/80">{format_transfer(@sums.transfers_in)}</td>
      <td class="text-right text-warning/80">{format_transfer(@sums.transfers_out)}</td>
      <td class="text-right font-black bg-base-200/30">{format_currency(@sums.final_balance)}</td>
      <td></td>
    </tr>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Saldos")
     |> assign(:reactivate_accounts, [])
     |> assign(:accounts, Accounts.list_accounts(socket.assigns.current_user))
     |> close_adjust_modal()}
  end

  # The filters live in the URL, so a reload or a shared link shows the same
  # rows: they are read here and only here.
  @impl true
  def handle_params(params, _uri, socket) do
    filters = BalanceData.filters_from_params(params, Date.utc_today())

    {:noreply, socket |> assign(:filters, filters) |> load_balances(filters)}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply, patch_filters(socket, params)}
  end

  @impl true
  def handle_event("clear_filters", _params, socket) do
    {:noreply, patch_filters(socket, %{"account_id" => "", "month" => "", "year" => ""})}
  end

  @impl true
  def handle_event("open_statement", params, socket) do
    %{"account_id" => account_id, "year" => year, "month" => month} = params

    {:noreply,
     push_navigate(socket,
       to: ~p"/transactions?account_id=#{account_id}&year=#{year}&month=#{month}"
     )}
  end

  @impl true
  def handle_event("open_adjust", params, socket) do
    %{"account_id" => account_id, "year" => year, "month" => month} = params
    year = to_integer(year)
    month = to_integer(month)

    case BalanceAdjuster.current_final_balance(
           socket.assigns.current_user,
           account_id,
           year,
           month
         ) do
      nil ->
        {:noreply, put_flash(socket, :error, "Saldo não encontrado para o período.")}

      current_balance ->
        {:noreply, open_adjust_modal(socket, account_id, year, month, current_balance)}
    end
  end

  @impl true
  def handle_event("close_adjust", _params, socket) do
    {:noreply, close_adjust_modal(socket)}
  end

  @impl true
  def handle_event("validate_adjust", %{"adjust" => params}, socket) do
    {:noreply, assign_adjust_params(socket, params)}
  end

  @impl true
  def handle_event("apply_adjust", %{"adjust" => params}, socket) do
    socket = assign_adjust_params(socket, params)
    modal = socket.assigns.adjust_modal

    case AmountInput.parse(params["real_balance"]) do
      error when error in [:empty, :error] ->
        {:noreply, assign(socket, :adjust_error, "Informe o saldo real do extrato.")}

      {:ok, real_balance} ->
        account_id = modal.account_id

        result =
          BalanceAdjuster.adjust_final_balance(
            socket.assigns.current_user,
            account_id,
            modal.year,
            modal.month,
            real_balance,
            parse_adjust_type(params["adjust_type"])
          )

        {:noreply, handle_adjust_result(socket, result, account_id)}
    end
  end

  @impl true
  def handle_info({:account_reactivated, account}, socket) do
    {:noreply,
     socket
     |> ReactivateAccountModal.pop(account.id)
     |> assign(:accounts, Accounts.list_accounts(socket.assigns.current_user))
     |> load_balances(socket.assigns.filters)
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

  defp handle_adjust_result(socket, {:ok, :rendimento}, account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:success, "Rendimento registrado com sucesso.")
    |> ReactivateAccountModal.queue([account_id])
  end

  defp handle_adjust_result(socket, {:ok, :correcao}, account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:success, "Saldo inicial corrigido e histórico recalculado.")
    |> ReactivateAccountModal.queue([account_id])
  end

  defp handle_adjust_result(socket, {:error, :no_difference}, _account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:info, "Nenhuma diferença a registrar.")
  end

  defp handle_adjust_result(socket, {:error, :category_not_found}, _account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:error, "Categoria Rendimento não encontrada.")
  end

  defp handle_adjust_result(socket, {:error, :duplicate}, _account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:error, "Já existe uma transação idêntica registrada.")
  end

  defp handle_adjust_result(socket, {:error, :balance_not_found}, _account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:error, "Saldo não encontrado para o período.")
  end

  defp handle_adjust_result(socket, {:error, _reason}, _account_id) do
    socket
    |> reload_after_adjust()
    |> put_flash(:error, "Não foi possível aplicar o ajuste.")
  end

  defp reload_after_adjust(socket) do
    socket
    |> close_adjust_modal()
    |> load_balances(socket.assigns.filters)
  end

  defp open_adjust_modal(socket, account_id, year, month, current_balance) do
    account = Accounts.get_account!(socket.assigns.current_user, account_id)

    params = %{
      "real_balance" => AmountInput.to_input_value(current_balance),
      "adjust_type" => "rendimento"
    }

    socket
    |> assign(:adjust_modal, %{
      account_id: account_id,
      account_name: account.name,
      currency: account.currency || "BRL",
      year: year,
      month: month,
      current_balance: current_balance
    })
    |> assign_adjust_params(params)
  end

  defp close_adjust_modal(socket) do
    socket
    |> assign(:adjust_modal, nil)
    |> assign(:adjust_form, to_form(%{}, as: :adjust))
    |> assign(:adjust_diff, Decimal.new(0))
    |> assign(:adjust_error, nil)
  end

  defp assign_adjust_params(socket, params) do
    current = socket.assigns.adjust_modal[:current_balance] || Decimal.new(0)

    diff =
      case AmountInput.parse(params["real_balance"]) do
        {:ok, real_balance} -> Decimal.sub(real_balance, current)
        _empty_or_error -> Decimal.new(0)
      end

    socket
    |> assign(:adjust_form, to_form(params, as: :adjust))
    |> assign(:adjust_diff, diff)
    |> assign(:adjust_error, nil)
  end

  # A filter change only rewrites the URL; `handle_params/3` loads what it
  # selects. `replace` keeps each pick from becoming a history entry.
  defp patch_filters(socket, params) do
    today = Date.utc_today()
    query = params |> BalanceData.filters_from_params(today) |> BalanceData.to_query(today)

    push_patch(socket, to: ~p"/balances?#{query}", replace: true)
  end

  defp load_balances(socket, filters) do
    data = BalanceData.load(socket.assigns.current_user, filters)

    socket
    |> assign(data)
    |> assign(:cash_entries, group_entries(data.cash_balances))
    |> assign(:card_entries, Enum.map(data.card_balances, &{:single, &1}))
  end

  # Rows only; the totals below keep summing the flat list, so a group is never
  # counted twice. Month by month: a group exists per period.
  defp group_entries(balances) do
    Accounts.group_rows(balances, & &1.account, &{&1.year, &1.month})
  end

  defp parse_adjust_type("correcao"), do: :correcao
  defp parse_adjust_type(_), do: :rendimento

  defp to_integer(value) when is_integer(value), do: value
  defp to_integer(value) when is_binary(value), do: String.to_integer(value)

  defp account_initials(nil), do: "?"

  defp account_initials(account) do
    String.slice(account.bank || account.name, 0..1)
  end

  defp format_transfer(value, currency \\ "BRL")
  defp format_transfer(nil, _currency), do: "—"

  defp format_transfer(value, currency) do
    if Decimal.gt?(value, 0), do: format_currency(value, currency), else: "—"
  end

  defp format_difference(diff, currency) do
    if Decimal.gt?(diff, 0),
      do: "+#{format_currency(diff, currency)}",
      else: format_currency(diff, currency)
  end

  defp difference_class(diff) do
    cond do
      Decimal.gt?(diff, 0) -> "text-success"
      Decimal.lt?(diff, 0) -> "text-error"
      true -> "opacity-60"
    end
  end

  defp month_abbreviation(num), do: num |> month_label() |> String.capitalize()

  defp month_options, do: Enum.map(1..12, fn num -> {month_name(num), num} end)

  defp year_options do
    current_year = Date.utc_today().year
    Enum.to_list((current_year + 1)..(current_year - 6)//-1)
  end
end
