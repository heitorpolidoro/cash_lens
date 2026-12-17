defmodule CashLensWeb.Formatters do
  @moduledoc """
  Helpers for formatting data in the UI.
  """

  def account_label(%{bank: bank, name: name} = account) do
    label = "#{bank} - #{name}"
    if Map.get(account, :is_closed), do: "#{label} (Encerrada)", else: label
  end

  @currency_symbols %{"BRL" => "R$", "USD" => "US$", "EUR" => "€"}

  @doc """
  The symbol of a currency code (`"BRL"` → `"R$"`, `"USD"` → `"US$"`,
  `"EUR"` → `"€"`); `nil` reads as BRL.
  """
  def currency_symbol(nil), do: "R$"
  def currency_symbol(code), do: Map.get(@currency_symbols, code, code)

  @doc """
  Formats a decimal or float as Brazilian currency (BRL).
  Example: 1234.5 -> R$ 1.234,50
  """
  def format_currency(amount), do: format_currency(amount, "BRL")

  @doc """
  Formats an amount in `currency` with Portuguese number formatting and the
  minus after the symbol: `format_currency(-45, "USD")` → `"US$ -45,00"`.
  `nil` renders zero in that currency.
  """
  def format_currency(nil, currency), do: "#{currency_symbol(currency)} 0,00"

  def format_currency(amount, currency) do
    decimal = Decimal.cast(amount) |> elem(1) |> Decimal.round(2)
    is_negative = Decimal.lt?(decimal, 0)
    abs_decimal = Decimal.abs(decimal)

    {int_part, frac_part} =
      abs_decimal
      |> Decimal.to_string(:normal)
      |> String.split(".")
      |> case do
        [int] -> {int, "00"}
        [int, frac] -> {int, String.pad_trailing(frac, 2, "0")}
      end

    formatted_int =
      int_part
      |> String.to_charlist()
      |> Enum.reverse()
      |> Enum.chunk_every(3)
      |> Enum.join(".")
      |> String.reverse()

    sign = if is_negative, do: "-", else: ""
    "#{currency_symbol(currency)} #{sign}#{formatted_int},#{frac_part}"
  end

  @doc """
  Formats a signed difference or net result as Brazilian currency with its sign
  in front: "+R$ 1.234,56", "-R$ 1.234,56", or "R$ 0,00" for zero.
  """
  def format_delta(value), do: format_delta(value, "BRL")

  @doc ~s(`format_delta/1` in `currency`: `"+US$ 12,50"`, `"-€ 12,50"`.)
  def format_delta(value, currency) do
    cond do
      Decimal.equal?(value, 0) -> format_currency(0, currency)
      Decimal.negative?(value) -> "-" <> format_currency(Decimal.abs(value), currency)
      true -> "+" <> format_currency(value, currency)
    end
  end

  # ---------------------------------------------------------------------------
  # Foreign-currency captions (CL-113). Every screen prints these strings from
  # here and never assembles them itself.
  #
  # A "rate" is `%{rate: Decimal, quoted_on: Date}` (the stored BRL rate of a
  # currency, `CashLens.ExchangeRates.rate_details/1`); a converted entry is
  # `{code, rate, quoted_on}`.
  # ---------------------------------------------------------------------------

  @doc "`1 USD = R$ 5,33 (27/11/2026)` for a `{code, rate, quoted_on}` entry."
  def rate_caption({code, rate, quoted_on}),
    do: "1 #{code} = #{format_currency(rate)} (#{format_date(quoted_on)})"

  @doc """
  Splits the non-BRL currencies among `currencies` into those `rates` (code =>
  rate map) can convert — `{code, rate, quoted_on}` entries — and the missing
  codes, each sorted by code and without repeats.
  """
  def conversion(currencies, rates) do
    foreign =
      currencies
      |> Enum.reject(&(&1 in ["BRL", nil]))
      |> Enum.uniq()
      |> Enum.sort()

    {converted, missing} = Enum.split_with(foreign, &Map.has_key?(rates, &1))

    %{
      converted: Enum.map(converted, &converted_entry(&1, Map.fetch!(rates, &1))),
      missing: missing
    }
  end

  defp converted_entry(code, %{rate: rate, quoted_on: quoted_on}), do: {code, rate, quoted_on}

  @doc """
  The note under a BRL total: `em R$ · inclui conversão: <rates>`, then
  `· sem cotação: <codes> (fora do total)` for the missing ones; `nil` when both
  lists are empty.
  """
  def conversion_note([], []), do: nil

  def conversion_note(converted, missing) do
    parts =
      [
        converted != [] && "inclui conversão: " <> rates_list(converted),
        missing != [] && "sem cotação: #{codes_list(missing)} (fora do total)"
      ]
      |> Enum.filter(& &1)

    Enum.join(["em R$" | parts], " · ")
  end

  @doc "The short note of a dashboard group row: `(em R$, inclui conversão)` etc.; `nil` when empty."
  def conversion_note_short([], []), do: nil
  def conversion_note_short(_converted, []), do: "(em R$, inclui conversão)"
  def conversion_note_short([], missing), do: "(em R$, sem cotação: #{codes_list(missing)})"

  def conversion_note_short(_converted, missing),
    do: "(em R$, inclui conversão · sem cotação: #{codes_list(missing)})"

  @doc "`conversion_note/2` for the accounts' `currencies` and a code => rate map."
  def note_for(currencies, rates) do
    %{converted: converted, missing: missing} = conversion(currencies, rates)
    conversion_note(converted, missing)
  end

  @doc "`conversion_note_short/2` for the accounts' `currencies` and a code => rate map."
  def short_note_for(currencies, rates) do
    %{converted: converted, missing: missing} = conversion(currencies, rates)
    conversion_note_short(converted, missing)
  end

  @doc "Whether some non-BRL currency of `currencies` has no rate (the note renders amber)."
  def note_missing?(currencies, rates), do: conversion(currencies, rates).missing != []

  defp rates_list(converted) do
    converted |> Enum.sort_by(&elem(&1, 0)) |> Enum.map_join(", ", &rate_caption/1)
  end

  defp codes_list(codes), do: codes |> Enum.sort() |> Enum.join(", ")

  @doc """
  The caption under a foreign account's balance on `/accounts` and
  `/accounts/:id`: `≈ R$ 6.662,50 · 1 USD = R$ 5,33 (27/11/2026)`, or the
  unavailable-rate warning when `rate` is `nil`.
  """
  def account_caption(_amount, _currency, nil), do: "Cotação indisponível — fora dos totais em R$"

  def account_caption(amount, currency, rate),
    do: "#{short_caption(amount, currency, rate)} · #{rate_caption_of(currency, rate)}"

  @doc "The short caption of a dashboard or `/balances` row: `≈ R$ 6.662,50` or `sem cotação`."
  def short_caption(_amount, _currency, nil), do: "sem cotação"
  def short_caption(amount, _currency, rate), do: "≈ " <> format_currency(in_brl(amount, rate))

  @doc "The current BRL equivalent of a foreign transaction, for its detail modal."
  def transaction_caption(_amount, currency, nil),
    do: "Equivalente atual: sem cotação de #{currency}"

  def transaction_caption(amount, currency, rate),
    do: "Equivalente atual: #{account_caption(amount, currency, rate)}"

  @doc "The hint under the account form's `Moeda` select."
  def currency_form_hint(currency, _rate) when currency in ["BRL", nil, ""],
    do: "Conta em reais. Nenhuma conversão é aplicada."

  def currency_form_hint(currency, nil),
    do:
      "O saldo e os lançamentos ficam em #{currency}. " <>
        "Ainda não há cotação de #{currency} — a conta fica fora dos totais em R$."

  def currency_form_hint(currency, rate),
    do:
      "O saldo e os lançamentos ficam em #{currency}. " <>
        "Os totais em R$ usam #{rate_caption_of(currency, rate)}."

  defp rate_caption_of(currency, rate), do: rate_caption(converted_entry(currency, rate))

  defp in_brl(nil, rate), do: in_brl(Decimal.new(0), rate)

  defp in_brl(amount, %{rate: rate}),
    do: amount |> Decimal.cast() |> elem(1) |> Decimal.mult(rate) |> Decimal.round(2, :half_up)

  @doc """
  Formats a Date struct as DD/MM/YYYY.
  """
  def format_date(nil), do: ""

  def format_date(%Date{} = date) do
    Calendar.strftime(date, "%d/%m/%Y")
  end

  def format_date(date_string) when is_binary(date_string) do
    case Date.from_iso8601(date_string) do
      {:ok, date} -> format_date(date)
      _ -> date_string
    end
  end

  @doc """
  Formats a Time struct as HH:MM.
  """
  def format_time(nil), do: ""

  def format_time(%Time{} = time) do
    Time.truncate(time, :second) |> Time.to_string() |> String.slice(0..4)
  end

  @abbreviated_weekdays ~w(seg ter qua qui sex sáb dom)
  @full_weekdays [
    "Segunda-feira",
    "Terça-feira",
    "Quarta-feira",
    "Quinta-feira",
    "Sexta-feira",
    "Sábado",
    "Domingo"
  ]
  @abbreviated_months ~w(jan fev mar abr mai jun jul ago set out nov dez)
  @full_months ~w(Janeiro Fevereiro Março Abril Maio Junho
                  Julho Agosto Setembro Outubro Novembro Dezembro)

  @doc """
  Returns the abbreviated weekday name in Portuguese (e.g. "sex").
  """
  def format_weekday(%Date{} = date) do
    Enum.at(@abbreviated_weekdays, Date.day_of_week(date) - 1)
  end

  @doc """
  Returns the full weekday name in Portuguese (e.g. "Sexta-feira").
  """
  def format_weekday_full(%Date{} = date) do
    Enum.at(@full_weekdays, Date.day_of_week(date) - 1)
  end

  @doc """
  Translates reimbursement status to Portuguese.
  """
  def translate_reimbursement_status(nil, _amount), do: ""
  def translate_reimbursement_status("pending", _amount), do: "Pendente"
  def translate_reimbursement_status("requested", _amount), do: "Solicitado"

  def translate_reimbursement_status("paid", amount) do
    if Decimal.lt?(amount, 0), do: "Reembolso Pago", else: "Reembolso"
  end

  def translate_reimbursement_status(other, _amount), do: String.capitalize(other)

  @doc """
  Returns abbreviated month name in Portuguese for a 1-based month integer.
  """
  def month_label(m), do: Enum.at(@abbreviated_months, m - 1)

  @doc """
  Returns the full month name in Portuguese for a 1-based month integer.
  """
  def month_name(m), do: Enum.at(@full_months, m - 1)

  @doc """
  Formats a competência Date as `Mmm/YY` in Portuguese (e.g. "Jan/26").
  """
  def format_competencia(nil), do: ""

  def format_competencia(%Date{} = date) do
    year = date.year |> rem(100) |> Integer.to_string() |> String.pad_leading(2, "0")
    "#{String.capitalize(month_label(date.month))}/#{year}"
  end

  @doc """
  Translates parser types to human readable names.
  """
  def translate_parser_type("bb_csv"), do: "Banco do Brasil (CSV)"
  def translate_parser_type("bradesco_csv"), do: "Bradesco (CSV)"
  def translate_parser_type("bradesco_cartao_pdf"), do: "Bradesco Cartão (PDF)"
  def translate_parser_type("mercadopago_cartao_pdf"), do: "Mercado Pago Cartão (PDF)"
  def translate_parser_type("mercado_pago_csv"), do: "Mercado Pago (CSV)"
  def translate_parser_type("mercado_pago_pdf"), do: "Mercado Pago (PDF)"
  def translate_parser_type("ourocard_ofx"), do: "Ourocard (OFX)"
  def translate_parser_type("ourocard_txt"), do: "Ourocard (TXT)"
  def translate_parser_type("sem_parar_pdf"), do: "Sem Parar (PDF)"
  def translate_parser_type("tauste_cartao_pdf"), do: "Tauste Cartão (PDF)"
  def translate_parser_type("standard_ofx"), do: "OFX Padrão"
  def translate_parser_type(_), do: "Não configurado"
end
