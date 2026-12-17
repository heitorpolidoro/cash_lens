defmodule CashLensWeb.TransactionLive.IndexTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  describe "import entry point" do
    test "the actions dropdown links to /imports instead of opening a modal", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/transactions")

      assert html =~ ~s(href="/imports")
      assert html =~ "Importar Extratos"
      refute html =~ "Importar em Lote"
    end
  end

  describe "foreign-currency transactions (CL-113)" do
    import CashLens.ExchangeRatesFixtures

    defp usd_transaction(%{usd: usd}) do
      transaction_fixture(%{
        account_id: usd.id,
        amount: "-45.00",
        date: Date.utc_today(),
        description: "Amazon.com"
      })
    end

    test "a USD row renders in US$ and a BRL row in R$", %{conn: conn} do
      accounts = brl_and_usd_accounts_fixture(rate: "5.33")
      usd_tx = usd_transaction(accounts)

      brl_tx =
        transaction_fixture(%{
          account_id: accounts.brl.id,
          amount: "-320.00",
          date: Date.utc_today()
        })

      {:ok, live, _html} = live(conn, ~p"/transactions")

      assert live |> element("#transactions-#{usd_tx.id}") |> render() =~ "US$ -45,00"
      brl_row = live |> element("#transactions-#{brl_tx.id}") |> render()
      assert brl_row =~ "R$ -320,00"
      refute brl_row =~ "US$"
    end

    test "the detail modal shows the amount in US$ and X1", %{conn: conn} do
      tx = brl_and_usd_accounts_fixture(rate: "5.33") |> usd_transaction()
      {:ok, live, _html} = live(conn, ~p"/transactions/#{tx}")

      modal = live |> element("#transaction-show-modal") |> render()
      assert modal =~ "US$ -45,00"

      assert live |> element("#transaction-show-equivalent") |> render() =~
               "Equivalente atual: ≈ R$ -239,85 · 1 USD = R$ 5,33 (27/11/2026)"
    end

    test "the detail modal shows X2 without a USD rate", %{conn: conn} do
      tx = brl_and_usd_accounts_fixture() |> usd_transaction()
      {:ok, live, _html} = live(conn, ~p"/transactions/#{tx}")

      assert live |> element("#transaction-show-equivalent") |> render() =~
               "Equivalente atual: sem cotação de USD"
    end

    test "a BRL transaction's detail modal has no equivalent", %{conn: conn} do
      %{brl: brl} = brl_and_usd_accounts_fixture(rate: "5.33")
      tx = transaction_fixture(%{account_id: brl.id, amount: "-10", date: Date.utc_today()})
      {:ok, live, _html} = live(conn, ~p"/transactions/#{tx}")

      refute live |> element("#transaction-show-modal") |> render() =~ "Equivalente atual"
    end

    test "the delete confirmation formats in US$", %{conn: conn} do
      tx = brl_and_usd_accounts_fixture(rate: "5.33") |> usd_transaction()
      {:ok, live, _html} = live(conn, ~p"/transactions")

      render_click(live, "confirm_delete", %{"id" => tx.id})

      assert live |> element("#confirm-modal") |> render() =~ "US$ -45,00"
    end

    test "the transaction form badges Valor with the selected account's currency",
         %{conn: conn} do
      %{usd: usd, brl: brl} = brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/transactions/new?for_account=#{usd.id}")

      assert live |> element("#transaction-amount-currency") |> render() =~ "USD"

      live
      |> form("#transaction-form", transaction: %{account_id: brl.id})
      |> render_change()

      assert live |> element("#transaction-amount-currency") |> render() =~ "BRL"

      live
      |> form("#transaction-form", transaction: %{account_id: usd.id})
      |> render_change()

      assert live |> element("#transaction-amount-currency") |> render() =~ "USD"
    end
  end
end
