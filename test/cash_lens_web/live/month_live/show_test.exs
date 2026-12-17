defmodule CashLensWeb.MonthLive.ShowTest do
  @moduledoc "Conversion note on the month's consolidated balances (CL-113)."
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.ExchangeRatesFixtures
  import ExUnit.CaptureLog

  @t1 "em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)"
  @t3 "em R$ · sem cotação: USD (fora do total)"

  defp month_path do
    today = Date.utc_today()
    ~p"/months/#{today.year}/#{today.month}"
  end

  test "opening and final balances carry T1 with a stored USD rate", %{conn: conn} do
    brl_and_usd_accounts_fixture(rate: "5.33")
    {:ok, live, _html} = live(conn, month_path())

    assert live |> element("#month-opening-note") |> render() =~ @t1
    assert live |> element("#month-final-note") |> render() =~ @t1
  end

  test "T3 without a USD rate", %{conn: conn} do
    brl_and_usd_accounts_fixture()

    capture_log(fn ->
      {:ok, live, _html} = live(conn, month_path())

      assert live |> element("#month-opening-note") |> render() =~ @t3
      assert live |> element("#month-final-note") |> render() =~ @t3
    end)
  end

  test "no note for a BRL-only user", %{conn: conn} do
    account = account_fixture(%{name: "Só Real", balance: "10"})
    CashLens.Accounting.rebuild_account_balances(CashLens.Tenancy.current_user(), account.id)

    {:ok, _live, html} = live(conn, month_path())

    refute html =~ "em R$ ·"
  end
end
