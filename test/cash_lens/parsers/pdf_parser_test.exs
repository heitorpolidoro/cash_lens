defmodule CashLens.PDFParserTest do
  use CashLens.DataCase, async: false
  import ExUnit.CaptureLog
  alias CashLens.Parsers.PDFParser

  describe "parse/2 (sem_parar)" do
    test "correctly parses Sem Parar monthly fee" do
      text = """
      Extrato Mensal de Utilização
      Plano Contratado: SEM PARAR 10/12/25 R$ 58,17
      """

      transactions = PDFParser.parse(text, :sem_parar)

      assert length(transactions) == 1
      tx = List.first(transactions)
      assert tx.description == "Mensalidade Sem Parar"
      assert tx.amount == Decimal.new("-58.17")
      assert tx.date == ~D[2025-12-10]
    end

    test "correctly parses usage transactions with multi-line description" do
      text = """
      ABC1D23                                      26/11/25         RIOSP                                                             R$ 7,70
                                                   às 19:38:12      JACAREI SUL, CAT. 1
      XYZ9G88                                      27/11/25         ESTAPAR                                                           R$ 15,00
                                                   às 10:15:00      SHOPPING MORUMBI
      """

      transactions = PDFParser.parse(text, :sem_parar)

      assert length(transactions) == 2

      t1 = Enum.find(transactions, fn t -> String.contains?(t.description, "JACAREI") end)
      assert t1.amount == Decimal.new("-7.70")
      assert t1.date == ~D[2025-11-26]
      assert t1.time == ~T[19:38:12]
      assert String.contains?(t1.description, "RIOSP JACAREI SUL")

      t2 = Enum.find(transactions, fn t -> String.contains?(t.description, "SHOPPING") end)
      assert t2.amount == Decimal.new("-15.00")
      assert t2.date == ~D[2025-11-27]
      assert t2.time == ~T[10:15:00]
    end

    test "parses both fee and usage in the same text" do
      text = """
      Plano Contratado: SEM PARAR 01/01/26 R$ 60,00
      ABC1D23 02/01/26 TOLL R$ 5,50
              às 08:00:00 MAIN GATE
      """

      transactions = PDFParser.parse(text, :sem_parar)
      assert length(transactions) == 2
    end

    test "handles usage line without a following time line" do
      text = """
      XYZ9G88 27/11/25 ESTAPAR R$ 15,00
      Some other random text that doesn't match
      """

      transactions = PDFParser.parse(text, :sem_parar)

      assert length(transactions) == 1
      tx = List.first(transactions)
      assert tx.description == "ESTAPAR"
      assert tx.amount == Decimal.new("-15.00")
    end

    test "handles malformed data in internal helpers" do
      text = """
      Plano Contratado 01/01/26 R$ 1,2,3
      ABC1D23 INVALID_DATE DESCRIPTION R$ 10,00
      ABC1D23 02/01/26 DESCRIPTION R$ 10,00
              às INVALID_TIME EXTRA
      """

      transactions = PDFParser.parse(text, :sem_parar)
      assert transactions != []

      # The fee with "1,2,3" amount should result in Decimal 0 after parse_amount
      fee = Enum.find(transactions, &(&1.description == "Mensalidade Sem Parar"))
      assert fee.amount == Decimal.new("0")

      # The usage with INVALID_DATE should fallback to Date.utc_today()
      # (Because it matches \S+ and then parse_date hits the fallback)
      usage1 = Enum.find(transactions, &(&1.description == "DESCRIPTION"))
      assert usage1.date == Date.utc_today()

      # The usage with INVALID_TIME should fallback to nil time
      # Note: with loosened regex, "INVALID_TIME" matches \S+ in regex_l2
      usage2 = Enum.find(transactions, &(&1.description == "DESCRIPTION EXTRA"))
      assert usage2.time == nil
    end

    test "handles malformed amount in plan fee" do
      text = "Plano Contratado: 01/01/26 R$ 1,2,3"
      [tx] = PDFParser.parse(text, :sem_parar)
      assert tx.amount == Decimal.new("0")
    end

    test "handles nil and empty inputs gracefully" do
      assert PDFParser.parse("", :sem_parar) == []
      # Triggering parse_amount(nil) if possible via malformed usage
      # ABC1D23 02/01/26 DESCRIPTION R$ (missing amount)
      text = "ABC1D23 02/01/26 DESCRIPTION R$ \n"
      assert PDFParser.parse(text, :sem_parar) == []
    end

    test "parse_time handles invalid time parts" do
      # Triggers the else -> nil in parse_time
      # This matches the regex às HH:MM:SS but Integer.parse fails
      text = "01/01/26 DESCRIPTION R$ 10,00\n às XX:YY:ZZ EXTRA"
      results = PDFParser.parse(text, :sem_parar)
      assert List.first(results).time == nil
    end

    test "do_parse_date falls back to today for invalid date components" do
      # "31/13/26" splits into 3 parts so do_parse_date is called,
      # but month 13 is invalid → Date.new fails → fallback to Date.utc_today()
      text = "Plano Contratado: 31/13/26 R$ 10,00"
      [tx] = PDFParser.parse(text, :sem_parar)
      assert tx.date == Date.utc_today()
    end
  end

  describe "parse/2 (bradesco_card)" do
    test "correctly parses Amazon Mastercard statement text" do
      text = """
      Fatura mensal
      HEITOR POLIDORO
      AMAZON MASTERCARD PLATINUM 5373.63**.****.8015

      Total da fatura                                                                Vencimento
      R$ 56,53                                                                       10/03/2026

      Lançamentos
      Data Descrição                                                        Valor R$
      Nacionais em Reais (R$)
      HEITOR POLIDORO                                            5373.63**.****.8015
      28/01    AMAZON BR            SAO PAULO      BRA                           0,34        Demais faturas                                                             R$ 0,00
      28/01    AMAZON BR            SAO PAULO      BRA                          52,15
      01/02    IOF DIARIO                                                        0,01

      Total da fatura em real                                                          56,53
      """

      transactions = PDFParser.parse(text, :bradesco_card)

      assert length(transactions) == 3
      [t1, t2, t3] = transactions

      assert t1.description == "AMAZON BR SAO PAULO BRA"
      assert t1.amount == Decimal.new("-0.34")
      assert t1.date == ~D[2026-01-28]

      assert t2.description == "AMAZON BR SAO PAULO BRA"
      assert t2.amount == Decimal.new("-52.15")
      assert t2.date == ~D[2026-01-28]

      assert t3.description == "IOF DIARIO"
      assert t3.amount == Decimal.new("-0.01")
      assert t3.date == ~D[2026-02-01]
    end

    test "correctly parses small statement without Lançamentos header and with wrapped description" do
      text = """
      Aplicativo Bradesco Cartões
      Data: 01/06/2026 - 08:46

      Situação do Extrato: FECHADO

      HEITOR POLIDORO - AMAZON MASTERCARD PLATINUM          XXXX.XXXX.XXXX.8015

                                              Moeda de              Cotação
       Data    Histórico                                 US$                      R$
                                              origem                   US$

       -       SALDO ANTERIOR                                                 166,47

       27/01   JUROS DE MORA DE ATRASO                                           0,06

               PAGAMENTO RECEBIDO -
       13/01                                                                  -166,47
               OBRI

               MULTA CONTRATUAL DE
       12/01                                                                     3,34
               ATRAS

               Total para HEITOR                                                  R$
      """

      transactions = PDFParser.parse(text, :bradesco_card)

      assert length(transactions) == 3
      [t1, t2, t3] = transactions

      assert t1.description == "JUROS DE MORA DE ATRASO"
      assert t1.amount == Decimal.new("-0.06")
      assert t1.date == ~D[2026-01-27]

      assert t2.description == "PAGAMENTO RECEBIDO - OBRI"
      assert t2.amount == Decimal.new("166.47")
      assert t2.date == ~D[2026-01-13]

      assert t3.description == "MULTA CONTRATUAL DE ATRAS"
      assert t3.amount == Decimal.new("-3.34")
      assert t3.date == ~D[2026-01-12]
    end

    test "correctly parses Amex statement text" do
      text = """
      Fatura Mensal
      AMEX GOLD CARD PRIME
      Total da fatura                 Vencimento
      R$ 1.099,28                  10/05/2026

      Número do Cartão                      3747 XXXXXX 58225
      Lançamentos

      Data Histórico de Lançamentos               Cidade         US$
      HEITOR LUIS POLIDORO                         Cartão 3747 XXXXXX 58225
      11/04 CINEMARK COLINAS                      SAO JOSE DOS                           232,00       Compras                          R$ 1.239,08
      27/04 SEGURO SUPERPROTEGIDO                                                           9,99       Rotativo                 14,99% 434,46% 481,28%               16,99%

       Total para HEITOR LUIS POLIDORO                                                 1.099,28
      """

      transactions = PDFParser.parse(text, :bradesco_card)

      assert length(transactions) == 2
      [t1, t2] = transactions

      assert t1.description == "CINEMARK COLINAS SAO JOSE DOS"
      assert t1.amount == Decimal.new("-232.00")
      assert t1.date == ~D[2026-04-11]

      assert t2.description == "SEGURO SUPERPROTEGIDO"
      assert t2.amount == Decimal.new("-9.99")
      assert t2.date == ~D[2026-04-27]
    end

    test "correctly handles year boundary on December purchases" do
      text = """
      Fatura mensal
      Vencimento
      10/01/2026

      Lançamentos
      28/12    SOME PURCHASE                                                       100,00
      02/01    OTHER PURCHASE                                                       50,00
      Total para HEITOR POLIDORO
      """

      transactions = PDFParser.parse(text, :bradesco_card)
      assert length(transactions) == 2
      [t1, t2] = transactions

      assert t1.description == "SOME PURCHASE"
      assert t1.amount == Decimal.new("-100.00")
      assert t1.date == ~D[2025-12-28]

      assert t2.description == "OTHER PURCHASE"
      assert t2.amount == Decimal.new("-50.00")
      assert t2.date == ~D[2026-01-02]
    end

    test "correctly parses 2026-01-Amazon statement layout" do
      text = """
                                                                                                                                                                                                                                            10/01/2026
      Lançamentos
      09/12    AmazonPrimeBR          SAO PAULO      BRA                       166,80        Demais faturas                                                             R$ 0,00
      """

      transactions = PDFParser.parse(text, :bradesco_card)

      assert length(transactions) == 1
      tx = List.first(transactions)
      assert tx.description == "AmazonPrimeBR SAO PAULO BRA"
      assert tx.amount == Decimal.new("-166.80")
      assert tx.date == ~D[2025-12-09]
    end
  end

  describe "parse/2 (bradesco_card) installment markers" do
    # Bradesco card statements write an installment as a bare "N/M" column
    # between the merchant and the city, with no keyword. The shared
    # InstallmentDetector keys on "PARC N/M", so these parcels were invisible:
    # averaged as ordinary spending and never ending in the forecast.
    defp amex_statement(line) do
      """
      Fatura mensal
      HEITOR POLIDORO

      Lançamentos
      Data Descrição                                                        Valor R$
      Nacionais em Reais (R$)
      #{line}

      Total da fatura em real                                                          69,90
      """
    end

    defp first_description(line) do
      [tx] = PDFParser.parse(amex_statement(line), :bradesco_card)
      tx.description
    end

    test "rewrites a bare N/M marker into the canonical PARC form" do
      line = "18/04 RAIA2349       03/03                  SAO JOSE DOS                   69,90"

      assert first_description(line) == "RAIA2349 PARC 03/03 SAO JOSE DOS"
    end

    test "never mistakes the line's leading purchase date for a marker" do
      # The statement line BEGINS with DD/MM. A bare pattern applied to the raw
      # line would read "18/04" as parcel 18 of 4 -- which is why this is done
      # after the parser has captured the date separately.
      line = "18/04 RAIA2349                              SAO JOSE DOS                   69,90"
      description = first_description(line)

      refute description =~ "PARC"
      assert description == "RAIA2349 SAO JOSE DOS"
    end

    test "leaves a parcel number above the total alone" do
      line = "18/04 LOJA 18/04                            SAO JOSE DOS                   69,90"

      refute first_description(line) =~ "PARC"
    end

    test "a single payment is not an installment" do
      line = "18/04 LOJA 1/1                              SAO JOSE DOS                   69,90"

      refute first_description(line) =~ "PARC"
    end

    test "leaves a description that already carries PARC untouched" do
      line = "18/04 RAIA4347      PARC 02/03               SAO JOSE DOS                  69,90"

      assert first_description(line) == "RAIA4347 PARC 02/03 SAO JOSE DOS"
    end

    test "rewrites only the first marker" do
      line = "18/04 LOJA 02/03 FILIAL 02/03               SAO JOSE DOS                   69,90"

      assert first_description(line) == "LOJA PARC 02/03 FILIAL 02/03 SAO JOSE DOS"
    end
  end

  describe "parse/2 (mercado_pago_card)" do
    test "parses the payment line, every purchase row, and normalizes Parcela to PARC N/M" do
      # Real fatura text (pdftotext -layout output), trimmed to the
      # "Detalhes de consumo" section onward — the marketing/informational
      # pages before and after it don't affect parsing and are omitted.
      text = """
      Detalhes de consumo

      Movimentações na fatura

      Data      Movimentações                                            Valor em R$


      17/06     Pagamento da fatura de junho/2026                         R$ 1.412,10



      Cartão Visa [************8978]

      Data      Movimentações                                            Valor em R$


      27/02     MERCADOLIVRE*7PRODUTOS              Parcela 5 de 7         R$ 22,65


      02/04     MERCADOLIVRE*26PRODUTOS             Parcela 9 de 12        R$ 42,44


      22/04     MERCADOLIVRE*4PRODUTOS               Parcela 3 de 7         R$ 22,14


      24/04     MERCADOLIVRE*3PRODUTOS              Parcela 3 de 10         R$ 41,29


      29/04     MERCADOLIVRE*MERCADOLIVRE           Parcela 3 de 5          R$ 13,44


      12/05     MERCADOLIVRE*MCUTILIDADES           Parcela 2 de 4          R$ 8,40


      02/06     MERCADOLIVRE*MERCADOLI              Parcela 2 de 5          R$ 15,56


      02/06     MERCADOLIVRE*MERCADOLI              Parcela 2 de 8         R$ 42,57


      06/06     MERCADOLIVRE*MASTERREMOTE           Parcela 2 de 6          R$ 19,99


      16/06     MERCADOLIVRE*MERCADOLIVRE                                   R$ 76,75


      21/06     MERCADOLIVRE*MERCADOLIVRE           Parcela 1 de 12        R$ 48,50


      21/06     MERCADOLIVRE*MERCADOLIVRE                                  R$ 301,67


      25/06     MERCADOLIVRE*MERCADOLI                                    R$ 402,60
                                               Heitor Luis Polidoro
                                            Vencimento: 17/07/2026


      Cartão Visa [************8978]

      Data      Movimentações                          Valor em R$


      25/06     MERCADOLIVRE*MERCADOLIVRE                R$ 201,41


      06/07     MERCADOLIVRE*MERCADOLI                   R$ 98,54

      Total                                             R$ 1.357,95
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      assert length(transactions) == 16

      payment = Enum.find(transactions, &(&1.description =~ "Pagamento da fatura"))
      assert payment.description == "Pagamento da fatura de junho/2026"
      assert payment.amount == Decimal.new("1412.10")
      assert payment.date == ~D[2026-06-17]

      installment = Enum.find(transactions, &(&1.description =~ "7PRODUTOS"))
      assert installment.description == "MERCADOLIVRE*7PRODUTOS PARC 5/7"
      assert installment.amount == Decimal.new("-22.65")
      assert installment.date == ~D[2026-02-27]

      plain = Enum.find(transactions, &(&1.amount == Decimal.new("-76.75")))
      assert plain.description == "MERCADOLIVRE*MERCADOLIVRE"
      assert plain.date == ~D[2026-06-16]

      # Row from the page-3 continuation of the same "Cartão Visa" table —
      # proves the section-tracking survives the repeated page header.
      continuation = Enum.find(transactions, &(&1.amount == Decimal.new("-201.41")))
      assert continuation.description == "MERCADOLIVRE*MERCADOLIVRE"
      assert continuation.date == ~D[2026-06-25]

      purchases_total =
        transactions
        |> Enum.reject(&(&1.description =~ "Pagamento da fatura"))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add(&2, &1.amount))

      assert Decimal.equal?(purchases_total, Decimal.new("-1357.95"))
    end

    test "a row with no Parcela column keeps its description unsuffixed" do
      text = """
      Movimentações na fatura

      Cartão Visa [****1234]
      Data      Movimentações                          Valor em R$
      01/03     LOJA SEM PARCELA                        R$ 10,00
      """

      [tx] = PDFParser.parse(text, :mercado_pago_card)
      assert tx.description == "LOJA SEM PARCELA"
      # Note: can't assert `refute tx.description =~ "PARC"` here — the
      # fixture description "LOJA SEM PARCELA" itself contains the substring
      # "PARC" (from "PARCELA"), so that assertion would always fail
      # regardless of parser correctness. Assert on the actual suffix our
      # code would append instead.
      refute tx.description =~ ~r/ PARC \d+\/\d+/
    end

    test "logs a reconciliation warning when a purchase row is silently dropped by the regex" do
      # "LOJA MALFORMADA"'s row is missing "R$", so it fails to match
      # @mercado_pago_line_regex and is silently dropped — simulating an
      # unhandled real-world row shape (e.g. a refund/estorno sign marker).
      # The statement's own "Total" (20,00) therefore no longer reconciles
      # with the parsed purchases total (10,00).
      text = """
      Movimentações na fatura

      17/06     Pagamento da fatura de junho/2026                         R$ 100,00

      Cartão Visa [****1234]
      Data      Movimentações                          Valor em R$
      01/03     LOJA BOA                                R$ 10,00
      02/03     LOJA MALFORMADA                          10,00
      Total                                             R$ 20,00
      """

      log =
        capture_log(fn ->
          transactions = PDFParser.parse(text, :mercado_pago_card)
          # Short by one: the malformed row never became a transaction.
          assert length(transactions) == 2
        end)

      assert log =~ "reconciliation mismatch"
    end

    test "does not log a reconciliation warning for the real, fully-parsed fatura" do
      text = """
      Detalhes de consumo

      Movimentações na fatura

      Data      Movimentações                                            Valor em R$


      17/06     Pagamento da fatura de junho/2026                         R$ 1.412,10



      Cartão Visa [************8978]

      Data      Movimentações                                            Valor em R$


      27/02     MERCADOLIVRE*7PRODUTOS              Parcela 5 de 7         R$ 22,65


      02/04     MERCADOLIVRE*26PRODUTOS             Parcela 9 de 12        R$ 42,44


      22/04     MERCADOLIVRE*4PRODUTOS               Parcela 3 de 7         R$ 22,14


      24/04     MERCADOLIVRE*3PRODUTOS              Parcela 3 de 10         R$ 41,29


      29/04     MERCADOLIVRE*MERCADOLIVRE           Parcela 3 de 5          R$ 13,44


      12/05     MERCADOLIVRE*MCUTILIDADES           Parcela 2 de 4          R$ 8,40


      02/06     MERCADOLIVRE*MERCADOLI              Parcela 2 de 5          R$ 15,56


      02/06     MERCADOLIVRE*MERCADOLI              Parcela 2 de 8         R$ 42,57


      06/06     MERCADOLIVRE*MASTERREMOTE           Parcela 2 de 6          R$ 19,99


      16/06     MERCADOLIVRE*MERCADOLIVRE                                   R$ 76,75


      21/06     MERCADOLIVRE*MERCADOLIVRE           Parcela 1 de 12        R$ 48,50


      21/06     MERCADOLIVRE*MERCADOLIVRE                                  R$ 301,67


      25/06     MERCADOLIVRE*MERCADOLI                                    R$ 402,60
                                               Heitor Luis Polidoro
                                            Vencimento: 17/07/2026


      Cartão Visa [************8978]

      Data      Movimentações                          Valor em R$


      25/06     MERCADOLIVRE*MERCADOLIVRE                R$ 201,41


      06/07     MERCADOLIVRE*MERCADOLI                   R$ 98,54

      Total                                             R$ 1.357,95
      """

      log =
        capture_log(fn ->
          transactions = PDFParser.parse(text, :mercado_pago_card)
          assert length(transactions) == 16
        end)

      refute log =~ "reconciliation mismatch"
    end

    test "signs the fees in 'Movimentações na fatura' as charges while the fatura payment stays a credit" do
      # Verbatim "Movimentações na fatura" section of the real fatura de
      # agosto/2026 (vence 17/08/2026). Its own Resumo reads Consumos
      # R$ 936,60, Tarifas e encargos R$ 5,62, Multas por atraso R$ 27,16,
      # Juros do mês anterior R$ 34,23 and Total R$ 1.003,61 — so the four fee
      # rows below are part of what the fatura CHARGES, not credits.
      text = """
      Resumo da fatura

        Consumos de 13/07 a 12/08                 R$ 936,60    Juros do mês anterior            R$ 34,23

        Tarifas e encargos                          R$ 5,62    Pagamentos e créditos devolvidos R$ 1.357,95

        Multas por atraso                          R$ 27,16

        Total da fatura de julho                R$ 1.357,95

                                                               Total                            R$ 1.003,61

      Detalhes de consumo

      Movimentações na fatura

      Data      Movimentações                                             Valor em R$


      21/07     Pagamento da fatura de julho/2026                         R$ 1.357,95


      13/08     Multa por atraso                                             R$ 27,16


      13/08     IOF do rotativo                                              R$ 5,62


      13/08     Juros do rotativo                                            R$ 32,41


      13/08     Juros de mora                                                R$ 1,82



      Cartão Visa [****8978]

      Data      Movimentações                                             Valor em R$

      13/07     MERCADOLIVRE*COMPELECTRO                                    R$ 936,60

      Total                                                                R$ 936,60
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      by_description = Map.new(transactions, &{&1.description, &1.amount})

      # The genuine credit keeps its positive sign.
      assert by_description["Pagamento da fatura de julho/2026"] == Decimal.new("1357.95")

      # Every fee in the same section is a charge.
      assert by_description["Multa por atraso"] == Decimal.new("-27.16")
      assert by_description["IOF do rotativo"] == Decimal.new("-5.62")
      assert by_description["Juros do rotativo"] == Decimal.new("-32.41")
      assert by_description["Juros de mora"] == Decimal.new("-1.82")

      # The fatura's bottom line: charges sum to the statement's own Total of
      # R$ 1.003,61 (936,60 consumos + 67,01 of fees) only when the fees are
      # negative. This is the assertion that fails if the signs regress.
      charges =
        transactions
        |> Enum.filter(&Decimal.negative?(&1.amount))
        |> Enum.reduce(Decimal.new("0"), &Decimal.add(&2, &1.amount))

      assert Decimal.equal?(charges, Decimal.new("-1003.61"))

      # And because they now reconcile, the fatura parses without the
      # "silently dropped row" warning that the wrong signs provoked.
      log = capture_log(fn -> PDFParser.parse(text, :mercado_pago_card) end)
      refute log =~ "reconciliation mismatch"
    end

    test "keeps a 'Crédito concedido' row in the same section a credit" do
      # From the real fatura de setembro/2026, whose Resumo's "Pagamentos e
      # créditos devolvidos R$ 1.118,77" is exactly 1.003,61 + 37,16 + 78,00 —
      # proving these two rows are credits. A naive "only a line starting with
      # Pagamento is a credit" rule would wrongly charge them.
      text = """
      Movimentações na fatura

      Data      Movimentações                                              Valor em R$

      14/08     Pagamento da fatura de agosto/2026                          R$ 1.003,61

      17/08     Crédito concedido                                              R$ 37,16

      17/08     Crédito concedido                                             R$ 78,00

      Cartão Visa [****8978]
      Data      Movimentações                                              Valor em R$
      08/09     MERCADOLIVRE*MERCADOLIVRE                                    R$ 445,89
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      credits = Enum.filter(transactions, &(Decimal.compare(&1.amount, 0) == :gt))

      assert length(credits) == 3

      credits_total = Enum.reduce(credits, Decimal.new("0"), &Decimal.add(&2, &1.amount))
      assert Decimal.equal?(credits_total, Decimal.new("1118.77"))

      assert Enum.count(credits, &(&1.description == "Crédito concedido")) == 2
    end

    test "keeps a 'Reembolso' row in 'Movimentações na fatura' a credit" do
      # From the real fatura de dezembro/2026: a Mercado Livre refund credited
      # back to the card is listed next to the previous fatura's payment, and
      # the statement prints both as credits. Charging it would count the
      # refunded purchase twice.
      text = """
      Movimentações na fatura

      Data      Movimentações                                              Valor em R$

      16/11     Pagamento da fatura de novembro/2026                        R$ 1.889,50

      28/11     Reembolso MERCADOLIVRE*MERCADOLIVRE                            R$ 31,38

      Cartão Visa [****8978]
      Data      Movimentações                                              Valor em R$
      12/10     MERCADOLIVRE*TOTALMOBI                       Parcela 2 de 9   R$ 41,51
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      refund = Enum.find(transactions, &(&1.description == "Reembolso MERCADOLIVRE*MERCADOLIVRE"))

      assert refund.amount == Decimal.new("31.38")
    end

    test "defaults an unrecognised row in 'Movimentações na fatura' to a charge" do
      # The charge side of that section is open-ended, so a fee Mercado Pago has
      # not billed before must land as a charge rather than silently crediting
      # the account.
      text = """
      Movimentações na fatura

      13/08     Anuidade diferenciada                                        R$ 49,90

      Cartão Visa [****8978]
      01/03     LOJA                                                         R$ 10,00
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      fee = Enum.find(transactions, &(&1.description == "Anuidade diferenciada"))

      assert fee.amount == Decimal.new("-49.90")
    end

    test "does not parse a transaction-shaped line placed after the closing Total row, and a repeated 'Movimentações' banner mid-table does not re-enter :payment" do
      text = """
      Movimentações na fatura

      Cartão Visa [****1234]
      Data      Movimentações                          Valor em R$
      01/03     LOJA SEM PARCELA                        R$ 10,00
      Movimentações na fatura
      02/03     LOJA DOIS                                R$ 20,00
      Total                                             R$ 30,00

      Lançamentos futuros
      03/03     NAO DEVERIA SER LIDA                    R$ 999,00
      """

      transactions = PDFParser.parse(text, :mercado_pago_card)

      assert length(transactions) == 2
      assert Enum.all?(transactions, &Decimal.negative?(&1.amount))
      refute Enum.any?(transactions, &(&1.amount == Decimal.new("-999.00")))
    end
  end

  describe "extract_statement_meta/1" do
    test "extract_statement_meta pulls due date, total and competencia" do
      text = """
      Vencimento 15/06/2026
      01/06 UBER TRIP 27,90
      TOTAL DA FATURA EM REAL 3.812,40
      """

      meta = PDFParser.extract_statement_meta(text)
      assert meta.due_date == ~D[2026-06-15]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("3812.40"))
      assert meta.competencia == ~D[2026-06-01]
    end

    test "extract_statement_meta finds Vencimento when the date is separated from the label" do
      # Real Bradesco card layout: the "Vencimento" label and its date sit on
      # different lines with other content (the total) between them.
      text = """
      Total da fatura                                          Vencimento
      R$ 56,53                                                 10/03/2026

      Total da fatura em real                                  56,53
      """

      meta = PDFParser.extract_statement_meta(text)
      assert meta.due_date == ~D[2026-03-10]
      assert meta.competencia == ~D[2026-03-01]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("56.53"))
    end

    test "extract_statement_meta degrades to nils when absent" do
      meta = PDFParser.extract_statement_meta("no relevant lines")
      assert meta.due_date == nil
      assert meta.total_a_pagar == nil
    end

    test "extract_statement_meta on a Mercado Pago fatura ignores the decoy previous-cycle total" do
      # Real fatura text (pdftotext -layout output): note "Total da fatura de
      # junho" (a DIFFERENT, previous-cycle number) appears before the real
      # total — this must not be picked up.
      text = """
      Olá, Heitor Luis
      Essa é sua fatura de julho
      Total a pagar                            Vence em                      Limite total                 Saque total
                                               17/07/2026                    R$ 23.200,00                 R$ 50,00
      R$ 1.357,95

      Informações complementares
      Resumo da fatura

        Consumos de 13/06 a 12/07                               R$ 1.357,95                Juros do mês anterior                                           R$ 0,00

        Tarifas e encargos                                           R$ 0,00               Pagamentos e créditos devolvidos                            R$ 1.412,10

        Multas por atraso                                            R$ 0,00

        Total da fatura de junho                                 R$ 1.412,10


                                                                                            Total                                         R$ 1.357,95

      Heitor Luis Polidoro
      Vencimento: 17/07/2026
      """

      meta = PDFParser.extract_statement_meta(text)

      assert meta.due_date == ~D[2026-07-17]
      assert meta.competencia == ~D[2026-07-01]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("1357.95"))
    end

    test "extract_statement_meta on a Mercado Pago fatura ignores a decoy Total in a later, unrelated 'Lançamentos futuros' section" do
      # Real faturas carry a THIRD "Total ... R$" occurrence past the
      # "Resumo da fatura" section: the "Lançamentos futuros" section's own
      # unrelated total (a different value). Before this was scoped to the
      # "Resumo da fatura" section, extraction only got the right answer
      # because the correct occurrence happened to come first in document
      # order — this proves it's no longer coincidence-dependent.
      text = """
      Olá, Heitor Luis
      Essa é sua fatura de julho
      Total a pagar                            Vence em                      Limite total                 Saque total
                                               17/07/2026                    R$ 23.200,00                 R$ 50,00
      R$ 1.357,95

      Informações complementares
      Resumo da fatura

        Consumos de 13/06 a 12/07                               R$ 1.357,95                Juros do mês anterior                                           R$ 0,00

        Total da fatura de junho                                 R$ 1.412,10


                                                                                            Total                                         R$ 1.357,95

      Heitor Luis Polidoro
      Vencimento: 17/07/2026

      Lançamentos futuros

        Compras parceladas                            R$ 1.508,58

        Total                                        R$ 1.508,58
      """

      meta = PDFParser.extract_statement_meta(text)

      assert meta.due_date == ~D[2026-07-17]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("1357.95"))
    end

    test "extract_statement_meta on the Tauste fatura fixture returns due date 25/11/2026 and total 131.42 (not 18.99)" do
      text = File.read!("test/support/fixtures/files/tauste_fatura_2026_11.txt")

      meta = PDFParser.extract_statement_meta(text)

      assert meta.due_date == ~D[2026-11-25]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("131.42"))
      assert meta.competencia == ~D[2026-11-01]
    end

    test "extract_statement_meta on a Tauste fatura falls back to Valor total da fatura when Total desta Fatura is absent" do
      text =
        "test/support/fixtures/files/tauste_fatura_2026_11.txt"
        |> File.read!()
        |> String.replace("Total desta Fatura      R$ 131,42", "")

      meta = PDFParser.extract_statement_meta(text)

      assert meta.due_date == ~D[2026-11-25]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("131.42"))
      assert meta.competencia == ~D[2026-11-01]
    end
  end
end
