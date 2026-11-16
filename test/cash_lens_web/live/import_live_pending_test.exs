defmodule CashLensWeb.ImportLivePendingTest do
  @moduledoc """
  The "Possible duplicates" review on `/imports` (CL-65): rows the importer
  parked because their account, date and amount match a stored transaction.
  """
  use CashLensWeb.ConnCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import Phoenix.LiveViewTest

  alias CashLens.Repo
  alias CashLens.Settings
  alias CashLens.Transactions.PendingImportRow
  alias CashLens.Transactions.Transaction

  @root_setting "last_batch_import_path"
  @bb_sample File.read!("test/support/fixtures/files/bb_sample.csv")

  setup do
    previous_root = Settings.get(@root_setting, "")
    on_exit(fn -> Settings.put(@root_setting, previous_root) end)

    root = Path.join(System.tmp_dir!(), "import_pending_#{System.unique_integer([:positive])}")
    File.mkdir_p!(root)
    on_exit(fn -> File.rm_rf!(root) end)
    Settings.put(@root_setting, root)

    account =
      account_fixture(bank: "Banco do Brasil", name: "Conta Corrente", parser_type: "bb_csv")

    category = category_fixture(%{name: "Investimentos"})

    existing =
      transaction_fixture(%{
        account_id: account.id,
        date: ~D[2026-02-24],
        amount: "-150.00",
        description: "APLICACAO",
        category_id: category.id
      })

    {:ok, root: root, account: account, existing: existing, category: category}
  end

  defp pending_row(ctx, attrs \\ %{}) do
    id = System.unique_integer([:positive])

    Repo.insert!(
      struct(
        %PendingImportRow{
          user_id: CashLens.Tenancy.current_user().id,
          account_id: ctx.account.id,
          matched_transaction_id: ctx.existing.id,
          date: ~D[2026-02-24],
          description: "BB MM OURO",
          amount: Decimal.new("-150.00"),
          fingerprint: "FP-#{id}",
          dedup_key: "DK-#{id}",
          source: "file",
          source_file: "extrato.csv"
        },
        attrs
      )
    )
  end

  defp count_buttons(html) do
    html |> LazyHTML.from_fragment() |> LazyHTML.query("button") |> Enum.count()
  end

  test "shows the empty state when nothing is pending", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/imports")

    assert has_element?(view, "#possible-duplicates")

    assert view |> element("#pending-empty") |> render() =~
             "Nenhuma possível duplicata para revisar."

    refute has_element?(view, "#pending-summary")
  end

  test "index.ex holds none of the review's former English strings" do
    source = File.read!("lib/cash_lens_web/live/import_live/index.ex")

    for english <- [
          "possible duplicates need review",
          "Possible duplicates",
          "Imported rows with the same account",
          "New (from the import)",
          ">\n                  Existing\n",
          "File:",
          "Category:",
          "Import:",
          "Real\n",
          "Separate charge",
          "Duplicate\n",
          "No possible duplicates to review.",
          "(need review)"
        ] do
      refute source =~ english, "index.ex still contains #{inspect(english)}"
    end
  end

  test "lists pending rows with the new and existing transaction side by side",
       %{conn: conn} = ctx do
    row = pending_row(ctx)

    {:ok, view, html} = live(conn, ~p"/imports")

    assert html =~ "Possíveis duplicatas"
    assert html =~ "Diga o que cada uma é."
    refute has_element?(view, "#pending-empty")

    new_side = view |> element("#pending-#{row.id} [data-role=pending-new]") |> render()
    assert new_side =~ "Nova (da importação)"
    assert new_side =~ "BB MM OURO"
    assert new_side =~ "Arquivo: extrato.csv"

    existing = view |> element("#pending-#{row.id} [data-role=pending-existing]") |> render()
    assert existing =~ "Existente"
    assert existing =~ "APLICACAO"
    assert existing =~ "Categoria: Investimentos"
    assert existing =~ "Importação:"
  end

  test ~s(a row offers only "É a mesma" and "É outra"), %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    assert view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render() =~
             "É a mesma"

    assert view |> element("#pending-#{row.id} [data-role=resolve-keep-separate]") |> render() =~
             "É outra"

    refute has_element?(view, "[data-role=resolve-discard]")
    assert view |> element("#pending-#{row.id}") |> render() |> count_buttons() == 2
  end

  test "a \"discard\" event is no longer an action", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    html = render_click(view, "resolve_pending", %{"id" => row.id, "action" => "discard"})

    assert html =~ "Não foi possível resolver"
    assert has_element?(view, "#pending-#{row.id}")
    assert Repo.aggregate(PendingImportRow, :count) == 1
  end

  test "É a mesma replaces the existing data and keeps its category", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render_click()

    refute has_element?(view, "#pending-#{row.id}")
    reloaded = Repo.reload!(ctx.existing)
    assert reloaded.description == "BB MM OURO"
    assert reloaded.category_id == ctx.category.id
    assert Repo.aggregate(Transaction, :count) == 1
  end

  test "É a mesma clears a row whose line is already stored", %{conn: conn} = ctx do
    other = transaction_fixture(%{account_id: ctx.account.id, description: "OTHER"})
    row = pending_row(ctx, %{fingerprint: other.fingerprint})
    {:ok, view, _html} = live(conn, ~p"/imports")

    view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render_click()

    refute has_element?(view, "#pending-#{row.id}")
    assert Repo.aggregate(PendingImportRow, :count) == 0
    assert Repo.reload!(ctx.existing).description == "APLICACAO"
    assert Repo.aggregate(Transaction, :count) == 2
  end

  test "É outra inserts a new transaction", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    view |> element("#pending-#{row.id} [data-role=resolve-keep-separate]") |> render_click()

    refute has_element?(view, "#pending-#{row.id}")
    assert Repo.aggregate(Transaction, :count) == 2
    assert Repo.aggregate(PendingImportRow, :count) == 0
  end

  test "a failed resolution flashes an error and keeps the row", %{conn: conn} = ctx do
    row = pending_row(ctx, %{fingerprint: ctx.existing.fingerprint})
    {:ok, view, _html} = live(conn, ~p"/imports")

    html =
      view |> element("#pending-#{row.id} [data-role=resolve-keep-separate]") |> render_click()

    assert html =~ "já foi importada"
    assert has_element?(view, "#pending-#{row.id}")
  end

  test "an unknown action only refreshes the list", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    html = render_click(view, "resolve_pending", %{"id" => row.id, "action" => "bogus"})

    assert html =~ "Não foi possível resolver"
    assert has_element?(view, "#pending-#{row.id}")
  end

  test "another user's pending rows are not shown", %{conn: conn} = ctx do
    %{b: b} = cross_tenant()

    CashLens.Tenancy.acting_as(b, fn ->
      other_account = account_fixture(%{user: b})
      other_tx = transaction_fixture(%{user: b, account_id: other_account.id})

      Repo.insert!(%PendingImportRow{
        user_id: b.id,
        account_id: other_account.id,
        matched_transaction_id: other_tx.id,
        date: ~D[2026-02-24],
        description: "SECRET OTHER USER",
        amount: Decimal.new("-1.00"),
        fingerprint: "FP-OTHER"
      })
    end)

    _mine = pending_row(ctx)
    {:ok, _view, html} = live(conn, ~p"/imports")

    refute html =~ "SECRET OTHER USER"
  end

  describe "the warning banner counts every pending row in the database (CL-102)" do
    test "a fresh mount shows the stored total with no import in the session",
         %{conn: conn} = ctx do
      pending_row(ctx)
      pending_row(ctx)

      {:ok, view, _html} = live(conn, ~p"/imports")

      assert view |> element("#pending-summary") |> render() =~
               "2 possíveis duplicatas para revisar"
    end

    test "an import that parks nothing keeps the stored total",
         %{conn: conn, root: root} = ctx do
      pending_row(ctx)

      # A second account with no stored transactions: nothing in the file can
      # match, so the import parks no row.
      account_fixture(bank: "Banco do Brasil", name: "Poupanca", parser_type: "bb_csv")
      dir = Path.join(root, "poupanca")
      File.mkdir_p!(dir)

      File.write!(
        Path.join(dir, ".account"),
        "bank: Banco do Brasil\naccount: Poupanca\nparser: bb_csv\n"
      )

      File.write!(Path.join(dir, "extrato.csv"), @bb_sample)

      {:ok, view, _html} = live(conn, ~p"/imports")

      view
      |> element(~s(tr[data-path="poupanca/extrato.csv"] [data-role="inspect"]))
      |> render_click()

      view |> element("#confirm-import") |> render_click()

      assert Repo.aggregate(PendingImportRow, :count) == 1

      assert view |> element("#pending-summary") |> render() =~
               "1 possível duplicata para revisar"
    end

    test "resolving rows decrements the count and the last one removes the banner",
         %{conn: conn} = ctx do
      first = pending_row(ctx)
      second = pending_row(ctx)

      {:ok, view, _html} = live(conn, ~p"/imports")

      view |> element("#pending-#{first.id} [data-role=resolve-replace]") |> render_click()

      assert view |> element("#pending-summary") |> render() =~
               "1 possível duplicata para revisar"

      assert view |> element("#nav-pending-imports") |> render() =~ "1"

      view |> element("#pending-#{second.id} [data-role=resolve-replace]") |> render_click()

      refute has_element?(view, "#pending-summary")
      refute has_element?(view, "#nav-pending-imports")
      assert has_element?(view, "#pending-empty")
    end
  end

  describe "the sidebar badge (CL-102)" do
    test "shows the count on another LiveView and on the dashboard", %{conn: conn} = ctx do
      for _ <- 1..3, do: pending_row(ctx)

      {:ok, view, _html} = live(conn, ~p"/transactions")
      badge = view |> element("#nav-pending-imports") |> render()
      assert badge =~ ~r{>\s*3\s*</span>}
      assert badge =~ "3 possíveis duplicatas para revisar"

      html = conn |> get(~p"/") |> html_response(200)
      badge = html |> LazyHTML.from_document() |> LazyHTML.query("#nav-pending-imports")
      assert Enum.count(badge) == 1
      assert String.trim(LazyHTML.text(badge)) == "3"
    end

    test "is absent with no pending rows, even when another user has some", %{conn: conn} do
      %{b: b} = cross_tenant()

      CashLens.Tenancy.acting_as(b, fn ->
        other_account = account_fixture(%{user: b})
        other_tx = transaction_fixture(%{user: b, account_id: other_account.id})

        Repo.insert!(%PendingImportRow{
          user_id: b.id,
          account_id: other_account.id,
          matched_transaction_id: other_tx.id,
          date: ~D[2026-02-24],
          description: "OTHER USER ROW",
          amount: Decimal.new("-1.00"),
          fingerprint: "FP-OTHER-BADGE"
        })
      end)

      {:ok, view, _html} = live(conn, ~p"/transactions")
      refute has_element?(view, "#nav-pending-imports")

      {:ok, view, _html} = live(conn, ~p"/imports")
      refute has_element?(view, "#nav-pending-imports")
      refute has_element?(view, "#pending-summary")

      html = conn |> get(~p"/") |> html_response(200)
      refute html =~ "nav-pending-imports"
    end
  end

  test "a confirmed import reports the parked rows and links to the review",
       %{
         conn: conn,
         root: root
       } = ctx do
    dir = Path.join(root, "bb")
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, ".account"),
      "bank: Banco do Brasil\naccount: Conta Corrente\nparser: bb_csv\n"
    )

    File.write!(Path.join(dir, "extrato.csv"), @bb_sample)

    {:ok, view, _html} = live(conn, ~p"/imports")

    view
    |> element(~s(tr[data-path="bb/extrato.csv"] [data-role="inspect"]))
    |> render_click()

    assert view |> element("#preview-pending-count") |> render() =~ "1"
    assert render(view) =~ ~s(data-row-status="possible_duplicate")

    view |> element("#confirm-import") |> render_click()

    assert view |> element("#pending-summary") |> render() =~ "1 possível duplicata para revisar"
    assert has_element?(view, ~s(#pending-summary[href="#possible-duplicates"]))
    assert has_element?(view, "[data-role=pending-row]")
    assert Repo.aggregate(PendingImportRow, :count) == 1

    [row] = Repo.all(PendingImportRow)
    view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render_click()

    refute has_element?(view, "#pending-summary")
    assert Repo.reload!(ctx.existing).description == "BB MM OURO"
  end

  test "after \"É a mesma\", re-importing the same file parks no new row",
       %{conn: conn, root: root} = ctx do
    dir = Path.join(root, "bb")
    File.mkdir_p!(dir)

    File.write!(
      Path.join(dir, ".account"),
      "bank: Banco do Brasil\naccount: Conta Corrente\nparser: bb_csv\n"
    )

    File.write!(Path.join(dir, "extrato.csv"), @bb_sample)

    {:ok, view, _html} = live(conn, ~p"/imports")
    inspect_file = ~s(tr[data-path="bb/extrato.csv"] [data-role="inspect"])

    view |> element(inspect_file) |> render_click()
    assert render(view) =~ "Possíveis duplicatas (para revisar)"
    view |> element("#confirm-import") |> render_click()

    [row] = Repo.all(PendingImportRow)
    view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render_click()
    assert Repo.aggregate(PendingImportRow, :count) == 0
    transactions = Repo.aggregate(Transaction, :count)

    view |> element(inspect_file) |> render_click()
    refute has_element?(view, "#preview-pending-count")

    view |> element("#confirm-import") |> render_click()

    assert Repo.aggregate(PendingImportRow, :count) == 0
    assert Repo.aggregate(Transaction, :count) == transactions
    refute has_element?(view, "#pending-summary")
    assert Repo.reload!(ctx.existing).description == "BB MM OURO"
  end
end
