defmodule CashLens.Assistant.ScreenContext.Format do
  @moduledoc """
  The text helpers the screen summaries under `CashLens.Assistant.ScreenContext`
  share: money and dates as the screens print them, user text made safe for a
  line of its own, and lists folded after their first rows.

  Nothing here reads data or computes a figure; the only arithmetic is counting
  the rows a fold leaves out.
  """

  alias CashLensWeb.Formatters

  @doc "An amount as the screens print it: `R$ 1.234,56`."
  @spec money(Decimal.t() | number() | nil) :: String.t()
  def money(amount), do: Formatters.format_currency(amount)

  @doc "A date as the screens print it: `DD/MM/AAAA`."
  @spec date(Date.t()) :: String.t()
  def date(%Date{} = date), do: Formatters.format_date(date)

  @doc "The month of `date` with its year: `Outubro 2026`."
  @spec month_year(Date.t()) :: String.t()
  def month_year(%Date{} = date), do: "#{Formatters.month_name(date.month)} #{date.year}"

  @doc "A commitment type as the installments screen labels its rows."
  @spec commitment_type(String.t()) :: String.t()
  def commitment_type("financing"), do: "Financiamento"
  def commitment_type("consorcio"), do: "Consórcio"
  def commitment_type("emprestimo"), do: "Empréstimo"
  def commitment_type(_credit_card), do: "Cartão"

  @doc """
  Text that came from the user (a name, a label, a search), safe for a line:
  invalid UTF-8 is replaced and a control character (a newline above all)
  becomes a space, so no value can start a line of its own, let alone a second
  `Tela:` line.
  """
  @spec printable(String.t()) :: String.t()
  def printable(text) when is_binary(text) do
    text
    |> String.replace_invalid()
    |> String.replace(~r/[[:cntrl:]]+/u, " ")
  end

  @doc "`printable/1` text cut to `length` characters."
  @spec cut(String.t(), non_neg_integer()) :: String.t()
  def cut(text, length), do: text |> printable() |> String.slice(0, length)

  @doc """
  The first `keep` of `rows` through `row`, then `more.(n)` for the `n` rows
  left out, when there are any.
  """
  @spec fold(list(), pos_integer(), (term() -> String.t()), (pos_integer() -> String.t())) ::
          [String.t()]
  def fold(rows, keep, row, more) do
    case Enum.split(rows, keep) do
      {shown, []} -> Enum.map(shown, row)
      {shown, left_out} -> Enum.map(shown, row) ++ [more.(length(left_out))]
    end
  end
end
