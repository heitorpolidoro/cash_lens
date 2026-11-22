defmodule CashLensWeb.MonthLive.Show do
  @moduledoc """
  Month closing screen: one month in detail, or two months compared.

  The route (`/months/:year/:month`) always carries the month under analysis.
  Adding `?compare_year=&compare_month=` turns on the comparison and names the
  base (older) month. The pair is kept strictly chronological — base before
  analysis — both when the params arrive and when the navigation controls are
  used, so the "Diferença" column always reads *analysis − base*.

  The figures come from `CashLensWeb.MonthLive.MonthData`; this module keeps the
  navigation and the rendering.
  """
  use CashLensWeb, :live_view
  use CashLensWeb.RlsScopedLive

  alias CashLens.Transactions
  alias CashLensWeb.MonthLive.MonthData
  alias CashLensWeb.MonthLive.MonthPanel

  @years_back 6
  @years_ahead 1

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def handle_params(%{"year" => year, "month" => month} = params, _uri, socket) do
    case MonthData.parse_period(year, month) do
      {:ok, analysis} ->
        {:noreply, apply_period(socket, analysis, MonthData.base_period(params, analysis))}

      :error ->
        today = Date.utc_today()
        {:noreply, push_navigate(socket, to: ~p"/months/#{today.year}/#{today.month}")}
    end
  end

  @impl true
  def handle_event("toggle_compare", _params, socket) do
    analysis = current_analysis(socket)

    to =
      if socket.assigns.comparison,
        do: period_path(analysis, nil),
        else: period_path(analysis, MonthData.previous_month(analysis))

    {:noreply, push_patch(socket, to: to)}
  end

  @impl true
  def handle_event("nav", %{"scope" => scope, "unit" => unit, "dir" => dir}, socket) do
    {:noreply,
     move(socket, scope, fn period -> MonthData.shift(period, unit, String.to_integer(dir)) end)}
  end

  @impl true
  def handle_event("select_period", %{"scope" => scope, "year" => year}, socket) do
    {:noreply, move(socket, scope, fn {_y, m} -> {String.to_integer(year), m} end)}
  end

  @impl true
  def handle_event("select_period", %{"scope" => scope, "month" => month}, socket) do
    {:noreply, move(socket, scope, fn {y, _m} -> {y, String.to_integer(month)} end)}
  end

  @impl true
  def handle_event("toggle_category", %{"category_id" => row_key}, socket) do
    user = socket.assigns.current_user

    case socket.assigns do
      %{comparison: %{} = comparison} ->
        {:noreply, assign(socket, :comparison, toggle_comparison_row(user, comparison, row_key))}

      %{single: single} ->
        {:noreply, assign(socket, :single, toggle_single_row(user, single, row_key))}
    end
  end

  defp toggle_single_row(user, single, row_key) do
    if MapSet.member?(single.expanded, row_key) do
      %{single | expanded: MapSet.delete(single.expanded, row_key)}
    else
      transactions =
        Map.get_lazy(single.transactions, row_key, fn ->
          load_row_transactions(user, period_of(single), row_key)
        end)

      %{
        single
        | expanded: MapSet.put(single.expanded, row_key),
          transactions: Map.put(single.transactions, row_key, transactions)
      }
    end
  end

  # One expansion state for both panels: opening a row lists each compared
  # month's own transactions behind it, cached per side for this pair only
  # (`handle_params` rebuilds the comparison, collapsed, on every change).
  defp toggle_comparison_row(user, comparison, row_key) do
    if MapSet.member?(comparison.expanded, row_key) do
      %{comparison | expanded: MapSet.delete(comparison.expanded, row_key)}
    else
      transactions =
        Map.new(comparison.transactions, fn {side, cache} ->
          period = period_of(Map.fetch!(comparison, side))

          {side,
           Map.put_new_lazy(cache, row_key, fn -> load_row_transactions(user, period, row_key) end)}
        end)

      %{
        comparison
        | expanded: MapSet.put(comparison.expanded, row_key),
          transactions: transactions
      }
    end
  end

  # row_key is namespaced as "<type>:<category_id>" so the income and expense
  # sections never collide (e.g. both have an "Uncategorized" row) and each
  # expansion only loads transactions of the matching sign.
  defp load_row_transactions(user, {year, month} = period, row_key) do
    [type, category_id] = String.split(row_key, ":", parts: 2)

    if type in ["debit", "expense"] and category_id == Transactions.order_remainder_key() do
      # The one row whose listing does not add up to its header: it lists the
      # partly explained lines at their full amount.
      Transactions.list_month_order_remainder_lines(user, year, month)
    else
      load_category_transactions(user, period, type, category_id)
    end
  end

  defp load_category_transactions(user, {year, month}, type, category_id) do
    cash =
      Transactions.list_all_transactions(user, %{
        "category_id" => category_id,
        "type" => type,
        # The rows above count cash accounts only, so the drill-down must list the
        # very transactions that produced the total it hangs under.
        "cash_accounts_only" => true,
        # The rows also drop both legs of every reimbursement pair, so the
        # expansion must drop them too or it would not add up to its header.
        "exclude_reimbursement_linked" => true,
        # Cash lines with linked Mercado Livre orders are replaced by their
        # orders (listed below), as in the rows. Only expense rows open them.
        "exclude_opened_lines" => type in ["debit", "expense"],
        "month" => to_string(month),
        "year" => to_string(year),
        "sort_order" => "asc"
      })

    # Expense rows also hold the card purchases of the bills paid this month
    # (opened purchases replaced by their orders) and the orders of the opened
    # cash lines.
    if type in ["debit", "expense"] do
      card = Transactions.list_month_card_children(user, year, month, category_id)
      orders = Transactions.list_month_line_orders(user, year, month, category_id)
      Enum.sort_by(cash ++ card ++ orders, & &1.date, Date)
    else
      cash
    end
  end

  # Applies a move to one of the periods on screen, refusing the ones that would
  # break the comparison's chronological order.
  defp move(socket, "single", fun) do
    push_patch(socket, to: socket.assigns.single |> period_of() |> fun.() |> period_path(nil))
  end

  defp move(socket, side, fun) do
    %{base: base, analysis: analysis} = socket.assigns.comparison

    {new_base, new_analysis} =
      case side do
        "base" -> {fun.(period_of(base)), period_of(analysis)}
        "analysis" -> {period_of(base), fun.(period_of(analysis))}
      end

    if MonthData.before?(new_base, new_analysis) do
      push_patch(socket, to: period_path(new_analysis, new_base))
    else
      socket
    end
  end

  defp apply_period(socket, analysis, nil) do
    socket
    |> assign(:year_options, year_options([analysis]))
    |> assign(:comparison, nil)
    |> assign(:single, MonthData.build_single(socket.assigns.current_user, analysis))
  end

  defp apply_period(socket, analysis, base) do
    socket
    |> assign(:year_options, year_options([analysis, base]))
    |> assign(:single, nil)
    |> assign(
      :comparison,
      MonthData.build_comparison(socket.assigns.current_user, base, analysis)
    )
  end

  defp period_of(%{year: year, month: month}), do: {year, month}

  defp current_analysis(socket) do
    case socket.assigns do
      %{comparison: %{analysis: analysis}} -> period_of(analysis)
      %{single: single} -> period_of(single)
    end
  end

  defp period_path({year, month}, nil), do: ~p"/months/#{year}/#{month}"

  defp period_path({year, month}, {base_year, base_month}),
    do: ~p"/months/#{year}/#{month}?compare_year=#{base_year}&compare_month=#{base_month}"

  defp year_options(periods) do
    current = Date.utc_today().year
    viewed = Enum.map(periods, fn {year, _month} -> year end)

    (current - @years_back)..(current + @years_ahead)
    |> Enum.to_list()
    |> Kernel.++(viewed)
    |> Enum.uniq()
    |> Enum.sort()
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="py-8 space-y-6">
      <div class="flex flex-col sm:flex-row sm:items-center justify-between gap-4 pb-2 border-b border-slate-200">
        <div>
          <h1 class="text-2xl font-bold text-slate-900 tracking-tight">Fechamento do Mês</h1>
          <p class="text-xs text-slate-500 mt-0.5">
            Demonstrativo de receitas e gastos por categoria
          </p>
          <p class="text-xs text-slate-500 mt-1 max-w-2xl">
            Regime de caixa: apenas contas correntes. As compras no cartão entram no mês do <strong class="font-semibold">pagamento da fatura</strong>, abertas por categoria.
          </p>
        </div>

        <button
          type="button"
          id="toggle-compare"
          phx-click="toggle_compare"
          class={[
            "border font-bold px-3.5 py-2 rounded-xl text-xs transition flex items-center gap-2 shadow-sm",
            (@comparison && "bg-blue-50 text-blue-700 border-blue-200") ||
              "bg-white hover:bg-slate-50 text-slate-700 border-slate-200"
          ]}
        >
          <.icon name="hero-arrows-right-left" class="size-4 text-blue-600" />
          {if @comparison, do: "Fechar Comparação", else: "Ativar Comparação de Meses"}
        </button>
      </div>

      <MonthPanel.single_view :if={@single} single={@single} year_options={@year_options} />

      <MonthPanel.compare_view
        :if={@comparison}
        comparison={@comparison}
        year_options={@year_options}
      />
    </div>
    """
  end
end
