defmodule CashLensWeb.PageHTML do
  @moduledoc """
  This module contains pages rendered by PageController.

  See the `page_html` directory for all templates available.
  """
  use CashLensWeb, :html

  import CashLensWeb.BankruptcyCard, only: [bankruptcy_card: 1]

  embed_templates "page_html/*"

  @due_soon_days 7

  attr :account, :map, required: true
  attr :rate_details, :map, default: %{}

  # One account in "Minhas Contas": a plain row, or a member under a group row.
  # A foreign account shows its own currency, a pill and its BRL equivalent
  # (CL-113).
  defp account_row(assigns) do
    ~H"""
    <.link
      id={"account-row-#{@account.id}"}
      navigate={~p"/transactions?account_id=#{@account.id}&return_to=dashboard"}
      class="flex items-center justify-between p-3.5 rounded-xl bg-slate-50/70 border border-slate-200 hover:bg-slate-100 transition gap-3"
    >
      <div class="flex items-center gap-3 min-w-0">
        <div class="w-10 h-10 rounded-xl overflow-hidden flex-shrink-0 shadow-sm">
          <img
            :if={@account.icon && @account.icon != ""}
            src={@account.icon}
            alt={@account.name}
            class="w-full h-full object-cover"
          />
          <div
            :if={!(@account.icon && @account.icon != "")}
            class={[
              "flex items-center justify-center h-full w-full font-bold text-white text-sm",
              if(@account.color, do: "bg-[#{@account.color}]", else: "bg-blue-600")
            ]}
          >
            {String.slice(@account.bank || @account.name, 0..1)}
          </div>
        </div>
        <div class="min-w-0">
          <p class="font-bold text-sm text-slate-900 truncate">
            {@account.name}
            <.currency_badge currency={@account.account.currency} class="align-middle" />
            <%!--
              Marked, not moved or subtracted: an investment's balance is
              part of every total on this screen, exactly as before. The
              tag only says which money is not sitting in a current
              account.
            --%>
            <span
              :if={@account.is_investment}
              class="align-middle text-[9px] font-black uppercase tracking-wide bg-slate-200 text-slate-600 rounded px-1.5 py-0.5"
            >
              investimento
            </span>
          </p>
          <p class="text-xs text-slate-500 truncate">{@account.bank}</p>
        </div>
      </div>
      <div class="text-right whitespace-nowrap">
        <p class="font-extrabold text-sm text-slate-900">
          {format_currency(@account.display_balance, @account.account.currency)}
        </p>
        <.currency_caption
          amount={@account.display_balance}
          currency={@account.account.currency}
          rates={@rate_details}
          kind={:short}
        />
      </div>
    </.link>
    """
  end

  @doc """
  How a statement's due date reads against today: overdue, due soon, or ahead.

  Overdue comes first because it is the only one that costs money -- interest
  starts the day after, and a bill that slipped is the thing the dashboard most
  needs to say out loud.
  """
  def due_urgency(nil, _today), do: :undated

  def due_urgency(%Date{} = due, %Date{} = today) do
    case Date.diff(due, today) do
      days when days < 0 -> :overdue
      days when days <= @due_soon_days -> :soon
      _ -> :ahead
    end
  end

  @doc """
  Reading of a due date in words, relative to today.
  """
  def due_label(nil, _today), do: "sem vencimento"

  def due_label(%Date{} = due, %Date{} = today) do
    case Date.diff(due, today) do
      0 -> "vence hoje"
      1 -> "vence amanhã"
      days when days > 0 -> "vence em #{days} dias"
      -1 -> "venceu ontem"
      days -> "venceu há #{abs(days)} dias"
    end
  end

  @doc """
  Where a bill row points: a real statement opens on its own screen, and
  anything the projection dated opens on the forecast, which is where its
  registration lives.
  """
  def bill_link(%{statement_id: id}) when not is_nil(id), do: ~p"/statements?id=#{id}"
  def bill_link(_bill), do: ~p"/forecast"

  @doc """
  The spending rate's distance from its baseline, as a signed percentage.

  Rounded to whole points: the figure is a direction, and a tenth of a point
  of it would be read as precision the baseline does not have.
  """
  def delta_label(delta) do
    pct = delta |> Decimal.mult(100) |> Decimal.round(0) |> Decimal.to_integer()

    if pct >= 0, do: "▲ #{pct}%", else: "▼ #{abs(pct)}%"
  end

  @doc """
  Colour for that percentage. Spending faster than usual is the bad direction.
  """
  def delta_class(delta) do
    if Decimal.negative?(delta), do: "text-emerald-600", else: "text-rose-600"
  end

  @doc """
  What a summary bucket says beside its amount.

  An empty bucket says so rather than showing "0 contas" against R$ 0,00, and a
  bucket that holds something says how far out it reaches -- without the date,
  "mais de 7 dias" could be next week or next month.
  """
  def bucket_note(%{count: 0}), do: "nada"
  def bucket_note(%{count: n, last_date: date}), do: "#{bill_count(n)} · até #{format_date(date)}"

  @visible_months 6

  @doc """
  How many months of history the table shows before "ver mais".
  """
  def visible_months, do: @visible_months

  @doc """
  How many months "ver mais" would reveal.
  """
  def hidden_months(historical), do: max(length(historical) - @visible_months, 0)

  @doc """
  How many bills a summary line stands for.
  """
  def bill_count(1), do: "1 conta"
  def bill_count(n), do: "#{n} contas"

  @doc """
  Colour for a bill row, by urgency.
  """
  def due_classes(:overdue), do: "text-rose-600"
  def due_classes(:soon), do: "text-amber-600"
  def due_classes(:ahead), do: "text-slate-500"
  def due_classes(:undated), do: "text-slate-400 italic"
end
