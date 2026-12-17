defmodule CashLensWeb.AccountLive.ShowTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.ExchangeRatesFixtures

  describe "foreign-currency account (CL-113)" do
    test "shows the balance in US$ with the badge and P1 below it", %{conn: conn} do
      %{usd: usd} = brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/accounts/#{usd.id}")

      balance = live |> element("#account-balance") |> render()
      assert balance =~ "US$ 100,00"
      assert balance =~ "≈ R$ 533,00 · 1 USD = R$ 5,33 (27/11/2026)"
      assert has_element?(live, "[data-role='currency-badge']", "USD")
      assert live |> element("#account-currency") |> render() =~ "USD"
    end

    test "shows P2 when no USD rate is stored", %{conn: conn} do
      %{usd: usd} = brl_and_usd_accounts_fixture()
      {:ok, live, _html} = live(conn, ~p"/accounts/#{usd.id}")

      assert live |> element("#account-balance") |> render() =~
               "Cotação indisponível — fora dos totais em R$"
    end

    test "a BRL account shows R$ and no caption", %{conn: conn} do
      %{brl: brl} = brl_and_usd_accounts_fixture(rate: "5.33")
      {:ok, live, _html} = live(conn, ~p"/accounts/#{brl.id}")

      balance = live |> element("#account-balance") |> render()
      assert balance =~ "R$ 1.000,00"
      refute balance =~ "≈"
      refute has_element?(live, "[data-role='currency-badge']")
    end
  end
end
