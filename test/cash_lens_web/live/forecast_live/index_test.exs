defmodule CashLensWeb.ForecastLive.IndexTest do
  @moduledoc "Conversion note on the forecast's starting balance (CL-113)."
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.ExchangeRatesFixtures
  import ExUnit.CaptureLog

  @t1 "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)"
  @t3 "em R$ · sem cotação: USD (fora do total)"

  test "Saldo Atual em Contas carries T1 and converts the USD account", %{conn: conn} do
    brl_and_usd_accounts_fixture(rate: "5.33")
    {:ok, live, _html} = live(conn, ~p"/forecast")

    card = live |> element("#forecast-starting-balance") |> render()
    assert card =~ @t1
    assert card =~ "R$ 1.533,00"
  end

  test "T3 without a USD rate", %{conn: conn} do
    brl_and_usd_accounts_fixture()

    capture_log(fn ->
      {:ok, live, _html} = live(conn, ~p"/forecast")
      assert live |> element("#forecast-starting-balance") |> render() =~ @t3
    end)
  end

  test "no note for a BRL-only user", %{conn: conn} do
    account_fixture(%{name: "Só Real", balance: "10"})
    {:ok, _live, html} = live(conn, ~p"/forecast")

    refute html =~ "em R$ ·"
  end
end
