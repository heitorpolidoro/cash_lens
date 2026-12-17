defmodule CashLensWeb.BalanceLive.IndexTest do
  @moduledoc "Foreign-currency display on /balances (CL-113)."
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.ExchangeRatesFixtures
  import ExUnit.CaptureLog

  alias CashLens.Accounting.Balance
  alias CashLens.Repo

  @t1 "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)"
  @t3 "em R$ · sem cotação: USD (fora do total)"

  defp current_balance_row(account) do
    today = Date.utc_today()
    Repo.get_by!(Balance, account_id: account.id, year: today.year, month: today.month)
  end

  test "USD rows render in US$ with R1 under the final balance; BRL rows stay R$",
       %{conn: conn} do
    %{usd: usd, brl: brl} = brl_and_usd_accounts_fixture(rate: "5.33")
    {:ok, live, _html} = live(conn, ~p"/balances")

    usd_row = live |> element("#balances-#{current_balance_row(usd).id}") |> render()
    assert usd_row =~ "US$ 100,00"
    assert usd_row =~ "≈ R$ 533,00"
    assert usd_row =~ ~s(data-role="currency-badge")
    refute usd_row =~ ~r/(?<!US)R\$ 100,00/

    brl_row = live |> element("#balances-#{current_balance_row(brl).id}") |> render()
    assert brl_row =~ "R$ 1.000,00"
    refute brl_row =~ "US$"
    refute brl_row =~ "≈"

    assert live |> element("#balances-totals-cash") |> render() =~ @t1
  end

  test "without a USD rate the row shows R2 and the totals T3", %{conn: conn} do
    %{usd: usd} = brl_and_usd_accounts_fixture()

    capture_log(fn ->
      {:ok, live, _html} = live(conn, ~p"/balances")

      assert live |> element("#balances-#{current_balance_row(usd).id}") |> render() =~
               "sem cotação"

      assert live |> element("#balances-totals-cash") |> render() =~ @t3
    end)
  end

  test "a BRL-only user sees no conversion note", %{conn: conn} do
    account = account_fixture(%{name: "Só Real", balance: "10"})
    CashLens.Accounting.rebuild_account_balances(CashLens.Tenancy.current_user(), account.id)

    {:ok, _live, html} = live(conn, ~p"/balances")

    refute html =~ "em R$ ·"
  end

  test "the adjust modal formats in US$ and labels the input with USD", %{conn: conn} do
    %{usd: usd} = brl_and_usd_accounts_fixture(rate: "5.33")
    today = Date.utc_today()
    {:ok, live, _html} = live(conn, ~p"/balances")

    render_click(live, "open_adjust", %{
      "account_id" => usd.id,
      "year" => today.year,
      "month" => today.month
    })

    modal = live |> element("#adjust-balance-modal") |> render()
    assert modal =~ "US$ 100,00"
    assert has_element?(live, "#adjust-real-balance-label [data-role='currency-badge']", "USD")

    live |> form("#adjust-form", adjust: %{real_balance: "150,00"}) |> render_change()
    assert live |> element("#adjust-balance-modal") |> render() =~ "+US$ 50,00"
  end
end
