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

  test "shows the empty state when nothing is pending", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/imports")

    assert has_element?(view, "#possible-duplicates")
    assert has_element?(view, "#pending-empty")
    refute has_element?(view, "#pending-summary")
  end

  test "lists pending rows with the new and existing transaction side by side",
       %{conn: conn} = ctx do
    row = pending_row(ctx)

    {:ok, view, html} = live(conn, ~p"/imports")

    assert html =~ "Possible duplicates"
    refute has_element?(view, "#pending-empty")

    assert view |> element("#pending-#{row.id} [data-role=pending-new]") |> render() =~
             "BB MM OURO"

    assert view |> element("#pending-#{row.id} [data-role=pending-new]") |> render() =~
             "extrato.csv"

    existing = view |> element("#pending-#{row.id} [data-role=pending-existing]") |> render()
    assert existing =~ "APLICACAO"
    assert existing =~ "Investimentos"
  end

  test "Duplicate drops the row and leaves the transaction", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    view |> element("#pending-#{row.id} [data-role=resolve-discard]") |> render_click()

    refute has_element?(view, "#pending-#{row.id}")
    assert has_element?(view, "#pending-empty")
    assert Repo.aggregate(PendingImportRow, :count) == 0
    assert Repo.reload!(ctx.existing).description == "APLICACAO"
  end

  test "Real replaces the existing data and keeps its category", %{conn: conn} = ctx do
    row = pending_row(ctx)
    {:ok, view, _html} = live(conn, ~p"/imports")

    view |> element("#pending-#{row.id} [data-role=resolve-replace]") |> render_click()

    refute has_element?(view, "#pending-#{row.id}")
    reloaded = Repo.reload!(ctx.existing)
    assert reloaded.description == "BB MM OURO"
    assert reloaded.category_id == ctx.category.id
    assert Repo.aggregate(Transaction, :count) == 1
  end

  test "Separate charge inserts a new transaction", %{conn: conn} = ctx do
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

    assert view |> element("#pending-summary") |> render() =~ "1 possible duplicates need review"
    assert has_element?(view, ~s(#pending-summary[href="#possible-duplicates"]))
    assert has_element?(view, "[data-role=pending-row]")
    assert Repo.aggregate(PendingImportRow, :count) == 1

    [row] = Repo.all(PendingImportRow)
    view |> element("#pending-#{row.id} [data-role=resolve-discard]") |> render_click()

    refute has_element?(view, "#pending-summary")
    assert Repo.reload!(ctx.existing).description == "APLICACAO"
  end
end
