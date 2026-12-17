defmodule CashLensWeb.AccountLive.IndexTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures

  alias CashLens.Repo
  alias CashLens.Transactions.Transaction

  describe "Atualizar com Rendimentos" do
    setup do
      category_fixture(%{name: "Rendimento"})
      account = account_fixture(%{name: "Poupança", balance: "1000.00", is_credit_card: false})
      %{account: account}
    end

    test "button is shown for non-credit-card accounts", %{conn: conn, account: account} do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      assert has_element?(
               live,
               "button[phx-value-id='#{account.id}'][phx-click='open_update_balance_modal']"
             )
    end

    test "button is hidden for credit card accounts", %{conn: conn} do
      card = account_fixture(%{name: "Cartão", is_credit_card: true})
      {:ok, live, _html} = live(conn, ~p"/accounts")

      refute has_element?(
               live,
               "button[phx-value-id='#{card.id}'][phx-click='open_update_balance_modal']"
             )
    end

    test "opening the modal shows the current calculated balance", %{
      conn: conn,
      account: account
    } do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      html = render_click(live, "open_update_balance_modal", %{"id" => account.id})

      assert html =~ "Atualizar com Rendimentos"
      assert html =~ "R$ 1.000,00"
    end

    test "positive difference creates a Rendimento transaction", %{
      conn: conn,
      account: account
    } do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      html =
        render_submit(live, "update_balance_with_income", %{
          "balance" => %{"new_balance" => "1050.00"}
        })

      assert html =~ "Rendimento registrado com sucesso."

      transaction = Repo.get_by!(Transaction, account_id: account.id, description: "Rendimento")
      assert Decimal.equal?(transaction.amount, Decimal.new("50.00"))
      assert transaction.date == Date.utc_today()

      category =
        CashLens.Categories.get_category_by_slug(CashLens.Tenancy.current_user(), "rendimento")

      assert transaction.category_id == category.id
    end

    test "negative difference creates a Rendimento transaction with negative amount", %{
      conn: conn,
      account: account
    } do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      render_submit(live, "update_balance_with_income", %{
        "balance" => %{"new_balance" => "900.00"}
      })

      transaction = Repo.get_by!(Transaction, account_id: account.id, description: "Rendimento")
      assert Decimal.equal?(transaction.amount, Decimal.new("-100.00"))
    end

    test "new balance is a signed money input and a masked value books the difference (CL-114)",
         %{conn: conn, account: account} do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      selector = ~s(#update-balance-modal input[name="balance[new_balance]"])
      assert has_element?(live, selector <> ~s([phx-hook="MoneyMask"][type="text"]))
      assert has_element?(live, selector <> ~s([inputmode="decimal"]))
      refute has_element?(live, selector <> "[data-unsigned]")

      render_submit(live, "update_balance_with_income", %{
        "balance" => %{"new_balance" => "1.500,25"}
      })

      transaction = Repo.get_by!(Transaction, account_id: account.id, description: "Rendimento")
      assert Decimal.equal?(transaction.amount, Decimal.new("500.25"))
    end

    test "zero difference creates no transaction", %{conn: conn, account: account} do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      html =
        render_submit(live, "update_balance_with_income", %{
          "balance" => %{"new_balance" => "1000.00"}
        })

      assert html =~ "Nenhuma diferença a registrar."
      refute Repo.get_by(Transaction, account_id: account.id, description: "Rendimento")
    end

    test "invalid balance keeps the modal open without creating a transaction", %{
      conn: conn,
      account: account
    } do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      html =
        render_submit(live, "update_balance_with_income", %{
          "balance" => %{"new_balance" => ""}
        })

      assert html =~ "Atualizar com Rendimentos"
      refute Repo.get_by(Transaction, account_id: account.id, description: "Rendimento")
    end

    test "non-numeric balance keeps the modal open without creating a transaction", %{
      conn: conn,
      account: account
    } do
      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      html =
        render_submit(live, "update_balance_with_income", %{
          "balance" => %{"new_balance" => "abc"}
        })

      assert html =~ "Atualizar com Rendimentos"
      refute Repo.get_by(Transaction, account_id: account.id, description: "Rendimento")
    end
  end

  describe "Atualizar com Rendimentos without a Rendimento category" do
    test "flashes an error and creates no transaction", %{conn: conn} do
      account = account_fixture(%{name: "Poupança", balance: "1000.00", is_credit_card: false})

      {:ok, live, _html} = live(conn, ~p"/accounts")

      render_click(live, "open_update_balance_modal", %{"id" => account.id})

      html =
        render_submit(live, "update_balance_with_income", %{
          "balance" => %{"new_balance" => "1050.00"}
        })

      assert html =~ "Categoria Rendimento não encontrada."
      refute Repo.get_by(Transaction, account_id: account.id, description: "Rendimento")
    end
  end

  describe "Moeda (CL-112)" do
    use Oban.Testing, repo: CashLens.Repo

    import CashLens.ExchangeRatesFixtures
    import ExUnit.CaptureLog

    alias CashLens.Accounts.Account
    alias CashLens.Workers.RefreshExchangeRatesWorker
    alias CashLensWeb.AccountLive.FormComponent

    @options [
      {"BRL", "BRL — Real (R$)"},
      {"USD", "USD — Dólar americano (US$)"},
      {"EUR", "EUR — Euro (€)"}
    ]

    test "the form has a Moeda select with the three currencies, BRL by default", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/accounts/new")

      assert has_element?(live, "#account-currency-field label", "Moeda")
      assert has_element?(live, "#account-currency-field select#account_currency")

      for {value, text} <- @options do
        assert has_element?(live, "select#account_currency option[value='#{value}']", text)
      end

      assert has_element?(live, "select#account_currency option[value='BRL'][selected]")
    end

    test "the select offers exactly the supported currencies" do
      assert Enum.map(FormComponent.currency_options(), &elem(&1, 1)) ==
               Account.supported_currencies()
    end

    test "saving the form with USD persists the currency and queues a refresh", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/accounts/new")

      live
      |> form("#account-form",
        account: %{name: "Conta Dólar", bank: "Wise", balance: "100", currency: "USD"}
      )
      |> render_submit()

      assert %Account{currency: "USD"} = Repo.get_by!(Account, name: "Conta Dólar")
      assert_enqueued(worker: RefreshExchangeRatesWorker)
    end

    test "editing an account to USD persists it", %{conn: conn} do
      account = account_fixture(%{name: "Conta Antiga"})
      {:ok, live, _html} = live(conn, ~p"/accounts/#{account.id}/edit")

      live |> form("#account-form", account: %{currency: "USD"}) |> render_submit()

      assert Repo.get!(Account, account.id).currency == "USD"
      assert_enqueued(worker: RefreshExchangeRatesWorker)
    end

    test "Saldo Total converts the USD account at the stored rate", %{conn: conn} do
      brl_and_usd_accounts_fixture(rate: "5.00")
      {:ok, live, _html} = live(conn, ~p"/accounts")

      assert live |> element("#bank-accounts-total") |> render() =~ "R$ 1.500,00"
    end

    test "the investments Saldo Total converts the USD account too", %{conn: conn} do
      brl_and_usd_accounts_fixture(rate: "5.00", usd: %{is_investment: true})
      {:ok, live, _html} = live(conn, ~p"/accounts")

      assert live |> element("#bank-accounts-total") |> render() =~ "R$ 1.000,00"
      assert live |> element("#investment-accounts-total") |> render() =~ "R$ 500,00"
    end

    test "with no USD rate Saldo Total leaves the USD account out and warns", %{conn: conn} do
      brl_and_usd_accounts_fixture()

      log =
        capture_log(fn ->
          {:ok, live, _html} = live(conn, ~p"/accounts")
          assert live |> element("#bank-accounts-total") |> render() =~ "R$ 1.000,00"
        end)

      assert log =~ "USD"
    end
  end

  describe "foreign-currency display (CL-113)" do
    import CashLens.ExchangeRatesFixtures
    import ExUnit.CaptureLog

    @t1 "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)"
    @t3 "em R$ · sem cotação: USD (fora do total)"

    test "a USD card shows US$, the badge and P1 with a stored rate", %{conn: conn} do
      %{usd: usd, brl: brl} = brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/accounts")

      card = live |> element("#account-#{usd.id}") |> render()
      assert card =~ "US$ 100,00"
      assert card =~ "Saldo inicial: US$ 100,00"
      assert has_element?(live, "#account-#{usd.id} [data-role='currency-badge']", "USD")
      assert card =~ "≈ R$ 533,00 · 1 USD = R$ 5,33 (27/11/2026)"

      brl_card = live |> element("#account-#{brl.id}") |> render()
      assert brl_card =~ "R$ 1.000,00"
      refute has_element?(live, "#account-#{brl.id} [data-role='currency-badge']")
      refute brl_card =~ "≈ R$"
    end

    test "P2 and T3 when no USD rate is stored", %{conn: conn} do
      %{usd: usd} = brl_and_usd_accounts_fixture()

      capture_log(fn ->
        {:ok, live, _html} = live(conn, ~p"/accounts")

        assert live |> element("#account-#{usd.id}") |> render() =~
                 "Cotação indisponível — fora dos totais em R$"

        assert live |> element("#bank-accounts-total") |> render() =~ @t3
      end)
    end

    test "section totals carry T1 only in the section holding the USD account", %{conn: conn} do
      account_fixture(%{name: "XP", balance: "10", is_investment: true})
      brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/accounts")

      assert live |> element("#bank-accounts-total") |> render() =~ @t1
      refute live |> element("#investment-accounts-total") |> render() =~ "em R$ ·"
    end

    test "a BRL-only user sees no conversion note", %{conn: conn} do
      account_fixture(%{name: "Só Real", balance: "10"})
      {:ok, _live, html} = live(conn, ~p"/accounts")

      refute html =~ "em R$ ·"
    end

    test "the update-balance modal formats in US$ and labels the input with USD",
         %{conn: conn} do
      category_fixture(%{name: "Rendimento"})
      %{usd: usd} = brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/accounts")

      live
      |> element("button[phx-value-id='#{usd.id}'][phx-click='open_update_balance_modal']")
      |> render_click()

      modal = live |> element("#update-balance-modal") |> render()
      assert modal =~ "US$ 100,00"
      assert modal =~ "Novo saldo atual"
      assert has_element?(live, "#update-balance-modal [data-role='currency-badge']", "USD")
    end

    test "the account form shows the currency badge on both balance labels and the hint",
         %{conn: conn} do
      exchange_rate_fixture("USD", "5.33")
      account = account_fixture(%{name: "Conta", balance: "10"})
      {:ok, live, _html} = live(conn, ~p"/accounts/#{account.id}/edit")

      assert live |> element("#account-form") |> render() =~
               "Conta em reais. Nenhuma conversão é aplicada."

      assert badges(live) == ["BRL", "BRL"]

      live |> form("#account-form", account: %{currency: "USD"}) |> render_change()

      assert badges(live) == ["USD", "USD"]

      assert live |> element("#account-currency-hint") |> render() =~
               "O saldo e os lançamentos ficam em USD. " <>
                 "Os totais em R$ usam 1 USD = R$ 5,33 (27/11/2026)."

      live |> form("#account-form", account: %{currency: "EUR"}) |> render_change()

      assert live |> element("#account-currency-hint") |> render() =~
               "Ainda não há cotação de EUR — a conta fica fora dos totais em R$."
    end

    defp badges(live) do
      live
      |> element("#account-form")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.query("[data-role='currency-badge']")
      |> Enum.map(&String.trim(LazyHTML.text(&1)))
    end
  end
end
