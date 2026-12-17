defmodule CashLensWeb.CurrencyComponents do
  @moduledoc """
  The pieces every screen uses to show foreign-currency accounts (CL-113): the
  currency pill next to a non-BRL account's name, the caption under its balance
  (BRL equivalent and rate, or the missing-rate warning) and the note under a
  BRL total that includes converted accounts.

  The strings themselves come from `CashLensWeb.Formatters`; these components
  only place and colour them (muted grey, amber when a rate is missing).
  """

  use Phoenix.Component

  alias CashLensWeb.Formatters

  @doc "The uppercase currency pill (`USD`, `EUR`); nothing for BRL."
  attr :currency, :string, default: nil
  attr :class, :any, default: nil

  def currency_badge(assigns) do
    ~H"""
    <span
      :if={@currency not in [nil, "BRL"]}
      data-role="currency-badge"
      class={[
        "badge badge-xs text-[9px] font-black uppercase tracking-wider",
        badge_color(@currency),
        @class
      ]}
    >
      {@currency}
    </span>
    """
  end

  defp badge_color("USD"), do: "badge-success badge-soft"
  defp badge_color(_currency), do: "badge-info badge-soft"

  @doc """
  The note under a BRL total for the accounts' `currencies` (rows T1–T3, or the
  short G1–G3 with `short`); nothing for BRL-only accounts.
  """
  attr :id, :string, default: nil
  attr :currencies, :list, required: true
  attr :rates, :map, required: true, doc: "code => %{rate, quoted_on}"
  attr :short, :boolean, default: false
  attr :class, :any, default: nil

  def conversion_note_line(assigns) do
    note =
      if assigns.short,
        do: Formatters.short_note_for(assigns.currencies, assigns.rates),
        else: Formatters.note_for(assigns.currencies, assigns.rates)

    assigns =
      assigns
      |> assign(:note, note)
      |> assign(:missing?, Formatters.note_missing?(assigns.currencies, assigns.rates))

    ~H"""
    <span
      :if={@note}
      id={@id}
      data-role="conversion-note"
      class={[
        "text-[11px] font-normal",
        if(@missing?, do: "text-warning font-semibold", else: "text-base-content/50"),
        @class
      ]}
    >
      {@note}
    </span>
    """
  end

  @doc """
  The caption under a non-BRL amount: `:account` (P1/P2), `:short` (R1/R2) or
  `:transaction` (X1/X2). Nothing for a BRL amount.
  """
  attr :amount, :any, required: true
  attr :currency, :string, default: nil
  attr :rates, :map, required: true, doc: "code => %{rate, quoted_on}"
  attr :kind, :atom, values: [:account, :short, :transaction], default: :account
  attr :class, :any, default: nil

  def currency_caption(assigns) do
    rate = Map.get(assigns.rates, assigns.currency)

    assigns =
      assigns
      |> assign(:rate, rate)
      |> assign(:text, caption(assigns.kind, assigns.amount, assigns.currency, rate))

    ~H"""
    <span
      :if={@currency not in [nil, "BRL"]}
      data-role="currency-caption"
      class={[
        "block text-[11px] font-normal",
        if(@rate, do: "text-base-content/50", else: "text-warning font-semibold"),
        @class
      ]}
    >
      {@text}
    </span>
    """
  end

  defp caption(:account, amount, currency, rate),
    do: Formatters.account_caption(amount, currency, rate)

  defp caption(:short, amount, currency, rate),
    do: Formatters.short_caption(amount, currency, rate)

  defp caption(:transaction, amount, currency, rate),
    do: Formatters.transaction_caption(amount, currency, rate)
end
