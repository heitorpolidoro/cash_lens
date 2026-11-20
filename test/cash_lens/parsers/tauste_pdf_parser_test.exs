defmodule CashLens.Parsers.TaustePDFParserTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog

  alias CashLens.Parsers.TaustePDFParser

  @fixture_path Path.expand("../../support/fixtures/files/tauste_fatura_2026_11.txt", __DIR__)

  defp fixture, do: File.read!(@fixture_path)

  describe "behaviour contract" do
    test "declares the Parser behaviour" do
      assert CashLens.Parsers.Parser in TaustePDFParser.module_info(:attributes)[:behaviour]
    end
  end

  describe "parse/2 on the November 2026 fixture" do
    test "parses the fixture to the single purchase row with full-year date, PARC 1/3 and negative amount" do
      assert TaustePDFParser.parse(fixture(), :tauste_card) == [
               %{
                 date: ~D[2026-10-23],
                 time: nil,
                 description: "TAUSTE COLINAS PARC 1/3",
                 amount: Decimal.new("-131.42")
               }
             ]
    end

    test "no row carries the holder name, SALDO FATURA ANTERIOR, Melhor dia or Lançamentos Futuros" do
      rows = TaustePDFParser.parse(fixture(), :tauste_card)

      for row <- rows do
        refute row.description =~ "JOAO CARLOS"
        refute row.description =~ "SILV"
        refute row.description =~ "SALDO FATURA ANTERIOR"
        refute row.description =~ "FATURA ANTERIOR"
        refute row.description =~ "Melhor dia"
        refute row.description =~ "Total desta Fatura"
        refute row.description =~ "Fatura fechada"
        refute row.description =~ "Dezembro"
        refute row.description =~ "Janeiro"
        refute Decimal.equal?(row.amount, Decimal.new("0.00"))
        refute Decimal.equal?(Decimal.abs(row.amount), Decimal.new("131.43"))
        refute Decimal.equal?(Decimal.abs(row.amount), Decimal.new("18.99"))
      end
    end

    test "also drops a dateless SALDO FATURA ANTERIOR line without turning it into a row" do
      text =
        String.replace(
          fixture(),
          "14/10/2026   SALDO FATURA ANTERIOR",
          "             SALDO FATURA ANTERIOR"
        )

      assert [%{description: "TAUSTE COLINAS PARC 1/3"}] =
               TaustePDFParser.parse(text, :tauste_card)
    end
  end

  describe "sign handling and installment normalization" do
    test "a '-' signed row parses to a positive amount and preserves file order with '+' rows" do
      text = """
      TAUSTE ADMINISTRADORA DE CARTOES
      Total desta Fatura      R$ 81,42

      Data         Descrição                        Origem               Valor
                   SALDO FATURA ANTERIOR            FATURA ANTERIOR      100,00+
      05/11/2026   PAGAMENTO RECEBIDO               FATURA ANTERIOR      150,00-
      10/11/2026   TAUSTE SUPERMERCADO              JOAO CARLOS SILV…    131,42+
      Lançamentos Futuros
      """

      assert TaustePDFParser.parse(text, :tauste_card) == [
               %{
                 date: ~D[2026-11-05],
                 time: nil,
                 description: "PAGAMENTO RECEBIDO",
                 amount: Decimal.new("150.00")
               },
               %{
                 date: ~D[2026-11-10],
                 time: nil,
                 description: "TAUSTE SUPERMERCADO",
                 amount: Decimal.new("-131.42")
               }
             ]
    end

    test "stops reading when 'Planos de parcelamento' closes the section" do
      text = """
      Data         Descrição                        Origem               Valor
      10/11/2026   PADARIA CENTRAL 2/4              JOAO CARLOS SILV…    45,00+
      Planos de parcelamento da fatura
      12/11/2026   NAO DEVE ENTRAR                  JOAO CARLOS SILV…    99,00+
      """

      assert TaustePDFParser.parse(text, :tauste_card) == [
               %{
                 date: ~D[2026-11-10],
                 time: nil,
                 description: "PADARIA CENTRAL PARC 2/4",
                 amount: Decimal.new("-45.00")
               }
             ]
    end
  end

  describe "reconciliation" do
    test "logs no warning when the parsed rows reconcile with Total desta Fatura" do
      log =
        capture_log(fn ->
          rows = TaustePDFParser.parse(fixture(), :tauste_card)
          assert length(rows) == 1
        end)

      refute log =~ "mismatch"
    end

    test "emits a Logger.warning on total/rows mismatch without changing the returned rows" do
      # Replace the purchase row with a smaller purchase while adding another row
      # whose amount lacks a sign so the parser drops it, triggering a mismatch
      # against Total desta Fatura (R$ 131,42).
      broken =
        String.replace(
          fixture(),
          "23/10/2026   TAUSTE COLINAS 1/3               JOAO CARLOS SILV…    131,42+",
          "23/10/2026   TAUSTE COLINAS 1/3               JOAO CARLOS SILV…    100,00+\n" <>
            "24/10/2026   LINHA SEM SINAL                  JOAO CARLOS SILV…    31,42"
        )

      log =
        capture_log(fn ->
          rows = TaustePDFParser.parse(broken, :tauste_card)

          assert rows == [
                   %{
                     date: ~D[2026-10-23],
                     time: nil,
                     description: "TAUSTE COLINAS PARC 1/3",
                     amount: Decimal.new("-100.00")
                   }
                 ]
        end)

      assert log =~ "reconciliation mismatch"
      assert log =~ "100.00"
      assert log =~ "131.42"
    end

    test "skips reconciliation cleanly when neither total label is present" do
      text = """
      Data         Descrição                        Origem               Valor
      10/11/2026   COMPRA SIMPLES                   JOAO CARLOS SILV…    25,00+
      """

      assert TaustePDFParser.extract_total(text) == nil

      log =
        capture_log(fn ->
          assert [%{amount: amount}] = TaustePDFParser.parse(text, :tauste_card)
          assert Decimal.equal?(amount, Decimal.new("-25.00"))
        end)

      assert log == ""
    end

    test "handles a repeated column header and a credit previous balance" do
      text = """
      Total desta Fatura      R$ 40,00
      Data         Descrição                        Origem               Valor
      14/10/2026   SALDO FATURA ANTERIOR            FATURA ANTERIOR      10,00-
      Data         Descrição                        Origem               Valor
      20/10/2026   SUPERMERCADO   FILIAL            JOAO CARLOS SILV…    50,00+
      """

      log =
        capture_log(fn ->
          assert [%{description: "SUPERMERCADO FILIAL", amount: amount}] =
                   TaustePDFParser.parse(text, :tauste_card)

          assert Decimal.equal?(amount, Decimal.new("-50.00"))
        end)

      refute log =~ "mismatch"
    end
  end

  describe "tauste_statement?/1" do
    test "recognises both Tauste markers and rejects other inputs" do
      assert TaustePDFParser.tauste_statement?("TAUSTE ADMINISTRADORA DE CARTOES")
      assert TaustePDFParser.tauste_statement?("Fatura TAUSTEPay")
      refute TaustePDFParser.tauste_statement?("Bradesco Cartões")
      refute TaustePDFParser.tauste_statement?(nil)
    end
  end
end
