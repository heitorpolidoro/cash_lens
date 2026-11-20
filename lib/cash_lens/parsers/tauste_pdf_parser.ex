defmodule CashLens.Parsers.TaustePDFParser do
  @behaviour CashLens.Parsers.Parser
  @moduledoc """
  Parser for the Tauste Pay credit-card fatura PDF (`TAUSTE ADMINISTRADORA DE
  CARTOES`), reading the text `CashLens.Parsers.PDFConverter` extracts with
  `pdftotext -layout`.
  """

  require Logger

  alias CashLens.Parsers.PDFParser

  @dated_line_regex ~r/^\s*(\d{2})\/(\d{2})\/(\d{4})\s+(.+?)\s{2,}(?:R\$\s*)?([\d.]+,\d{2})([+-])(?:\s|$)/u
  @dateless_saldo_regex ~r/^\s*SALDO FATURA ANTERIOR\b.*?\s{2,}(?:R\$\s*)?([\d.]+,\d{2})([+-])(?:\s|$)/iu

  @total_desta_fatura_regex ~r/Total desta Fatura.*?R\$\s*([\d.]+,\d{2})/is
  @valor_total_fatura_regex ~r/Valor total da fatura[^\d]*?([\d.]+,\d{2})/is

  @impl true
  def parse(text, _variant \\ :tauste_card) when is_binary(text) do
    state =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.reduce(
        %{section: :before, rows: [], previous_balance: Decimal.new("0")},
        &reduce_line/2
      )

    transactions = Enum.reverse(state.rows)
    check_reconciliation(transactions, state.previous_balance, text)
    transactions
  end

  @doc """
  Whether `text` carries the Tauste Pay credit-card statement markers.
  """
  @spec tauste_statement?(String.t()) :: boolean()
  def tauste_statement?(text) when is_binary(text) do
    String.contains?(text, ["TAUSTE ADMINISTRADORA", "TAUSTEPay"])
  end

  def tauste_statement?(_), do: false

  @doc """
  Extracts the fatura total from a Tauste statement text: reads the first
  `R$ <amount>` after `Total desta Fatura`, falling back to the amount after
  `Valor total da fatura` (in the boleto block), or `nil` when neither is
  present.
  """
  @spec extract_total(String.t()) :: Decimal.t() | nil
  def extract_total(text) when is_binary(text) do
    case Regex.run(@total_desta_fatura_regex, text) do
      [_, amount_str] ->
        parse_amount(amount_str)

      nil ->
        case Regex.run(@valor_total_fatura_regex, text) do
          [_, amount_str] -> parse_amount(amount_str)
          nil -> nil
        end
    end
  end

  defp reduce_line(line, %{section: :done} = state) do
    _ = line
    state
  end

  defp reduce_line(line, %{section: :before} = state) do
    if table_header_line?(line) do
      %{state | section: :in_section}
    else
      state
    end
  end

  defp reduce_line(line, %{section: :in_section} = state) do
    cond do
      section_end_line?(line) ->
        %{state | section: :done}

      table_header_line?(line) ->
        state

      true ->
        parse_section_line(line, state)
    end
  end

  defp table_header_line?(line) do
    down = String.downcase(line)

    String.contains?(down, "data") and
      (String.contains?(down, "descrição") or String.contains?(down, "descricao")) and
      String.contains?(down, "origem") and
      String.contains?(down, "valor")
  end

  defp section_end_line?(line) do
    down = String.downcase(line)

    String.contains?(down, "lançamentos futuros") or
      String.contains?(down, "lancamentos futuros") or
      String.contains?(down, "planos de parcelamento")
  end

  defp parse_section_line(line, state) do
    case Regex.run(@dated_line_regex, line) do
      [_, day, month, year, middle, amount_str, sign] ->
        description = extract_description(middle)

        if saldo_anterior_description?(description) do
          %{state | previous_balance: saldo_amount(amount_str, sign)}
        else
          tx = %{
            date: build_date(year, month, day),
            time: nil,
            description: PDFParser.normalize_installment_marker(description),
            amount: transaction_amount(amount_str, sign)
          }

          %{state | rows: [tx | state.rows]}
        end

      nil ->
        case Regex.run(@dateless_saldo_regex, line) do
          [_, amount_str, sign] ->
            %{state | previous_balance: saldo_amount(amount_str, sign)}

          nil ->
            state
        end
    end
  end

  defp extract_description(middle) do
    middle
    |> String.trim()
    |> String.split(~r/\s{2,}/u)
    |> Enum.drop(-1)
    |> Enum.join(" ")
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp saldo_anterior_description?(description) do
    description
    |> String.upcase()
    |> String.starts_with?("SALDO FATURA ANTERIOR")
  end

  defp transaction_amount(amount_str, "+"), do: Decimal.negate(parse_amount(amount_str))
  defp transaction_amount(amount_str, "-"), do: parse_amount(amount_str)

  defp saldo_amount(amount_str, "+"), do: parse_amount(amount_str)
  defp saldo_amount(amount_str, "-"), do: Decimal.negate(parse_amount(amount_str))

  defp parse_amount(amount_str) do
    amount_str
    |> String.replace(".", "")
    |> String.replace(",", ".")
    |> Decimal.new()
  end

  defp build_date(year, month, day) do
    Date.new!(String.to_integer(year), String.to_integer(month), String.to_integer(day))
  end

  defp check_reconciliation(transactions, previous_balance, text) do
    case extract_total(text) do
      nil ->
        :ok

      expected_total ->
        sum_amounts =
          Enum.reduce(transactions, Decimal.new("0"), &Decimal.add(&2, &1.amount))

        computed_total = Decimal.sub(previous_balance, sum_amounts)

        unless Decimal.equal?(computed_total, expected_total) do
          Logger.warning(
            "Tauste fatura reconciliation mismatch: computed total #{computed_total} " <>
              "does not match the statement's Total #{expected_total} " <>
              "— a transaction row may have been silently dropped during parsing."
          )
        end
    end
  end
end
