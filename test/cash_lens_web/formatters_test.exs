defmodule CashLensWeb.FormattersTest do
  use CashLensWeb.ConnCase, async: false
  alias CashLens.Parsers.AccountFile
  alias CashLensWeb.AccountLive.FormComponent
  alias CashLensWeb.Formatters

  describe "format_currency/1" do
    test "formats nil as zero" do
      assert Formatters.format_currency(nil) == "R$ 0,00"
    end

    test "formats positive amounts" do
      assert Formatters.format_currency(1234.56) == "R$ 1.234,56"
      assert Formatters.format_currency(Decimal.new("1000")) == "R$ 1.000,00"
      assert Formatters.format_currency(5.5) == "R$ 5,50"
    end

    test "formats whole number with no decimal part" do
      assert Formatters.format_currency(Decimal.new("5")) == "R$ 5,00"
    end

    test "formats negative amounts" do
      assert Formatters.format_currency(-1234.56) == "R$ -1.234,56"
      assert Formatters.format_currency(Decimal.new("-50.5")) == "R$ -50,50"
    end
  end

  describe "format_delta/1" do
    test "puts the sign in front of the money" do
      assert Formatters.format_delta(Decimal.new("1234.56")) == "+R$ 1.234,56"
      assert Formatters.format_delta(Decimal.new("-1234.56")) == "-R$ 1.234,56"
    end

    test "zero has no sign" do
      assert Formatters.format_delta(Decimal.new("0.00")) == "R$ 0,00"
    end
  end

  describe "format_currency/2" do
    test "uses the symbol of each supported currency" do
      assert Formatters.format_currency(Decimal.new("1234.5"), "BRL") == "R$ 1.234,50"
      assert Formatters.format_currency(Decimal.new("1234.5"), "USD") == "US$ 1.234,50"
      assert Formatters.format_currency(Decimal.new("1234.5"), "EUR") == "€ 1.234,50"
    end

    test "puts the minus after the symbol" do
      assert Formatters.format_currency(Decimal.new("-45"), "USD") == "US$ -45,00"
      assert Formatters.format_currency(Decimal.new("-45"), "EUR") == "€ -45,00"
    end

    test "formats nil as zero in that currency" do
      assert Formatters.format_currency(nil, "USD") == "US$ 0,00"
      assert Formatters.format_currency(nil, "BRL") == "R$ 0,00"
    end

    test "reads a nil currency as BRL" do
      assert Formatters.format_currency(Decimal.new("10"), nil) == "R$ 10,00"
    end
  end

  describe "format_delta/2" do
    test "puts the sign in front of the currency" do
      assert Formatters.format_delta(Decimal.new("12.5"), "USD") == "+US$ 12,50"
      assert Formatters.format_delta(Decimal.new("-12.5"), "EUR") == "-€ 12,50"
      assert Formatters.format_delta(Decimal.new("0"), "USD") == "US$ 0,00"
      assert Formatters.format_delta(Decimal.new("3"), "BRL") == "+R$ 3,00"
    end
  end

  describe "currency_symbol/1" do
    test "maps each code, BRL by default" do
      assert Formatters.currency_symbol("BRL") == "R$"
      assert Formatters.currency_symbol("USD") == "US$"
      assert Formatters.currency_symbol("EUR") == "€"
      assert Formatters.currency_symbol(nil) == "R$"
    end
  end

  @usd_rate %{rate: Decimal.new("5.33"), quoted_on: ~D[2026-11-27]}
  @usd {"USD", Decimal.new("5.33"), ~D[2026-11-27]}
  @eur {"EUR", Decimal.new("6.2"), ~D[2026-11-27]}

  describe "rate_caption/1" do
    test "shows the rate with two decimals and the quote date" do
      assert Formatters.rate_caption(@usd) == "1 USD = R$ 5,33 (27/11/2026)"
    end
  end

  describe "conversion_note/2" do
    test "T1: every currency converted" do
      assert Formatters.conversion_note([@usd, @eur], []) ==
               "em R$ · inclui conversão: 1 EUR = R$ 6,20 (27/11/2026), " <>
                 "1 USD = R$ 5,33 (27/11/2026)"
    end

    test "T2: some converted, some missing" do
      assert Formatters.conversion_note([@usd], ["EUR"]) ==
               "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026) · " <>
                 "sem cotação: EUR (fora do total)"
    end

    test "T3: every currency missing" do
      assert Formatters.conversion_note([], ["USD", "EUR"]) ==
               "em R$ · sem cotação: EUR, USD (fora do total)"
    end

    test "nil when nothing was converted or missed" do
      assert Formatters.conversion_note([], []) == nil
    end
  end

  describe "conversion_note_short/2" do
    test "G1–G3 and nil" do
      assert Formatters.conversion_note_short([@usd], []) ==
               "(em R$, inclui conversão)"

      assert Formatters.conversion_note_short([@usd], ["EUR"]) ==
               "(em R$, inclui conversão · sem cotação: EUR)"

      assert Formatters.conversion_note_short([], ["USD"]) == "(em R$, sem cotação: USD)"
      assert Formatters.conversion_note_short([], []) == nil
    end
  end

  describe "conversion/2" do
    test "splits the non-BRL currencies into converted and missing, sorted and unique" do
      assert Formatters.conversion(["USD", "BRL", "EUR", "USD", nil], %{"USD" => @usd_rate}) ==
               %{converted: [@usd], missing: ["EUR"]}
    end

    test "empty for BRL-only" do
      assert Formatters.conversion(["BRL"], %{}) == %{converted: [], missing: []}
    end
  end

  describe "note_for/2" do
    test "builds the total note from currencies and rate details" do
      assert Formatters.note_for(["BRL", "USD"], %{"USD" => @usd_rate}) ==
               "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)"

      assert Formatters.note_for(["USD"], %{}) == "em R$ · sem cotação: USD (fora do total)"
      assert Formatters.note_for(["BRL"], %{}) == nil
    end

    test "note_missing?/2 tells when some currency has no rate" do
      assert Formatters.note_missing?(["USD"], %{})
      refute Formatters.note_missing?(["USD"], %{"USD" => @usd_rate})
      refute Formatters.note_missing?(["BRL"], %{})
    end
  end

  describe "account captions" do
    test "P1/P2: account card caption" do
      assert Formatters.account_caption(Decimal.new("1250"), "USD", @usd_rate) ==
               "≈ R$ 6.662,50 · 1 USD = R$ 5,33 (27/11/2026)"

      assert Formatters.account_caption(Decimal.new("1250"), "USD", nil) ==
               "Cotação indisponível — fora dos totais em R$"
    end

    test "R1/R2: short row caption" do
      assert Formatters.short_caption(Decimal.new("1250"), "USD", @usd_rate) == "≈ R$ 6.662,50"
      assert Formatters.short_caption(Decimal.new("1250"), "USD", nil) == "sem cotação"
    end

    test "X1/X2: transaction caption" do
      assert Formatters.transaction_caption(Decimal.new("-45"), "USD", @usd_rate) ==
               "Equivalente atual: ≈ R$ -239,85 · 1 USD = R$ 5,33 (27/11/2026)"

      assert Formatters.transaction_caption(Decimal.new("-45"), "USD", nil) ==
               "Equivalente atual: sem cotação de USD"
    end

    test "F1–F3: account form hint" do
      assert Formatters.currency_form_hint("BRL", nil) ==
               "Conta em reais. Nenhuma conversão é aplicada."

      assert Formatters.currency_form_hint("USD", @usd_rate) ==
               "O saldo e os lançamentos ficam em USD. " <>
                 "Os totais em R$ usam 1 USD = R$ 5,33 (27/11/2026)."

      assert Formatters.currency_form_hint("USD", nil) ==
               "O saldo e os lançamentos ficam em USD. " <>
                 "Ainda não há cotação de USD — a conta fica fora dos totais em R$."
    end
  end

  describe "format_date/1" do
    test "formats nil as empty string" do
      assert Formatters.format_date(nil) == ""
    end

    test "formats Date struct" do
      date = ~D[2026-04-23]
      assert Formatters.format_date(date) == "23/04/2026"
    end

    test "formats ISO8601 string" do
      assert Formatters.format_date("2026-04-23") == "23/04/2026"
    end

    test "returns original string for invalid ISO8601" do
      assert Formatters.format_date("invalid") == "invalid"
    end
  end

  describe "format_competencia/1" do
    test "formats nil as empty string" do
      assert Formatters.format_competencia(nil) == ""
    end

    test "formats a Date as Mmm/YY in Portuguese" do
      assert Formatters.format_competencia(~D[2026-01-01]) == "Jan/26"
      assert Formatters.format_competencia(~D[2025-12-01]) == "Dez/25"
      assert Formatters.format_competencia(~D[2026-08-15]) == "Ago/26"
    end

    test "pads single-digit years" do
      assert Formatters.format_competencia(~D[2005-03-01]) == "Mar/05"
    end
  end

  describe "format_time/1" do
    test "formats nil as empty string" do
      assert Formatters.format_time(nil) == ""
    end

    test "formats Time struct" do
      time = ~T[14:30:00]
      assert Formatters.format_time(time) == "14:30"
    end
  end

  describe "format_weekday/1" do
    test "returns abbreviated weekday in Portuguese" do
      assert Formatters.format_weekday(~D[2026-04-20]) == "seg"
      assert Formatters.format_weekday(~D[2026-04-21]) == "ter"
      assert Formatters.format_weekday(~D[2026-04-22]) == "qua"
      assert Formatters.format_weekday(~D[2026-04-23]) == "qui"
      assert Formatters.format_weekday(~D[2026-04-24]) == "sex"
      assert Formatters.format_weekday(~D[2026-04-25]) == "sáb"
      assert Formatters.format_weekday(~D[2026-04-26]) == "dom"
    end
  end

  describe "translate_reimbursement_status/2" do
    test "returns empty string for nil status" do
      assert Formatters.translate_reimbursement_status(nil, 100) == ""
    end

    test "translates pending and requested" do
      assert Formatters.translate_reimbursement_status("pending", 100) == "Pendente"
      assert Formatters.translate_reimbursement_status("requested", 100) == "Solicitado"
    end

    test "translates paid based on amount" do
      assert Formatters.translate_reimbursement_status("paid", Decimal.new("-50")) ==
               "Reembolso Pago"

      assert Formatters.translate_reimbursement_status("paid", Decimal.new("50")) ==
               "Reembolso"
    end

    test "capitalizes other statuses" do
      assert Formatters.translate_reimbursement_status("other", 100) == "Other"
    end
  end

  describe "translate_parser_type/1" do
    test "translates known parser types" do
      assert Formatters.translate_parser_type("bb_csv") == "Banco do Brasil (CSV)"
      assert Formatters.translate_parser_type("bradesco_csv") == "Bradesco (CSV)"
      assert Formatters.translate_parser_type("ourocard_ofx") == "Ourocard (OFX)"
      assert Formatters.translate_parser_type("sem_parar_pdf") == "Sem Parar (PDF)"
      assert Formatters.translate_parser_type("standard_ofx") == "OFX Padrão"

      assert Formatters.translate_parser_type("mercadopago_cartao_pdf") ==
               "Mercado Pago Cartão (PDF)"

      assert Formatters.translate_parser_type("tauste_cartao_pdf") ==
               "Tauste Cartão (PDF)"
    end

    test "returns default for unknown types" do
      assert Formatters.translate_parser_type("unknown") == "Não configurado"
      assert Formatters.translate_parser_type(nil) == "Não configurado"
    end

    test "every registered parser has a label" do
      # Falling through to "Não configurado" is indistinguishable from an
      # account with no parser at all, so a parser registered in the parsers
      # layer but missing here reads as broken even though it works.
      unlabelled =
        Enum.filter(
          AccountFile.valid_parsers(),
          &(Formatters.translate_parser_type(&1) == "Não configurado")
        )

      assert unlabelled == [],
             "these registered parsers have no label: #{inspect(unlabelled)}"
    end

    test "every registered parser can be selected in the account form" do
      offered =
        FormComponent.parser_options()
        |> Enum.map(fn {_label, value} -> value end)
        |> MapSet.new()

      missing = Enum.reject(AccountFile.valid_parsers(), &(&1 in offered))

      assert missing == [],
             "these registered parsers cannot be chosen in the form: #{inspect(missing)}"
    end
  end
end
