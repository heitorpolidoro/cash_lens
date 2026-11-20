defmodule CashLens.Parsers.Ingestor do
  @moduledoc """
  Main entry point for statement ingestion. Detects format and dispatches to correct parser.
  """
  require Logger
  alias CashLens.Accounting
  alias CashLens.CreditCards.Matcher
  alias CashLens.Imports
  alias CashLens.Ownership
  alias CashLens.Parsers.CSVParser
  alias CashLens.Parsers.MercadoPagoPDFParser
  alias CashLens.Parsers.OFXParser
  alias CashLens.Parsers.OurocardTXTParser
  alias CashLens.Parsers.PDFParser
  alias CashLens.Parsers.TaustePDFParser
  alias CashLens.Transactions.AutoCategorizer
  alias CashLens.Transactions.PendingImportRow
  alias CashLens.Transactions.Transaction
  alias CashLens.Transactions.TransferMatcher
  alias CashLens.Transactions.TransferRuleApplier
  alias CashLens.Users.User
  alias CashLens.Workers.SyncRecurringWorker
  alias Ecto.UUID
  import Ecto.Query, only: [from: 2]

  # Parser types whose input is always a PDF, so the text must be extracted by
  # PDFConverter even when the file on disk is not named `.pdf`.
  @pdf_only_parsers [
    "sem_parar_pdf",
    "bradesco_cartao_pdf",
    "mercadopago_cartao_pdf",
    "mercado_pago_pdf",
    "tauste_cartao_pdf"
  ]

  # parser_type => {log label, parser module, parser variant}
  @parsers %{
    "bradesco_csv" => {"Bradesco CSV", CSVParser, :bradesco_csv},
    "bb_csv" => {"BB CSV", CSVParser, :bb},
    "mercado_pago_csv" => {"Mercado Pago CSV", CSVParser, :mercado_pago_csv},
    "mercado_pago_pdf" => {"Mercado Pago Conta PDF", MercadoPagoPDFParser, :mercado_pago_conta},
    "sem_parar_pdf" => {"Sem Parar PDF", PDFParser, :sem_parar},
    "bradesco_cartao_pdf" => {"Bradesco Cartao PDF", PDFParser, :bradesco_card},
    "mercadopago_cartao_pdf" => {"Mercado Pago Cartao PDF", PDFParser, :mercado_pago_card},
    "tauste_cartao_pdf" => {"Tauste Cartao PDF", TaustePDFParser, :tauste_card},
    "standard_ofx" => {"Standard OFX", OFXParser, :standard},
    "ourocard_ofx" => {"Ourocard OFX", OFXParser, :ourocard},
    "ourocard_txt" => {"Ourocard TXT", OurocardTXTParser, :ourocard}
  }

  @doc """
  Parses the content based on the provided parser_type.
  """
  def parse(content, parser_type) do
    case Map.fetch(@parsers, parser_type) do
      {:ok, {label, module, variant}} ->
        Logger.info("Using #{label} Parser")
        module.parse(content, variant)

      :error ->
        {:error, "Extrator não configurado ou não suportado para esta conta."}
    end
  end

  @doc """
  Returns the file extensions a given parser_type can handle. Used to guard
  against feeding e.g. an .ofx file to a CSV parser during folder imports.
  """
  def expected_extensions(parser_type) do
    case parser_type do
      t when t in ["bradesco_csv", "bb_csv", "mercado_pago_csv"] -> [".csv"]
      t when t in ["ourocard_ofx", "standard_ofx"] -> [".ofx"]
      t when t in @pdf_only_parsers -> [".pdf"]
      "ourocard_txt" -> [".txt"]
      _ -> []
    end
  end

  @doc """
  Reads a file, converts encoding/extracts text, parses and saves the transactions.
  Returns `{:ok, count}` or `{:error, reason}`.

  With `dry_run: true`, computes the same `%{imported:, skipped:, failed:}`
  a real call on the same input would return, using the same fingerprint
  logic, but performs zero writes (no transaction rows, no credit-card
  statement, no balance rebuild). The dry run additionally carries a
  `:preview` key: one row per prepared entry, in file order, shaped
  `%{date:, time:, description:, amount:, category_id:, fingerprint:,
  status: :new | :duplicate}`. Rows that failed preparation never became
  entries and stay in `failed` instead. The real (non-dry-run) path does
  **not** carry `:preview` — it keeps returning the three-key map.
  """
  def import_file(%User{} = user, account, file_path, opts \\ []) do
    notify_fn = Keyword.get(opts, :notify_fn)
    dry_run = Keyword.get(opts, :dry_run, false)

    case File.read(file_path) do
      {:ok, content} ->
        content
        |> process_imported_content(user, account, file_path, notify_fn, dry_run, opts)
        |> maybe_sync_recurring(user, dry_run)

      {:error, reason} ->
        message = "Could not read file: #{reason}"

        if dry_run == false,
          do: record_import(user, account, file_path, opts, {:error, message}, nil)

        {:error, message}
    end
  end

  # Detection reads transactions, so an import is the moment its answer can have
  # changed. A dry run wrote nothing, and a run that imported nothing changed no
  # history, so neither has anything to re-derive.
  defp maybe_sync_recurring({:ok, %{imported: imported}} = result, user, false)
       when imported > 0 do
    SyncRecurringWorker.enqueue(user.id)
    result
  end

  defp maybe_sync_recurring(result, _user, _dry_run), do: result

  @doc """
  Imports all supported files from a directory.
  """
  def import_directory(%User{} = user, account, dir_path) do
    if File.dir?(dir_path) do
      results =
        dir_path
        |> File.ls!()
        |> Enum.filter(&supported_file?(&1))
        |> Enum.map(fn filename ->
          path = Path.join(dir_path, filename)
          import_file(user, account, path)
        end)

      summarize_results(results)
    else
      {:error, "Path is not a directory"}
    end
  end

  defp supported_file?(filename) do
    ext = Path.extname(filename) |> String.downcase()
    ext in [".csv", ".ofx", ".pdf", ".txt"]
  end

  defp summarize_results(results) do
    {successes, errors} =
      Enum.split_with(results, fn
        {:ok, _} -> true
        _ -> false
      end)

    total_imported = successes |> Enum.map(fn {:ok, %{imported: n}} -> n end) |> Enum.sum()

    total_skipped =
      successes |> Enum.map(fn {:ok, s} -> Map.get(s, :skipped, 0) end) |> Enum.sum()

    total_pending =
      successes |> Enum.map(fn {:ok, s} -> Map.get(s, :pending, 0) end) |> Enum.sum()

    all_failed = successes |> Enum.flat_map(fn {:ok, %{failed: f}} -> f end)

    if Enum.empty?(errors) do
      {:ok,
       %{
         imported: total_imported,
         skipped: total_skipped,
         pending: total_pending,
         failed: all_failed
       }}
    else
      {:error,
       "#{length(errors)} files failed to import. Total transactions from successful files: #{total_imported}"}
    end
  end

  defp process_imported_content(raw_content, user, account, file_path, notify_fn, dry_run, opts) do
    content = prepare_content(raw_content, account, file_path)

    Logger.info("INGESTOR: #{account.parser_type} <- #{file_path} (#{account.name})")

    case parse(content, account.parser_type) do
      {:error, reason} ->
        Logger.error("INGESTOR: Parsing failed: #{reason}")
        # This branch is shared with the dry run (it sits above the `if dry_run`
        # below), so the recording carries an explicit non-dry-run guard.
        if dry_run == false,
          do: record_import(user, account, file_path, opts, {:error, reason}, nil)

        {:error, reason}

      transactions_data ->
        Logger.info("INGESTOR: Parser returned #{length(transactions_data)} transactions.")
        if notify_fn, do: notify_fn.(length(transactions_data))

        if dry_run do
          {result, _claimed} = preview_import(user, transactions_data, account.id, MapSet.new())
          result
        else
          statement_id =
            maybe_create_statement(user, account, content, file_path, transactions_data)

          {:ok, summary} =
            result =
            finalize_import(user, transactions_data, account.id, statement_id, file_path)

          record_import(user, account, file_path, opts, {:ok, summary}, raw_content)
          result
        end
    end
  end

  # Returns the new statement id for credit-card accounts (so rows can be
  # stamped and matched), or nil for regular accounts.
  defp maybe_create_statement(
         user,
         %{is_credit_card: true} = account,
         content,
         file_path,
         transactions
       ) do
    meta = statement_meta(content, file_path)

    {:ok, statement} =
      CashLens.CreditCards.create_statement(user, %{
        account_id: account.id,
        due_date: meta.due_date,
        total_a_pagar: meta.total_a_pagar,
        competencia: CashLens.CreditCards.competencia_for(account, meta, transactions),
        source_file: Path.basename(file_path)
      })

    statement.id
  end

  defp maybe_create_statement(_user, _account, _content, _file_path, _transactions), do: nil

  # Statement metadata (due date, total, competência) extracted from the file,
  # by source format. OFX carries a ledger balance; PDF a Vencimento + total;
  # anything else has none.
  def statement_meta(content, file_path) do
    cond do
      String.ends_with?(file_path, ".pdf") -> PDFParser.extract_statement_meta(content)
      String.ends_with?(file_path, ".ofx") -> OFXParser.extract_statement_meta(content)
      String.ends_with?(file_path, ".txt") -> OurocardTXTParser.extract_statement_meta(content)
      true -> %{due_date: nil, total_a_pagar: nil, competencia: nil}
    end
  end

  @doc """
  Reads and normalizes a file's content exactly like the importer does before
  parsing: PDF text extraction via the configured converter for `.pdf` files
  (or PDF-only parser types), UTF-8 normalization otherwise. Exposed so other
  callers (e.g. the backfill mix task) reproduce identical parser input.
  """
  def prepare_content(content, account, file_path) do
    if String.ends_with?(file_path, ".pdf") or
         account.parser_type in @pdf_only_parsers do
      converter = Application.get_env(:cash_lens, :pdf_converter)

      case converter.convert(file_path) do
        {:ok, text} -> text
        _ -> content
      end
    else
      ensure_utf8(content)
    end
  end

  defp ensure_utf8(content) do
    if String.valid?(content),
      do: content,
      else: :unicode.characters_to_binary(content, :latin1, :utf8)
  end

  defp finalize_import(user, transactions_data, account_id, statement_id, file_path) do
    transactions_data = reject_future_dated(transactions_data)

    {entries, failed} = prepare_entries(user, transactions_data, account_id, statement_id)

    # Rows that look like a stored transaction (same date and amount) are parked
    # for review instead of inserted; this runs before any insert, so rows of
    # this very file never count as "stored".
    {insertable, parked} = split_possible_duplicates(user, entries, account_id)
    pending_count = park_rows(user, parked, account_id, statement_id, file_path)

    {inserted_count, affected_account_ids} =
      process_entries(user, insertable, transactions_data, account_id, statement_id)

    # Rebuild balances for all affected accounts up to the current month/year

    Enum.each(affected_account_ids, fn acc_id ->
      Accounting.rebuild_account_balances(user, acc_id)
    end)

    # `skipped` makes silent dedupe misses observable: it is the number of prepared
    # input rows the unique index rejected as already-present (or in-batch dups),
    # i.e. entries that did not result in an insert. A future regression that lets
    # duplicates back in would surface as a non-zero `skipped` on re-import.
    skipped = length(entries) - inserted_count - pending_count

    {:ok, %{imported: inserted_count, skipped: skipped, pending: pending_count, failed: failed}}
  end

  # Splits prepared entries into `{insertable, parked}`. Entries whose
  # fingerprint is already stored (or already waiting as a pending row) stay on
  # the insertable side when stored — the unique index skips them as before —
  # and are dropped when pending (they are skipped too). `parked` pairs each
  # remaining entry that matches a stored transaction with that transaction.
  defp split_possible_duplicates(_user, [], _account_id), do: {[], []}

  defp split_possible_duplicates(user, entries, account_id) do
    fingerprints = Enum.map(entries, & &1.fingerprint)
    stored = existing_fingerprints(user, fingerprints)
    waiting = existing_pending_fingerprints(user, fingerprints)

    candidates =
      Enum.reject(
        entries,
        &(MapSet.member?(stored, &1.fingerprint) or waiting_entry?(waiting, &1))
      )

    matches = find_matches(user, account_id, candidates)

    {parked, kept} =
      entries
      |> Enum.reject(&waiting_entry?(waiting, &1))
      |> Enum.split_with(fn entry ->
        not MapSet.member?(stored, entry.fingerprint) and
          Map.has_key?(matches, match_key(entry.date, entry.amount))
      end)

    {kept, Enum.map(parked, &{&1, Map.fetch!(matches, match_key(&1.date, &1.amount))})}
  end

  defp waiting_entry?(waiting, entry), do: MapSet.member?(waiting, entry.fingerprint)

  defp match_key(date, amount),
    do: {date, amount |> Decimal.normalize() |> Decimal.to_string(:normal)}

  # Oldest stored transaction of the account for each (date, amount) of the
  # candidates, as `%{match_key => transaction}`.
  defp find_matches(_user, _account_id, []), do: %{}

  defp find_matches(user, account_id, candidates) do
    dates = candidates |> Enum.map(& &1.date) |> Enum.uniq()
    amounts = candidates |> Enum.map(& &1.amount) |> Enum.uniq()
    wanted = MapSet.new(candidates, &match_key(&1.date, &1.amount))

    from(t in Transaction,
      where: t.account_id == ^account_id and t.date in ^dates and t.amount in ^amounts,
      order_by: [asc: t.inserted_at, asc: t.id]
    )
    |> Ownership.scope(user)
    |> CashLens.Repo.all()
    |> Enum.reduce(%{}, fn transaction, acc ->
      key = match_key(transaction.date, transaction.amount)

      if MapSet.member?(wanted, key), do: Map.put_new(acc, key, transaction), else: acc
    end)
  end

  defp existing_pending_fingerprints(_user, []), do: MapSet.new()

  defp existing_pending_fingerprints(user, fingerprints) do
    from(p in PendingImportRow, where: p.fingerprint in ^fingerprints, select: p.fingerprint)
    |> Ownership.scope(user)
    |> CashLens.Repo.all()
    |> MapSet.new()
  end

  # Stores the parked rows; returns how many were actually stored (a pending
  # row with the same fingerprint is never duplicated).
  defp park_rows(_user, [], _account_id, _statement_id, _file_path), do: 0

  defp park_rows(user, parked, account_id, statement_id, file_path) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    rows =
      Enum.map(parked, fn {entry, matched} ->
        %{
          id: UUID.generate(),
          user_id: user.id,
          account_id: account_id,
          matched_transaction_id: matched.id,
          statement_id: statement_id,
          category_id: Map.get(entry, :category_id),
          date: entry.date,
          time: Map.get(entry, :time),
          description: entry.description,
          amount: entry.amount,
          fingerprint: entry.fingerprint,
          dedup_key: Map.get(entry, :dedup_key),
          source: Map.get(entry, :source),
          source_file: Path.basename(file_path),
          inserted_at: now,
          updated_at: now
        }
      end)

    {count, _} =
      CashLens.Repo.insert_all(PendingImportRow, rows,
        on_conflict: :nothing,
        conflict_target: [:user_id, :fingerprint]
      )

    count
  end

  @doc """
  Same as `import_file/3` with `dry_run: true`, but for one file within a
  multi-file dry-run batch (a `DirectoryImporter` preview of an account
  folder holding several files). `claimed_fingerprints` is the set of
  fingerprints already counted as "would be newly imported" by earlier files
  in this same run; it is threaded through and returned updated so the next
  file in the folder sees it too.

  This mirrors what the real import does across files: file 1's rows land in
  the DB (via `on_conflict: :nothing`) before file 2's insert runs, so an
  overlapping row in file 2 is correctly skipped. A dry run writes nothing,
  so without this threading, file 2's preview can't see file 1's rows and
  double-counts them as new. Only `DirectoryImporter`'s dry-run path should
  call this; single-file callers use `import_file/3`.

  The returned summary carries the same `:preview` rows `import_file/3` with
  `dry_run: true` returns.
  """
  def preview_file(%User{} = user, account, file_path, claimed_fingerprints) do
    case File.read(file_path) do
      {:ok, content} ->
        content = prepare_content(content, account, file_path)

        case parse(content, account.parser_type) do
          {:error, reason} ->
            {{:error, reason}, claimed_fingerprints}

          transactions_data ->
            preview_import(user, transactions_data, account.id, claimed_fingerprints)
        end

      {:error, reason} ->
        {{:error, "Could not read file: #{reason}"}, claimed_fingerprints}
    end
  end

  # Computes what a real import would do — same future-date filtering and
  # same `prepare_entries/3` (and therefore the same real dedup fingerprint)
  # `finalize_import/3` uses — but performs zero writes: no statement, no
  # transaction rows, no balance rebuild, no transfer/installment linking.
  # `imported` here means "would be newly imported"; `skipped` means "already
  # present" (a fingerprint that already exists in `transactions`, OR one
  # already claimed as new by an earlier file in this same dry-run batch via
  # `claimed_fingerprints`) — the same meaning `finalize_import/3`'s
  # `on_conflict: :nothing` insert would produce for the same input across
  # files. Returns `{{:ok, summary}, updated_claimed_fingerprints}`.
  defp preview_import(user, transactions_data, account_id, claimed_fingerprints) do
    transactions_data = reject_future_dated(transactions_data)

    {entries, failed} = prepare_entries(user, transactions_data, account_id, nil)

    fingerprints = Enum.map(entries, & &1.fingerprint)

    already_present =
      MapSet.union(
        existing_fingerprints(user, fingerprints),
        existing_pending_fingerprints(user, fingerprints)
      )

    candidates =
      Enum.reject(entries, fn entry ->
        MapSet.member?(already_present, entry.fingerprint) or
          MapSet.member?(claimed_fingerprints, entry.fingerprint)
      end)

    matches = find_matches(user, account_id, candidates)

    # `claimed` carries fingerprints and, as `{:date_amount, key}` tuples, the
    # date/amount of rows earlier files of this run would have inserted. The
    # latter are only added once the file is done: rows of one file never
    # count against each other.
    {new_count, skipped_count, pending_count, claimed, new_keys, reversed_preview} =
      Enum.reduce(entries, {0, 0, 0, claimed_fingerprints, [], []}, fn entry,
                                                                       {new, skipped, pending,
                                                                        claimed, keys, rows} ->
        key = match_key(entry.date, entry.amount)

        cond do
          MapSet.member?(already_present, entry.fingerprint) or
              MapSet.member?(claimed, entry.fingerprint) ->
            {new, skipped + 1, pending, claimed, keys, [preview_row(entry, :duplicate) | rows]}

          Map.has_key?(matches, key) or MapSet.member?(claimed_fingerprints, {:date_amount, key}) ->
            {new, skipped, pending + 1, MapSet.put(claimed, entry.fingerprint), keys,
             [preview_row(entry, :possible_duplicate) | rows]}

          true ->
            {new + 1, skipped, pending, MapSet.put(claimed, entry.fingerprint), [key | keys],
             [preview_row(entry, :new) | rows]}
        end
      end)

    updated_claimed =
      Enum.reduce(new_keys, claimed, &MapSet.put(&2, {:date_amount, &1}))

    summary = %{
      imported: new_count,
      skipped: skipped_count,
      pending: pending_count,
      failed: failed,
      preview: Enum.reverse(reversed_preview)
    }

    {{:ok, summary}, updated_claimed}
  end

  # One preview row per classified entry, derived from the very insert entry
  # the reduce above classified — never from a second parse. `:time` and
  # `:category_id` are optional: the entry is a changeset's `changes` map and
  # both keys are legitimately absent when the source row carries neither.
  defp preview_row(entry, status) do
    %{
      date: entry.date,
      time: Map.get(entry, :time),
      description: entry.description,
      amount: entry.amount,
      category_id: Map.get(entry, :category_id),
      fingerprint: entry.fingerprint,
      status: status
    }
  end

  # Never persist (or count as newly-importable) transactions dated in the
  # future — they have not happened yet. Shared by `finalize_import/3` and
  # `preview_import/3` so the real and dry-run paths can never silently
  # diverge on this rule.
  defp reject_future_dated(transactions_data) do
    today = Date.utc_today()
    Enum.reject(transactions_data, &(Date.compare(&1.date, today) == :gt))
  end

  defp existing_fingerprints(_user, []), do: MapSet.new()

  defp existing_fingerprints(user, fingerprints) do
    from(t in Transaction, where: t.fingerprint in ^fingerprints, select: t.fingerprint)
    |> Ownership.scope(user)
    |> CashLens.Repo.all()
    |> MapSet.new()
  end

  defp prepare_entries(user, transactions_data, account_id, statement_id) do
    now = DateTime.utc_now() |> DateTime.truncate(:second)

    {valid, failed} =
      transactions_data
      |> assign_occurrence_indices(account_id)
      |> Enum.map(fn {data, index} ->
        try do
          {:ok, prepare_transaction_entry(user, data, account_id, now, index, statement_id)}
        rescue
          e -> {:error, {data[:description] || "unknown", Exception.message(e)}}
        end
      end)
      |> Enum.split_with(fn
        {:ok, _} -> true
        _ -> false
      end)

    entries = Enum.map(valid, fn {:ok, entry} -> entry end)
    reasons = Enum.map(failed, fn {:error, reason} -> reason end)
    {entries, reasons}
  end

  # Computes the 0-based occurrence index of every incoming row among otherwise
  # identical rows (same dedup_key) *within this batch*, preserving input order.
  #
  # The index is the batch position only — the count of already-stored rows is
  # deliberately NOT added. That is what makes re-import dedupe correct: the N
  # identical lines of a statement always reproduce indices 0..N-1, so on
  # re-import they regenerate the exact fingerprints already on disk and the
  # unique index drops them (zero duplicates). Genuinely-distinct identical
  # lines that arrive together in one statement get distinct indices (0, 1, …)
  # and are all preserved.
  #
  # Cross-statement repeats (the same single line appearing again in a later,
  # separate import) collapse to index 0 and therefore collide with the stored
  # row — they are treated as duplicates. This is the intended, re-import-safe
  # default; the system cannot tell such a repeat apart from a true re-import,
  # so it errs toward not creating a duplicate.
  defp assign_occurrence_indices(transactions_data, account_id) do
    {tagged, _seen} =
      Enum.map_reduce(transactions_data, %{}, fn data, seen ->
        key = dedup_key_for(data, account_id)
        index = Map.get(seen, key, 0)
        {{data, index}, Map.put(seen, key, index + 1)}
      end)

    tagged
  end

  defp dedup_key_for(data, account_id) do
    data
    |> Map.put(:account_id, account_id)
    |> Transaction.dedup_key()
  end

  @doc """
  Inserts already prepared entries through the importer's own path (unique
  fingerprint, transfer rules with their mirrors, transfer matching) and returns
  `{inserted_count, affected_account_ids}`. Used when a pending possible
  duplicate is accepted as a separate charge. The caller rebuilds the balances.
  """
  def insert_prepared_entries(%User{} = user, entries) do
    {count, inserted} = batch_insert_transactions(user, entries)
    mirrors = TransferRuleApplier.apply_rules(user, inserted)
    matched = TransferMatcher.match_transfers(user, inserted ++ mirrors) || []

    account_ids =
      Enum.uniq(
        Enum.map(inserted, & &1.account_id) ++ Enum.map(mirrors, & &1.account_id) ++ matched
      )

    {count, account_ids}
  end

  defp process_entries(user, entries, _transactions_data, account_id, statement_id) do
    # 2. Batch Insert with on_conflict: :nothing
    # We use returning: true to get the actually inserted transactions for TransferMatcher.
    # `count` is the number of rows actually inserted (conflicts are not counted),
    # which lets the caller compute how many input rows were skipped as duplicates.
    {count, inserted_transactions} = batch_insert_transactions(user, entries)

    # `insert_all` drops conflicting rows silently, so a re-import of a
    # statement whose transactions already exist stamps nothing: the statement
    # is created and every one of its lines stays orphaned. Those rows are
    # known by the fingerprints that conflicted, so they are stamped here.
    statement_lines = claim_existing_lines(user, entries, inserted_transactions, statement_id)

    # 3. Apply transfer rules for newly inserted transactions, creating mirrors as needed
    mirror_transactions = TransferRuleApplier.apply_rules(user, inserted_transactions)

    # 3b. Try to link a freshly-imported credit-card invoice batch to an
    # existing "Cartão de Crédito" payment transaction.
    if statement_id do
      statement = CashLens.CreditCards.get_statement!(user, statement_id)
      CashLens.CreditCards.absorb_pending(user, statement)

      # The cycle's total is every line of the statement, not only the rows
      # this run happened to insert. Summing the inserted ones alone made a
      # re-import see a near-empty cycle and match against the wrong figure.
      line_total =
        Enum.reduce(statement_lines, Decimal.new(0), &Decimal.add(&2, &1.amount))

      Matcher.auto_link(user, statement, line_total)
    end

    # 4. Run TransferMatcher for new transactions (including mirrors) in batch
    matched_account_ids =
      TransferMatcher.match_transfers(user, inserted_transactions ++ mirror_transactions) || []

    # Note: installment detection runs once over the full set after the whole batch
    # import (see DirectoryImporter), because a purchase's parcels can span
    # multiple monthly statements and must be grouped together.

    # 5. Collect affected account IDs for balance rebuilding
    mirror_account_ids = Enum.map(mirror_transactions, & &1.account_id)

    all_affected_account_ids =
      [account_id | mirror_account_ids ++ matched_account_ids]
      |> Enum.uniq()

    {count, all_affected_account_ids}
  end

  defp prepare_transaction_entry(user, data, account_id, now, occurrence_index, statement_id) do
    categorizer = Application.get_env(:cash_lens, :auto_categorizer, AutoCategorizer)

    attrs =
      data
      |> Map.put(:account_id, account_id)
      |> Map.put(:occurrence_index, occurrence_index)
      |> Map.put(:source, "file")
      |> then(&categorizer.categorize(user, &1))

    # Generate changeset to get fingerprint and validate
    changeset =
      Transaction.changeset(
        %Transaction{user_id: user.id},
        attrs
      )

    # Merge changes with timestamps and a generated ID. `occurrence_index` is a
    # virtual field (an input to the fingerprint only) and must not reach
    # `insert_all`, which rejects non-column fields.
    changeset.changes
    |> Map.drop([:occurrence_index])
    |> Map.put(:id, UUID.generate())
    |> Map.put(:inserted_at, now)
    |> Map.put(:updated_at, now)
    |> Map.put(:import_batch_id, statement_id)
  end

  # Records one executed file import in `CashLens.Imports`. Called from exactly
  # three places in `import_file/3`'s path — the unreadable-file branch, the
  # parse-error branch (guarded by `dry_run == false`, since it is shared with
  # the dry run) and the non-dry-run finalization branch — and from nowhere
  # else. `preview_file/3` is never instrumented.
  #
  # Recording must never fail an import: any error is logged and the caller's
  # original return value is preserved byte-for-byte.
  defp record_import(user, account, file_path, opts, outcome, raw_content) do
    ran_at = DateTime.utc_now() |> DateTime.truncate(:second)
    path_key = Imports.relative_path(file_path, Imports.import_root(opts))

    base = %{ran_at: ran_at, account_id: account.id, file_path: path_key}

    base
    |> Map.merge(run_attrs(user, outcome, path_key, file_path, raw_content, ran_at))
    |> then(&Imports.record_run(user, &1))
    |> log_record_failure(file_path)
  rescue
    e -> Logger.error("INGESTOR: could not record import run: #{Exception.message(e)}")
  end

  defp run_attrs(_user, {:error, reason}, _path_key, _file_path, _raw_content, _ran_at) do
    %{
      status: "error",
      imported_count: 0,
      skipped_count: 0,
      failed_count: 0,
      error_message: to_string(reason)
    }
  end

  defp run_attrs(user, {:ok, summary}, path_key, file_path, raw_content, ran_at) do
    %{
      status: if(summary.failed == [], do: "success", else: "warning"),
      imported_count: summary.imported,
      skipped_count: Map.get(summary, :skipped, 0),
      failed_count: length(summary.failed),
      imported_file_id: touch_imported_file(user, path_key, file_path, raw_content, ran_at)
    }
  end

  # The hash is taken over the *raw* bytes read from disk, before
  # `prepare_content/3` normalizes encoding or extracts PDF text, so the value
  # matches what `Imports.scan/1` measures on the same file.
  defp touch_imported_file(user, path_key, file_path, raw_content, ran_at) do
    attrs = %{
      path: path_key,
      content_hash: raw_content && Imports.content_hash(raw_content),
      mtime: Imports.file_mtime(file_path),
      last_imported_at: ran_at
    }

    case Imports.upsert_imported_file(user, attrs) do
      {:ok, imported_file} -> imported_file.id
      {:error, _changeset} -> nil
    end
  end

  defp log_record_failure({:error, changeset}, file_path) do
    Logger.error("INGESTOR: could not record import run for #{file_path}: #{inspect(changeset)}")
  end

  defp log_record_failure(other, _file_path), do: other

  # Stamps the statement onto the rows this run could not insert because they
  # already existed, and returns every line the statement now covers (inserted
  # plus claimed). Returns the inserted rows unchanged for a regular account,
  # where there is no statement to stamp.
  defp claim_existing_lines(_user, _entries, inserted, nil), do: inserted

  defp claim_existing_lines(user, entries, inserted, statement_id) do
    inserted_ids = MapSet.new(inserted, & &1.id)

    skipped_fingerprints =
      entries
      |> Enum.reject(&MapSet.member?(inserted_ids, &1.id))
      |> Enum.map(& &1.fingerprint)

    claimed =
      if skipped_fingerprints == [] do
        []
      else
        now = DateTime.utc_now() |> DateTime.truncate(:second)

        {_count, rows} =
          from(t in Transaction,
            where: t.fingerprint in ^skipped_fingerprints,
            select: t
          )
          |> Ownership.scope(user)
          |> CashLens.Repo.update_all(
            [set: [import_batch_id: statement_id, updated_at: now]],
            returning: true
          )

        rows
      end

    inserted ++ claimed
  end

  defp batch_insert_transactions(_user, []), do: {0, []}

  defp batch_insert_transactions(user, entries) do
    entries = Enum.map(entries, &Map.put(&1, :user_id, user.id))

    CashLens.Repo.insert_all(
      Transaction,
      entries,
      on_conflict: :nothing,
      conflict_target: :fingerprint,
      returning: true
    )
  end
end
