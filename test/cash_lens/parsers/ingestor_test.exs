defmodule CashLens.Parsers.IngestorTest do
  use CashLens.DataCase, async: false

  defp user, do: CashLens.Tenancy.current_user()
  import Mox
  alias CashLens.Parsers.Ingestor
  alias CashLens.Parsers.MercadoPagoPDFParser

  setup :verify_on_exit!

  @bb_sample "test/support/fixtures/files/bb_sample.csv"
  @mercado_pago_extrato "test/support/fixtures/files/mercado_pago_extrato_shapes.txt"
  @tauste_fatura "test/support/fixtures/files/tauste_fatura_2026_11.txt"

  describe "parse/2" do
    test "dispatches to bb_csv parser" do
      content = File.read!(@bb_sample)
      transactions = Ingestor.parse(content, "bb_csv")
      assert length(transactions) == 3
      assert Enum.any?(transactions, fn t -> t.description == "BB MM OURO" end)
    end

    test "dispatches to sem_parar_pdf parser" do
      content = "Plano Contratado: SEM PARAR 01/01/26 R$ 50,00"
      transactions = Ingestor.parse(content, "sem_parar_pdf")
      assert length(transactions) == 1
    end

    test "dispatches to bradesco_csv parser" do
      content =
        "﻿Data;Histórico;Docto.;Crédito (R$);Débito (R$);Saldo (R$)\n" <>
          "01/03/2026;COMPRA;000;;120,50;3.000,00\n"

      [tx] = Ingestor.parse(content, "bradesco_csv")
      assert tx.description == "COMPRA"
      assert tx.amount == Decimal.new("-120.50")
    end

    test "dispatches to ourocard_ofx parser" do
      content =
        "<STMTTRN><TRNTYPE>PAYMENT</TRNTYPE><DTPOSTED>20260415</DTPOSTED>" <>
          "<TRNAMT>-66.00</TRNAMT><MEMO>VALE EVENTOS   SAO PAULO  BR</MEMO></STMTTRN>"

      [tx] = Ingestor.parse(content, "ourocard_ofx")
      assert tx.description == "VALE EVENTOS SAO PAULO BR"
      assert tx.amount == Decimal.new("-66.00")
    end

    test "parse/2 routes mercado_pago_pdf to the MercadoPagoPDFParser" do
      content = File.read!(@mercado_pago_extrato)
      transactions = Ingestor.parse(content, "mercado_pago_pdf")

      assert transactions ==
               MercadoPagoPDFParser.parse(content, :mercado_pago_conta)

      assert length(transactions) == 7
      assert Enum.at(transactions, 2).date == ~D[2025-02-08]
      assert Enum.at(transactions, 2).description == "Compra de 2 produtos Mercado Livre"
      assert Decimal.equal?(Enum.at(transactions, 2).amount, Decimal.new("-48.51"))
    end

    test "returns error for unknown parser" do
      assert {:error, _} = Ingestor.parse("any", "unknown")
    end

    test "parse/2 routes ourocard_txt to the TXT parser" do
      content = """
      Vencimento      : 16.07.2026
      Total da fatura : R$ 537,82
      15.06.2026SCHOOL OF ROCK         SAO JOSE DOS  BR              537,82        0,00
      """

      [tx] = Ingestor.parse(content, "ourocard_txt")
      assert tx.date == ~D[2026-06-15]
      assert Decimal.equal?(tx.amount, Decimal.new("-537.82"))
    end

    test "expected_extensions and statement_meta handle ourocard_txt/.txt" do
      assert Ingestor.expected_extensions("ourocard_txt") == [".txt"]

      content = "Vencimento : 16.07.2026\nTotal da fatura : R$ 10,00\n"
      meta = Ingestor.statement_meta(content, "OUROCARD-Jul_26.txt")
      assert meta.due_date == ~D[2026-07-16]
      assert Decimal.equal?(meta.total_a_pagar, Decimal.new("10.00"))
    end

    test "parse/2 routes tauste_cartao_pdf to TaustePDFParser and expected_extensions returns [.pdf]" do
      content = File.read!(@tauste_fatura)
      transactions = Ingestor.parse(content, "tauste_cartao_pdf")

      assert transactions == [
               %{
                 date: ~D[2026-10-23],
                 time: nil,
                 description: "TAUSTE COLINAS PARC 1/3",
                 amount: Decimal.new("-131.42")
               }
             ]

      assert Ingestor.expected_extensions("tauste_cartao_pdf") == [".pdf"]
    end
  end

  describe "import_file/2" do
    import CashLens.AccountsFixtures
    import CashLens.CategoriesFixtures
    import CashLens.TransactionsFixtures
    import Ecto.Query

    test "imports CSV file successfully" do
      account = account_fixture(parser_type: "bb_csv")
      assert {:ok, %{imported: 3, failed: []}} = Ingestor.import_file(user(), account, @bb_sample)
      assert length(CashLens.Repo.all(CashLens.Transactions.Transaction)) == 3
    end

    test "does not import transactions dated in the future" do
      account = account_fixture(parser_type: "bb_csv")
      file_path = "test/support/fixtures/files/future_#{account.id}.csv"
      future = Date.utc_today() |> Date.add(60) |> Calendar.strftime("%d/%m/%Y")

      content =
        "Data,Dep,Term,Hist,Doc,Valor,\n" <>
          "01/01/2026,0,0,COMPRA PASSADA,1,-100.00,\n" <>
          "#{future},0,0,COMPRA FUTURA,1,-50.00,\n"

      File.write!(file_path, content)
      assert {:ok, %{imported: 1}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)

      descriptions =
        CashLens.Repo.all(CashLens.Transactions.Transaction) |> Enum.map(& &1.description)

      assert "COMPRA PASSADA" in descriptions
      refute "COMPRA FUTURA" in descriptions
    end

    test "handles unparseable files correctly" do
      account = account_fixture(parser_type: "standard_ofx")
      file_path = "test/support/fixtures/files/test_#{account.id}.ofx"
      File.write!(file_path, "invalid_data")
      # Most parsers will just return 0 transactions for garbage data
      assert {:ok, %{imported: 0}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "imports Latin1 encoded files" do
      account = account_fixture(parser_type: "bb_csv")
      file_path = "test/support/fixtures/files/latin1_#{account.id}.csv"
      # "Data,Valor,Hist\n" in Latin1
      content = <<68, 97, 116, 97, 44, 86, 97, 108, 111, 114, 44, 72, 105, 115, 116, 10>>
      File.write!(file_path, content)
      assert {:ok, %{imported: 0}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "adds periods for BB related accounts" do
      account = account_fixture(parser_type: "bb_csv")
      # Create related accounts
      account_fixture(name: "BB MM Ouro")
      account_fixture(name: "BB Rende Fácil")

      content =
        "Data,Dep,Term,Hist,Doc,Valor,\n01/01/2026,0,0,BB MM OURO,1,-100.00,\n02/01/2026,0,0,BB RENDE FACIL,1,50.00,\n"

      file_path = "test/support/fixtures/files/bb_related_#{account.id}.csv"
      File.write!(file_path, content)

      assert {:ok, %{imported: 2}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "adds periods for BB related accounts but handles missing accounts" do
      account = account_fixture(parser_type: "bb_csv")
      # DO NOT create related accounts

      content =
        "Data,Dep,Term,Hist,Doc,Valor,\n01/01/2026,0,0,BB MM OURO,1,-100.00,\n02/01/2026,0,0,BB RENDE FACIL,1,50.00,\n"

      file_path = "test/support/fixtures/files/bb_missing_#{account.id}.csv"
      File.write!(file_path, content)

      assert {:ok, %{imported: 2}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "quarantines rows that crash during entry preparation" do
      defmodule CrashingCategorizer do
        def categorize(_), do: raise("simulated crash")
      end

      Application.put_env(:cash_lens, :auto_categorizer, CrashingCategorizer)
      on_exit(fn -> Application.delete_env(:cash_lens, :auto_categorizer) end)

      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 0, failed: failed}} =
               Ingestor.import_file(user(), account, @bb_sample)

      assert length(failed) == 3
    end

    test "returns error when file cannot be read" do
      account = account_fixture()

      assert {:error, "Could not read file: enoent"} =
               Ingestor.import_file(user(), account, "non_existent_file.csv")
    end

    test "handles pdftotext failure branch" do
      # If parser_type is sem_parar_pdf but file is not a valid PDF or pdftotext fails
      account = account_fixture(parser_type: "sem_parar_pdf")
      file_path = "test/support/fixtures/files/fail_#{account.id}.pdf"
      content = "not a pdf content"
      File.write!(file_path, content)

      expect(CashLens.Parsers.PDFConverterMock, :convert, fn ^file_path ->
        {:error, :failed}
      end)

      # pdftotext will fail, returning the original content
      assert {:ok, %{imported: _}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "the operation id is not a dedup key: two rows sharing one id both persist" do
      # 101754796278 carries both 08-02-2025 / R$ -48,51 and 15-03-2025 / R$ 18,63
      # (a purchase and its refund sharing an order id). Dedup stays keyed on
      # date + description + amount, so neither row shadows the other.
      account = account_fixture(parser_type: "mercado_pago_pdf")
      file_path = "test/support/fixtures/files/mp_shared_id_#{account.id}.pdf"

      content =
        File.read!("test/support/fixtures/files/mercado_pago_extrato_shared_operation_id.txt")

      File.write!(file_path, content)
      on_exit(fn -> File.rm(file_path) end)

      expect(CashLens.Parsers.PDFConverterMock, :convert, fn ^file_path -> {:ok, content} end)

      assert {:ok, %{imported: 2, skipped: 0}} = Ingestor.import_file(user(), account, file_path)

      rows =
        CashLens.Transactions.Transaction
        |> CashLens.Repo.all()
        |> Enum.sort_by(& &1.date, Date)

      assert Enum.map(rows, & &1.date) == [~D[2025-02-08], ~D[2025-03-15]]

      assert Enum.map(rows, & &1.description) == [
               "Compra de 2 produtos Mercado Livre",
               "Reembolso Compra de 2 produtos"
             ]

      assert Enum.map(rows, &Decimal.to_string(&1.amount, :normal)) == ["-48.51", "18.63"]
    end

    test "prepare_content/3 sends a mercado_pago_pdf file through the PDF converter" do
      account = account_fixture(parser_type: "mercado_pago_pdf")
      file_path = "test/support/fixtures/files/mp_prepare_#{account.id}.pdf"
      File.write!(file_path, "%PDF-1.4 binary")
      on_exit(fn -> File.rm(file_path) end)

      expect(CashLens.Parsers.PDFConverterMock, :convert, fn ^file_path -> {:ok, "extracted"} end)

      assert Ingestor.prepare_content("%PDF-1.4 binary", account, file_path) == "extracted"
    end

    test "imports CSV with no transactions" do
      account = account_fixture(parser_type: "bb_csv")
      file_path = "test/support/fixtures/files/empty_#{account.id}.csv"
      File.write!(file_path, "Data,Dep,Term,Hist,Doc,Valor,\n")
      assert {:ok, %{imported: _}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "imports PDF using sem_parar_pdf parser_type" do
      account = account_fixture(parser_type: "sem_parar_pdf")
      file_path = "test/support/fixtures/files/sem_parar_#{account.id}.pdf"
      content = "Plano Contratado 01/01/26 R$ 10,00\n"
      File.write!(file_path, content)

      expect(CashLens.Parsers.PDFConverterMock, :convert, fn ^file_path ->
        {:ok, content}
      end)

      # Even if pdftotext fails, it falls back to content and parses
      assert {:ok, %{imported: _}} = Ingestor.import_file(user(), account, file_path)
      File.rm!(file_path)
    end

    test "handles unknown file extension with generic fallback" do
      account = account_fixture(parser_type: "bb_csv")
      file_path = "test/support/fixtures/files/generic_#{account.id}.txt"
      on_exit(fn -> File.rm(file_path) end)
      File.write!(file_path, "Data,Dep,Term,Hist,Doc,Valor,\n")
      assert {:ok, %{imported: _}} = Ingestor.import_file(user(), account, file_path)
    end

    test "handles invalid UTF-8 by converting from Latin1" do
      account = account_fixture(parser_type: "bb_csv")
      file_path = "test/support/fixtures/files/invalid_utf8_#{account.id}.csv"
      on_exit(fn -> File.rm(file_path) end)
      # \xE1 is 'á' in Latin1 but invalid in UTF-8
      content = "Data,Dep,Term,Hist,Doc,Valor,\n01/01/2026,0,0,M\xE1-formado,1,-10.00,\n"
      File.write!(file_path, content)

      assert {:ok, %{imported: _}} = Ingestor.import_file(user(), account, file_path)

      tx = CashLens.Repo.one(CashLens.Transactions.Transaction)
      assert tx.description == "M\u00E1-formado"
    end

    test "links an imported credit-card batch to an existing Cartão de Crédito payment" do
      category = category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})
      checking = account_fixture(%{is_credit_card: false})
      card = account_fixture(%{is_credit_card: true, parser_type: "bb_csv"})

      # bb_sample.csv totals 324.50 across its 3 rows (see other tests in this file).
      _payment =
        transaction_fixture(%{
          account_id: checking.id,
          category_id: category.id,
          amount: "324.50",
          date: ~D[2026-02-24],
          description: "pagamento fatura"
        })

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), card, @bb_sample)

      linked_count =
        CashLens.Repo.aggregate(
          from(t in CashLens.Transactions.Transaction,
            where: t.account_id == ^card.id and not is_nil(t.parent_transaction_id)
          ),
          :count
        )

      assert linked_count == 3
    end

    test "importing a credit-card file creates a statement and stamps import_batch_id" do
      account = account_fixture(%{is_credit_card: true, parser_type: "bb_csv"})

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)

      assert [statement] = CashLens.Repo.all(CashLens.CreditCards.Statement)
      assert statement.account_id == account.id
      assert statement.source_file == "bb_sample.csv"

      stamped =
        CashLens.Repo.all(
          from t in CashLens.Transactions.Transaction,
            where: t.account_id == ^account.id and t.import_batch_id == ^statement.id
        )

      assert length(stamped) == 3
    end

    test "does not create a statement for non-credit-card accounts" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)

      assert CashLens.Repo.all(CashLens.CreditCards.Statement) == []

      transactions = CashLens.Repo.all(CashLens.Transactions.Transaction)
      assert Enum.all?(transactions, &is_nil(&1.import_batch_id))
    end

    test "non-boleto import uses the account's cycle for competência" do
      account =
        CashLens.AccountsFixtures.account_fixture(%{
          is_credit_card: true,
          parser_type: "ourocard_txt",
          closing_day: 3,
          due_day: 10
        })

      # A .txt with NO Vencimento line, one transaction dated 27/01 -> cycle -> Fev/26.
      content = "27.01.2026COMPRA          SAO PAULO   BR              50,00        0,00\n"
      path = Path.join(System.tmp_dir!(), "nb_#{System.unique_integer([:positive])}.txt")
      File.write!(path, content)

      {:ok, %{imported: 1}} = Ingestor.import_file(user(), account, path)

      [s] =
        CashLens.Repo.all(
          from s in CashLens.CreditCards.Statement, where: s.account_id == ^account.id
        )

      assert s.due_date == nil
      assert s.competencia == ~D[2026-02-01]
    end

    test "importing a boleto absorbs an eligible earlier pending statement" do
      account = account_fixture(%{is_credit_card: true, parser_type: "ourocard_txt"})

      # Pre-seed a PENDING statement (no Vencimento), earlier competência, total 3.40.
      pending =
        CashLens.CreditCardsFixtures.statement_fixture(%{
          account: account,
          due_date: nil,
          competencia: ~D[2026-01-01],
          total_a_pagar: Decimal.new("3.40")
        })

      # A .txt boleto: Vencimento 10.03.2026, Total da fatura 56,53, one line item 53,13
      # (the TXT parser negates -> -53.13). 56.53 - |−53.13| = 3.40 == pending.total -> absorbs.
      content = """
      Vencimento      : 10.03.2026
      Total da fatura : R$ 56,53

      20.02.2026COMPRA TESTE          SAO PAULO   BR              53,13        0,00
      """

      path = Path.join(System.tmp_dir!(), "boleto_#{System.unique_integer([:positive])}.txt")
      File.write!(path, content)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{imported: 1}} = Ingestor.import_file(user(), account, path)

      assert CashLens.CreditCards.get_statement!(user(), pending.id).absorbed_by_statement_id !=
               nil
    end

    test "dry_run: true returns the same counts a real import would, with zero writes" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3, skipped: 0, failed: []}} =
               Ingestor.import_file(user(), account, @bb_sample, dry_run: true)

      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 0

      assert {:ok, %{imported: 3, skipped: 0, failed: []}} =
               Ingestor.import_file(user(), account, @bb_sample)

      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 3
    end

    test "dry_run: true reports rows already present as skipped, without inserting anything" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)
      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 3

      assert {:ok, %{imported: 0, skipped: 3, failed: []}} =
               Ingestor.import_file(user(), account, @bb_sample, dry_run: true)

      # Still exactly 3 — the dry run above did not insert or delete anything.
      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 3
    end

    test "dry_run: true does not create a credit-card statement" do
      # Statement creation is driven purely by `account.is_credit_card`, not
      # by file type (see the existing test right above this describe block,
      # "importing a credit-card file creates a statement and stamps
      # import_batch_id", which uses this exact same CSV+is_credit_card
      # combination for a REAL import) — so no PDF fixture is needed here.
      account = account_fixture(is_credit_card: true, parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} =
               Ingestor.import_file(user(), account, @bb_sample, dry_run: true)

      assert CashLens.Repo.aggregate(CashLens.CreditCards.Statement, :count) == 0
      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 0
    end

    test "dry_run: true returns one preview row per prepared entry, all new on a virgin DB" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, summary} = Ingestor.import_file(user(), account, @bb_sample, dry_run: true)

      assert length(summary.preview) == summary.imported + summary.skipped

      Enum.each(summary.preview, fn row ->
        assert Map.has_key?(row, :date)
        assert Map.has_key?(row, :description)
        assert Map.has_key?(row, :amount)
        assert row.status in [:new, :duplicate]
        assert Map.has_key?(row, :fingerprint)
      end)

      assert Enum.all?(summary.preview, &(&1.status == :new))
      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == 0
    end

    test "dry_run: true marks every row as duplicate after a real import, writing nothing" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)
      before = CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count)

      assert {:ok, summary} = Ingestor.import_file(user(), account, @bb_sample, dry_run: true)

      assert summary.imported == 0
      assert length(summary.preview) == 3
      assert Enum.all?(summary.preview, &(&1.status == :duplicate))
      assert CashLens.Repo.aggregate(CashLens.Transactions.Transaction, :count) == before
    end

    test "the real import result carries no :preview key" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, summary} = Ingestor.import_file(user(), account, @bb_sample)

      refute Map.has_key?(summary, :preview)
    end

    test "preview_file/3 carries the preview rows too" do
      account = account_fixture(parser_type: "bb_csv")

      assert {{:ok, summary}, claimed} =
               Ingestor.preview_file(user(), account, @bb_sample, MapSet.new())

      assert length(summary.preview) == 3
      assert Enum.count(claimed, &is_binary/1) == 3
    end
  end

  describe "duplicate-safe re-import" do
    import CashLens.AccountsFixtures
    import Ecto.Query
    alias CashLens.Transactions.Transaction

    test "importing the same OFX fatura twice yields no duplicates and reports skips" do
      account = account_fixture(parser_type: "ourocard_ofx")

      ofx = """
      <STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20260415</DTPOSTED>
      <TRNAMT>-66.00</TRNAMT><MEMO>VALE EVENTOS   SAO PAULO  BR</MEMO></STMTTRN>
      <STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20260416</DTPOSTED>
      <TRNAMT>-12.50</TRNAMT><MEMO>PADARIA SAO JOSE</MEMO></STMTTRN>
      """

      file_path = "test/support/fixtures/files/fatura_#{account.id}.ofx"
      File.write!(file_path, ofx)
      on_exit(fn -> File.rm(file_path) end)

      assert {:ok, %{imported: 2, skipped: 0}} = Ingestor.import_file(user(), account, file_path)
      assert {:ok, %{imported: 0, skipped: 2}} = Ingestor.import_file(user(), account, file_path)

      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "re-importing a card statement stamps the rows that already existed" do
      account = account_fixture(parser_type: "ourocard_ofx", is_credit_card: true)

      ofx = """
      <STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20260415</DTPOSTED>
      <TRNAMT>-66.00</TRNAMT><MEMO>VALE EVENTOS   SAO PAULO  BR</MEMO></STMTTRN>
      <STMTTRN><TRNTYPE>DEBIT</TRNTYPE><DTPOSTED>20260416</DTPOSTED>
      <TRNAMT>-12.50</TRNAMT><MEMO>PADARIA SAO JOSE</MEMO></STMTTRN>
      """

      file_path = "test/support/fixtures/files/restamp_#{account.id}.ofx"
      File.write!(file_path, ofx)
      on_exit(fn -> File.rm(file_path) end)

      assert {:ok, %{imported: 2}} = Ingestor.import_file(user(), account, file_path)

      # Orphan the rows, reproducing a statement imported before the file was
      # re-run: the transactions exist, no statement claims them.
      Repo.update_all(Transaction, set: [import_batch_id: nil])

      assert {:ok, %{imported: 0, skipped: 2}} = Ingestor.import_file(user(), account, file_path)

      statements = Repo.all(CashLens.CreditCards.Statement)
      latest = Enum.max_by(statements, & &1.inserted_at)

      stamped =
        Repo.aggregate(
          from(t in Transaction, where: t.import_batch_id == ^latest.id),
          :count
        )

      # Both rows belong to the cycle, even though neither was inserted.
      assert stamped == 2
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "date-only re-import with amount-scale drift still dedupes" do
      account = account_fixture(parser_type: "ourocard_ofx")

      # Both runs are a credit-style date-only DTPOSTED (no time): the stable
      # 00:00:00 default makes them share a base key. Amount scale drifts
      # (-66.00 vs -66.0) but integer-cents canonicalization keeps the key
      # identical -> re-import dedupes. This is the original duplication
      # root-cause scenario, now fixed by the stable time default.
      first = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-66.00</TRNAMT>\
      <MEMO>VALE EVENTOS SAO PAULO BR</MEMO></STMTTRN>
      """

      second = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-66.0</TRNAMT>\
      <MEMO>VALE EVENTOS SAO PAULO BR</MEMO></STMTTRN>
      """

      p1 = "test/support/fixtures/files/drift1_#{account.id}.ofx"
      p2 = "test/support/fixtures/files/drift2_#{account.id}.ofx"
      File.write!(p1, first)
      File.write!(p2, second)
      on_exit(fn -> File.rm(p1) && File.rm(p2) end)

      assert {:ok, %{imported: 1, skipped: 0}} = Ingestor.import_file(user(), account, p1)
      assert {:ok, %{imported: 0, skipped: 1}} = Ingestor.import_file(user(), account, p2)

      assert Repo.aggregate(Transaction, :count) == 1
    end

    test "two genuinely identical same-day charges are both preserved (occurrence index)" do
      account = account_fixture(parser_type: "ourocard_ofx")

      # Two identical lines in one fatura: same date, amount and merchant. These
      # are distinct real purchases and must BOTH be kept (indices 0 and 1).
      ofx = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-48.00</TRNAMT>\
      <MEMO>JULIO CESAR DE SAO JOSE</MEMO></STMTTRN>
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-48.00</TRNAMT>\
      <MEMO>JULIO CESAR DE SAO JOSE</MEMO></STMTTRN>
      """

      path = "test/support/fixtures/files/twins_#{account.id}.ofx"
      File.write!(path, ofx)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{imported: 2, skipped: 0}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2

      # Re-importing the exact same fatura reproduces indices 0 and 1, so BOTH
      # collide with the stored rows: zero new rows, both reported skipped.
      assert {:ok, %{imported: 0, skipped: 2}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "two identical same-day credit à-vista charges are both preserved" do
      account = account_fixture(parser_type: "ourocard_ofx")

      # Credit (à-vista) OFX postings are date-only, so both lines normalize to
      # the stable time 00:00:00 -> identical base key. They are distinct real
      # purchases and must BOTH survive via occurrence indices 0 and 1.
      ofx = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-79.90</TRNAMT>\
      <MEMO>LIVRARIA CULTURA SP</MEMO></STMTTRN>
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-79.90</TRNAMT>\
      <MEMO>LIVRARIA CULTURA SP</MEMO></STMTTRN>
      """

      path = "test/support/fixtures/files/credit_twins_#{account.id}.ofx"
      File.write!(path, ofx)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{imported: 2, skipped: 0}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2

      # Re-importing the exact same fatura reproduces times (00:00:00) AND
      # ordinals (0, 1), so both collide: zero duplicates.
      assert {:ok, %{imported: 0, skipped: 2}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "same-day same-amount debit charges at distinct times are both preserved" do
      account = account_fixture(parser_type: "ourocard_ofx")

      # Two debit charges with REAL distinct times get distinct base keys via the
      # time discriminator (each at occurrence index 0) and are both preserved.
      ofx = """
      <STMTTRN><DTPOSTED>20260415083000</DTPOSTED><TRNAMT>-15.00</TRNAMT>\
      <MEMO>METRO SP</MEMO></STMTTRN>
      <STMTTRN><DTPOSTED>20260415173000</DTPOSTED><TRNAMT>-15.00</TRNAMT>\
      <MEMO>METRO SP</MEMO></STMTTRN>
      """

      path = "test/support/fixtures/files/debit_times_#{account.id}.ofx"
      File.write!(path, ofx)
      on_exit(fn -> File.rm(path) end)

      assert {:ok, %{imported: 2, skipped: 0}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2

      # Re-import reproduces the same times -> same fingerprints -> zero dups.
      assert {:ok, %{imported: 0, skipped: 2}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "occurrence index accounts for rows already stored across separate imports" do
      account = account_fixture(parser_type: "ourocard_ofx")

      one = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-10.00</TRNAMT>\
      <MEMO>CAFE</MEMO></STMTTRN>
      """

      two = """
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-10.00</TRNAMT>\
      <MEMO>CAFE</MEMO></STMTTRN>
      <STMTTRN><DTPOSTED>20260415</DTPOSTED><TRNAMT>-10.00</TRNAMT>\
      <MEMO>CAFE</MEMO></STMTTRN>
      """

      p1 = "test/support/fixtures/files/seq1_#{account.id}.ofx"
      p2 = "test/support/fixtures/files/seq2_#{account.id}.ofx"
      File.write!(p1, one)
      File.write!(p2, two)
      on_exit(fn -> File.rm(p1) && File.rm(p2) end)

      # First import stores one row at index 0.
      assert {:ok, %{imported: 1, skipped: 0}} = Ingestor.import_file(user(), account, p1)

      # Second import has two identical lines: the first matches the stored index
      # 0 (skipped), the second takes index 1 but repeats the stored row's date and
      # amount from an earlier import, so it waits for review instead of inserting.
      assert {:ok, %{imported: 0, skipped: 1, pending: 1}} =
               Ingestor.import_file(user(), account, p2)

      assert Repo.aggregate(Transaction, :count) == 1
    end
  end

  describe "possible duplicates (same account, date and amount from an earlier import)" do
    import CashLens.AccountsFixtures
    import Ecto.Query
    alias CashLens.Transactions.PendingImportRow
    alias CashLens.Transactions.Transaction

    defp ofx_file(account, name, lines) do
      body =
        Enum.map_join(lines, "\n", fn {date, amount, memo} ->
          "<STMTTRN><DTPOSTED>#{date}</DTPOSTED><TRNAMT>#{amount}</TRNAMT><MEMO>#{memo}</MEMO></STMTTRN>"
        end)

      path = "test/support/fixtures/files/#{name}_#{account.id}.ofx"
      File.write!(path, body)
      on_exit(fn -> File.rm(path) end)
      path
    end

    setup do
      %{account: account_fixture(parser_type: "ourocard_ofx")}
    end

    test "a row repeating date and amount with another description is parked, not inserted",
         %{account: account} do
      first = ofx_file(account, "pd1", [{"20260416", "-3273.10", "PROVISAO GASTO CART CRED"}])
      second = ofx_file(account, "pd2", [{"20260416", "-3273.10", "GASTOS CARTAO DE CREDITO"}])

      assert {:ok, %{imported: 1, pending: 0}} = Ingestor.import_file(user(), account, first)

      assert {:ok, %{imported: 0, skipped: 0, pending: 1, failed: []}} =
               Ingestor.import_file(user(), account, second)

      assert Repo.aggregate(Transaction, :count) == 1
      [pending] = Repo.all(PendingImportRow)
      [existing] = Repo.all(Transaction)
      assert pending.matched_transaction_id == existing.id
      assert pending.description == "GASTOS CARTAO DE CREDITO"
      assert pending.account_id == account.id
      assert pending.source_file == Path.basename(second)
    end

    test "re-importing a file that has a pending row flags nothing new", %{account: account} do
      first = ofx_file(account, "pd1", [{"20260416", "-10.00", "A"}])
      second = ofx_file(account, "pd2", [{"20260416", "-10.00", "B"}])

      Ingestor.import_file(user(), account, first)
      assert {:ok, %{pending: 1}} = Ingestor.import_file(user(), account, second)

      assert {:ok, %{imported: 0, skipped: 1, pending: 0}} =
               Ingestor.import_file(user(), account, second)

      assert Repo.aggregate(PendingImportRow, :count) == 1
    end

    test "an identical re-import creates no pending rows", %{account: account} do
      path = ofx_file(account, "same", [{"20260416", "-10.00", "A"}, {"20260417", "-5.00", "B"}])

      assert {:ok, %{imported: 2, pending: 0}} = Ingestor.import_file(user(), account, path)

      assert {:ok, %{imported: 0, skipped: 2, pending: 0}} =
               Ingestor.import_file(user(), account, path)

      assert Repo.aggregate(PendingImportRow, :count) == 0
      assert Repo.aggregate(Transaction, :count) == 2
    end

    test "repeated identical lines inside one new file import together", %{account: account} do
      path = ofx_file(account, "twins", [{"20260416", "-7.00", "X"}, {"20260416", "-7.00", "X"}])

      assert {:ok, %{imported: 2, pending: 0}} = Ingestor.import_file(user(), account, path)
      assert Repo.aggregate(PendingImportRow, :count) == 0
    end

    test "same date and amount with different descriptions in one new file import together",
         %{account: account} do
      path = ofx_file(account, "mix", [{"20260416", "-7.00", "X"}, {"20260416", "-7.00", "Y"}])

      assert {:ok, %{imported: 2, pending: 0}} = Ingestor.import_file(user(), account, path)
    end

    test "unmatched rows still import; a different amount or date is not a match",
         %{account: account} do
      first = ofx_file(account, "pd1", [{"20260416", "-10.00", "A"}])

      second =
        ofx_file(account, "pd2", [
          {"20260416", "-11.00", "A"},
          {"20260417", "-10.00", "A"},
          {"20260416", "-10.00", "A2"}
        ])

      Ingestor.import_file(user(), account, first)

      assert {:ok, %{imported: 2, pending: 1}} = Ingestor.import_file(user(), account, second)
    end

    test "another account's transaction is not a match", %{account: account} do
      other = account_fixture(parser_type: "ourocard_ofx")
      first = ofx_file(other, "pd1", [{"20260416", "-10.00", "A"}])
      second = ofx_file(account, "pd2", [{"20260416", "-10.00", "B"}])

      Ingestor.import_file(user(), other, first)

      assert {:ok, %{imported: 1, pending: 0}} = Ingestor.import_file(user(), account, second)
    end

    test "the oldest matching transaction is the recorded match", %{account: account} do
      one = ofx_file(account, "pd1", [{"20260416", "-10.00", "A"}])
      two = ofx_file(account, "pd2", [{"20260416", "-10.00", "Z"}])
      three = ofx_file(account, "pd3", [{"20260416", "-10.00", "C"}])

      Ingestor.import_file(user(), account, one)
      [oldest] = Repo.all(Transaction)
      Repo.update_all(Transaction, set: [inserted_at: ~U[2026-01-01 00:00:00Z]])

      # Add a second, newer stored row with the same date and amount.
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: account.id,
        date: ~D[2026-04-16],
        amount: "-10.00",
        description: "NEWER"
      })

      assert {:ok, %{pending: 1}} = Ingestor.import_file(user(), account, two)
      Ingestor.import_file(user(), account, three)

      for description <- ["Z", "C"] do
        pending = Repo.get_by!(PendingImportRow, description: description)
        assert pending.matched_transaction_id == oldest.id
      end
    end

    test "dry run marks the row :possible_duplicate, counts it and writes nothing",
         %{account: account} do
      first = ofx_file(account, "pd1", [{"20260416", "-10.00", "A"}])

      second =
        ofx_file(account, "pd2", [
          {"20260416", "-10.00", "B"},
          {"20260418", "-1.00", "N"},
          {"20260416", "-10.00", "A"}
        ])

      Ingestor.import_file(user(), account, first)

      assert {:ok, summary} = Ingestor.import_file(user(), account, second, dry_run: true)

      assert %{imported: 1, skipped: 1, pending: 1} = summary
      assert Enum.map(summary.preview, & &1.status) == [:possible_duplicate, :new, :duplicate]
      assert Repo.aggregate(PendingImportRow, :count) == 0
      assert Repo.aggregate(Transaction, :count) == 1
    end

    test "preview_file flags a row repeating an earlier file of the same run",
         %{account: account} do
      one = ofx_file(account, "pd1", [{"20260416", "-10.00", "A"}])
      two = ofx_file(account, "pd2", [{"20260416", "-10.00", "B"}])

      assert {{:ok, %{pending: 0}}, claimed} =
               Ingestor.preview_file(user(), account, one, MapSet.new())

      assert {{:ok, %{imported: 0, pending: 1} = s}, _} =
               Ingestor.preview_file(user(), account, two, claimed)

      assert [%{status: :possible_duplicate}] = s.preview
    end

    test "import_directory sums the pending count", %{account: account} do
      dir = Path.join(System.tmp_dir!(), "pd_dir_#{account.id}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf(dir) end)

      File.write!(
        Path.join(dir, "a.ofx"),
        "<STMTTRN><DTPOSTED>20260416</DTPOSTED><TRNAMT>-10.00</TRNAMT><MEMO>A</MEMO></STMTTRN>"
      )

      first = ofx_file(account, "seed", [{"20260416", "-10.00", "S"}])
      Ingestor.import_file(user(), account, first)

      assert {:ok, %{imported: 0, pending: 1}} = Ingestor.import_directory(user(), account, dir)
    end
  end

  describe "expected_extensions/1" do
    test "maps csv parsers to .csv" do
      assert Ingestor.expected_extensions("bradesco_csv") == [".csv"]
      assert Ingestor.expected_extensions("bb_csv") == [".csv"]
    end

    test "maps ofx parsers to .ofx" do
      assert Ingestor.expected_extensions("ourocard_ofx") == [".ofx"]
      assert Ingestor.expected_extensions("standard_ofx") == [".ofx"]
    end

    test "maps pdf parser to .pdf" do
      assert Ingestor.expected_extensions("sem_parar_pdf") == [".pdf"]
    end

    test "expected_extensions/1 offers only PDFs to a mercado_pago_pdf folder" do
      assert Ingestor.expected_extensions("mercado_pago_pdf") == [".pdf"]

      # A Mercado Pago folder holds both the legacy monthly CSVs and the PDFs.
      # With parser: mercado_pago_pdf declared, the guard makes the CSVs inert.
      files = ["2025-01.csv", "pdf_260922100712.pdf", "2025-02.csv", "pdf_260922100732.pdf"]
      extensions = Ingestor.expected_extensions("mercado_pago_pdf")

      assert Enum.filter(files, &(Path.extname(&1) in extensions)) == [
               "pdf_260922100712.pdf",
               "pdf_260922100732.pdf"
             ]
    end

    test "expected_extensions/1 recognizes mercadopago_cartao_pdf as a PDF parser" do
      assert Ingestor.expected_extensions("mercadopago_cartao_pdf") == [".pdf"]
    end

    test "returns empty list for unknown parser" do
      assert Ingestor.expected_extensions("unknown") == []
      assert Ingestor.expected_extensions(nil) == []
    end
  end

  describe "import_directory/2" do
    import CashLens.AccountsFixtures

    setup do
      tmp_dir =
        Path.join(System.tmp_dir!(), "ingestor_test_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf(tmp_dir) end)
      {:ok, tmp_dir: tmp_dir}
    end

    test "imports all supported files from a directory", %{tmp_dir: tmp_dir} do
      account = account_fixture(parser_type: "bb_csv")
      File.cp!(@bb_sample, Path.join(tmp_dir, "sample.csv"))

      assert {:ok, %{imported: _}} = Ingestor.import_directory(user(), account, tmp_dir)
    end

    test "returns error for a non-directory path" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:error, "Path is not a directory"} =
               Ingestor.import_directory(user(), account, "/nonexistent/path")
    end

    test "skips unsupported file types", %{tmp_dir: tmp_dir} do
      account = account_fixture(parser_type: "bb_csv")
      File.write!(Path.join(tmp_dir, "readme.doc"), "ignored")

      assert {:ok, %{imported: _}} = Ingestor.import_directory(user(), account, tmp_dir)
    end

    test "returns error summary when files fail to import", %{tmp_dir: tmp_dir} do
      account = account_fixture(parser_type: "unknown_parser")
      File.write!(Path.join(tmp_dir, "file.csv"), "Data,Dep,Term,Hist,Doc,Valor,\n")

      assert {:error, msg} = Ingestor.import_directory(user(), account, tmp_dir)
      assert msg =~ "files failed to import"
    end
  end

  describe "an import refreshes the registered monthly accounts" do
    use Oban.Testing, repo: CashLens.Repo

    import CashLens.AccountsFixtures

    alias CashLens.Workers.SyncRecurringWorker

    test "a real import queues the sync" do
      # Detection reads transactions, so an import is the moment its answer can
      # have changed. On a button, the forecast described last season's bills
      # until someone remembered to press it.
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)

      assert_enqueued(
        worker: SyncRecurringWorker,
        args: %{user_id: CashLens.Tenancy.current_user().id}
      )
    end

    test "a dry run queues nothing: it wrote no history to re-derive from" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, _} = Ingestor.import_file(user(), account, @bb_sample, dry_run: true)
      refute_enqueued(worker: SyncRecurringWorker)
    end

    test "an import that wrote nothing queues nothing" do
      account = account_fixture(parser_type: "bb_csv")

      assert {:ok, %{imported: 3}} = Ingestor.import_file(user(), account, @bb_sample)
      Oban.drain_queue(queue: :default, with_scheduled: true)

      assert {:ok, %{imported: 0}} = Ingestor.import_file(user(), account, @bb_sample)
      refute_enqueued(worker: SyncRecurringWorker)
    end
  end
end
