defmodule CashLensWeb.MonthLiveTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountingFixtures
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures
  import Ecto.Query, only: [from: 2]

  setup do
    acc = account_fixture()
    expense_cat = category_fixture(%{name: "Mercado", slug: "mercado"})
    income_cat = category_fixture(%{name: "Renda", slug: "renda"})

    transaction_fixture(%{
      account_id: acc.id,
      category_id: expense_cat.id,
      amount: "-120.00",
      date: ~D[2026-03-10],
      description: "Compra mercado"
    })

    transaction_fixture(%{
      account_id: acc.id,
      category_id: income_cat.id,
      amount: "500.00",
      date: ~D[2026-03-12],
      description: "Salário"
    })

    %{acc: acc, expense_cat: expense_cat, income_cat: income_cat}
  end

  describe "single month view" do
    test "renders the month detail", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/months/2026/3")
      assert html =~ "Mercado"
      assert has_element?(live, "#single-month-form option[value='3'][selected]")
      assert has_element?(live, "#single-year-form option[value='2026'][selected]")
    end

    test "invalid month redirects to current month", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/months/2026/13")
      assert to =~ "/months/"
    end

    test "non-numeric params redirect to current month", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: to}}} = live(conn, ~p"/months/abc/xyz")
      assert to =~ "/months/"
    end

    test "renders the four KPI cards with a surplus badge", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      assert html =~ "Saldo de Abertura"
      assert html =~ "Receitas"
      assert html =~ "Despesas"
      assert html =~ "Saldo Final"
      # Income 500 - expenses 120 = 380 surplus.
      assert html =~ "Superávit"
      assert html =~ "+R$ 380,00"
      refute html =~ "Déficit"
    end

    test "shows a deficit badge when expenses exceed income", %{conn: conn, acc: acc} do
      transaction_fixture(%{
        account_id: acc.id,
        amount: "-900.00",
        date: ~D[2026-03-20],
        description: "Compra cara"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      assert html =~ "Déficit"
      assert html =~ "-R$ 520,00"
      refute html =~ "Superávit"
    end

    test "opening and final balances sum the month's non-credit-card balances", %{conn: conn} do
      bank = account_fixture()
      card = account_fixture(%{is_credit_card: true})

      balance_fixture(%{
        account_id: bank.id,
        year: 2026,
        month: 3,
        initial_balance: "1000.00",
        final_balance: "1380.00"
      })

      balance_fixture(%{
        account_id: card.id,
        year: 2026,
        month: 3,
        initial_balance: "7777.00",
        final_balance: "8888.00"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      # 1.000,00 from `bank` plus the 120,50 opening the setup account's own March
      # balance carries; its closing 500,50 joins `bank`'s 1.380,00 at the end.
      assert html =~ "R$ 1.120,50"
      assert html =~ "R$ 1.880,50"
      refute html =~ "R$ 7.777,00"
      refute html =~ "R$ 8.888,00"
    end

    test "renders the percentage and progress bar of each category", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      assert html =~ "% do total"
      assert html =~ "100.0%"
      assert html =~ "width: 100"
    end

    test "category percentages are taken against the cash-account total", %{
      conn: conn,
      expense_cat: expense_cat
    } do
      card = account_fixture(%{is_credit_card: true})
      bank = account_fixture()
      transport = category_fixture(%{name: "Transporte", slug: "transporte", type: "variable"})

      transaction_fixture(%{
        account_id: card.id,
        category_id: expense_cat.id,
        amount: "-1000.00",
        date: ~D[2026-03-11],
        description: "Mercado no cartao"
      })

      transaction_fixture(%{
        account_id: bank.id,
        category_id: transport.id,
        amount: "-880.00",
        date: ~D[2026-03-13],
        description: "Transporte no debito"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      # The card purchase never counts on its own here: Mercado = 120,00 (bank,
      # from setup) and Transporte = 880,00 total 1.000,00, so the KPI card must
      # equal the sum of the rows and the shares are 12% / 88%.
      assert html =~ "R$ 1.000,00"
      assert html =~ "12.0%"
      assert html =~ "88.0%"
      refute html =~ "R$ 2.000,00"
    end

    test "income percentages ignore credit-card entries", %{conn: conn} do
      card = account_fixture(%{is_credit_card: true})
      refund_cat = category_fixture(%{name: "Estorno", slug: "estorno", type: "variable"})

      transaction_fixture(%{
        account_id: card.id,
        category_id: refund_cat.id,
        amount: "100.00",
        date: ~D[2026-03-14],
        description: "Estorno no cartao"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      # Only Renda = 500,00 (bank, from setup) is cash income; the card-side
      # credit is not, so the total stays 500,00 at 100%.
      assert html =~ "R$ 500,00"
      assert html =~ "100.0%"
      refute html =~ "R$ 600,00"
      refute html =~ "Estorno"
    end

    test "states the cash basis under the page title", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      assert html =~ "Regime de caixa"
      assert html =~ "pagamento da fatura"
    end

    test "renders empty-state messages for a month with no data", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2024/7")
      assert html =~ "Nenhuma despesa registrada neste mês."
      assert html =~ "Nenhuma receita registrada neste mês."
    end

    test "separates income and expenses of the same category without subtracting", %{conn: conn} do
      acc = account_fixture()

      shared_cat =
        category_fixture(%{name: "Compartilhado", slug: "compartilhado", type: "variable"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: shared_cat.id,
        amount: "1000.00",
        date: ~D[2026-03-15],
        description: "Pix recebido"
      })

      transaction_fixture(%{
        account_id: acc.id,
        category_id: shared_cat.id,
        amount: "-150.00",
        date: ~D[2026-03-16],
        description: "Compra loja"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")

      assert html =~ "R$ 1.000,00"
      assert html =~ "R$ 150,00"
      assert html =~ "receita"
    end

    test "toggle_category expands and collapses an expense row", %{conn: conn, expense_cat: cat} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      selector = "tr[phx-value-category_id='debit:#{cat.id}']"

      html = live |> element(selector) |> render_click()
      assert html =~ "Compra mercado"

      html = live |> element(selector) |> render_click()
      refute html =~ "Compra mercado"
    end

    test "an expanded expense row lists no credit-card-account transaction", %{
      conn: conn,
      expense_cat: cat
    } do
      card = account_fixture(%{is_credit_card: true})

      transaction_fixture(%{
        account_id: card.id,
        category_id: cat.id,
        amount: "-777.00",
        date: ~D[2026-03-11],
        description: "Mercado no cartao"
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      html =
        live |> element("tr[phx-value-category_id='debit:#{cat.id}']") |> render_click()

      assert html =~ "Compra mercado"
      refute html =~ "Mercado no cartao"
    end

    test "a category row lists cash and card purchases; the undetailed row lists the payments",
         %{conn: conn, expense_cat: cat} do
      %{cc: cc, payment: payment} = card_bill(cat, "-500.00", "-300.00", ~D[2026-03-20])

      {:ok, live, html} = live(conn, ~p"/months/2026/3")

      # Mercado = 120 cash + 300 card; undetailed = 500 - 300
      assert html =~ "R$ 420,00"
      assert html =~ "Cartão de Crédito (não detalhado)"
      assert html =~ "R$ 200,00"

      html = live |> element("tr[phx-value-category_id='debit:#{cat.id}']") |> render_click()
      assert html =~ "Compra mercado"
      assert html =~ "Mercado no cartao"

      html = live |> element("tr[phx-value-category_id='debit:#{cc.id}']") |> render_click()
      assert html =~ payment.description
    end

    test "comparison mode shows the opened rows of both months with deltas", %{
      conn: conn,
      expense_cat: cat
    } do
      # base (February): bill of 500 with 100 of Mercado; analysis (March): setup's 120
      # cash plus a bill of 500 with 300 of Mercado.
      card_bill(cat, "-500.00", "-100.00", ~D[2026-02-20])
      card_bill(cat, "-500.00", "-300.00", ~D[2026-03-20], "Fatura marco")

      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      assert html =~ "Cartão de Crédito (não detalhado)"
      assert has_element?(live, "#analysis-expense-row-#{cat.id}")
      assert has_element?(live, "#base-expense-row-#{cat.id}")
      # Mercado: base 100, analysis 420 → delta 320
      assert html =~ "R$ 320,00"
    end

    test "an expanded category row omits the reimbursement-linked transactions", %{
      conn: conn,
      acc: acc,
      expense_cat: cat
    } do
      transaction_fixture(%{
        account_id: acc.id,
        category_id: cat.id,
        amount: "-333.00",
        date: ~D[2026-03-13],
        description: "Mercado reembolsado",
        reimbursement_link_key: Ecto.UUID.generate()
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      html =
        live |> element("tr[phx-value-category_id='debit:#{cat.id}']") |> render_click()

      assert html =~ "Compra mercado"
      refute html =~ "Mercado reembolsado"
    end

    test "expanded rows add up with linked orders", %{conn: conn} do
      %{casa: casa, ml_key: ml_key} = linked_orders_month()

      {:ok, live, _html} = live(conn, ~p"/months/2026/10")

      html = live |> element("tr[phx-value-category_id='debit:#{casa.id}']") |> render_click()
      # Casa = 90 cash + 249,90 Pix order + 320 card order
      assert html =~ "R$ 659,90"
      assert html =~ "Loja casa"
      assert html =~ "Pedido Casa Pix"
      assert html =~ "Pedido Casa cartao"
      refute html =~ "Pix Mercado Pago"
      refute html =~ "MERCADOLIVRE compra"

      assert expanded_sum(live, "debit:#{casa.id}") == Decimal.new("-659.90")

      live |> element("tr[phx-value-category_id='debit:#{casa.id}']") |> render_click()
      html = live |> element("tr[phx-value-category_id='debit:nil']") |> render_click()
      assert html =~ "Pedido sem categoria"
      assert expanded_sum(live, "debit:nil") == Decimal.new("-140.00")

      live |> element("tr[phx-value-category_id='debit:nil']") |> render_click()

      html =
        live |> element("tr[phx-value-category_id='debit:#{ml_key}']") |> render_click()

      assert html =~ "Mercado Livre (não detalhado)"
      # 450 - 320 card charge remainder
      assert html =~ "R$ 130,00"
      assert html =~ "MERCADOLIVRE compra"
      refute html =~ "Pix Mercado Pago"

      {:ok, compare, _html} =
        live(conn, ~p"/months/2026/10?compare_year=2026&compare_month=9")

      assert has_element?(compare, "#analysis-expense-row-#{ml_key}")
      assert has_element?(compare, "#base-expense-row-#{ml_key}")
    end

    test "toggle_category expands an income row", %{conn: conn, income_cat: cat} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      html = live |> element("tr[phx-value-category_id='credit:#{cat.id}']") |> render_click()
      assert html =~ "Salário"
    end
  end

  describe "year and month navigation" do
    test "the year arrows move a whole year at a time", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      live |> element("#single-next-year") |> render_click()
      assert_patch(live, ~p"/months/2027/3")

      live |> element("#single-prev-year") |> render_click()
      assert_patch(live, ~p"/months/2026/3")
    end

    test "the month arrows move one month at a time", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      live |> element("#single-next-month") |> render_click()
      assert_patch(live, ~p"/months/2026/4")

      live |> element("#single-prev-month") |> render_click()
      assert_patch(live, ~p"/months/2026/3")
    end

    test "December wraps to January of the next year and January back to December", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/12")
      live |> element("#single-next-month") |> render_click()
      assert_patch(live, ~p"/months/2027/1")

      {:ok, live, _html} = live(conn, ~p"/months/2026/1")
      live |> element("#single-prev-month") |> render_click()
      assert_patch(live, ~p"/months/2025/12")
    end

    test "the year select jumps straight to the chosen year", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      live |> form("#single-year-form", %{"year" => "2024"}) |> render_change()
      assert_patch(live, ~p"/months/2024/3")
    end

    test "the month select jumps straight to the chosen month", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3")

      live |> form("#single-month-form", %{"month" => "9"}) |> render_change()
      assert_patch(live, ~p"/months/2026/9")
    end
  end

  describe "comparison mode" do
    test "the compare button opens the comparison defaulted to the previous month", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/months/2026/3")
      refute html =~ "Mês Base (Referência)"

      html = live |> element("#toggle-compare") |> render_click()

      assert html =~ "Mês Base (Referência)"
      assert html =~ "Mês em Análise (Foco)"
      assert has_element?(live, "#base-month-form option[value='2'][selected]")
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=2")
    end

    test "closing the comparison clears the query params", %{conn: conn} do
      {:ok, live, html} =
        live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      assert html =~ "Mês Base (Referência)"

      html = live |> element("#toggle-compare") |> render_click()

      refute html =~ "Mês Base (Referência)"
      assert_patch(live, ~p"/months/2026/3")
    end

    test "renders the base month on the left and the analysed month on the right", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=1")

      assert has_element?(live, "#base-month-form option[value='1'][selected]")
      assert has_element?(live, "#analysis-month-form option[value='3'][selected]")

      {base_pos, _} = :binary.match(html, "Mês Base (Referência)")
      {analysis_pos, _} = :binary.match(html, "Mês em Análise (Foco)")
      assert base_pos < analysis_pos

      assert html =~ "Diferença"
    end

    test "the comparison shows net results instead of account balances", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      assert html =~ "Resultado Líquido"
      assert html =~ "Total Receitas"
      assert html =~ "Total Gastos"
      refute html =~ "Saldo de Abertura"
      refute html =~ "Saldo Final"
      refute html =~ "Superávit"
      refute html =~ "Déficit"
    end

    test "the net result delta compares the analysed month against the base month", %{
      conn: conn,
      acc: acc,
      income_cat: income_cat
    } do
      transaction_fixture(%{
        account_id: acc.id,
        category_id: income_cat.id,
        amount: "100.00",
        date: ~D[2026-02-12],
        description: "Renda fevereiro"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      # Base net = +100,00; analysis net = 500 - 120 = +380,00; delta = +280,00.
      assert html =~ "+R$ 100,00"
      assert html =~ "+R$ 380,00"
      assert html =~ "+R$ 280,00"
    end

    test "an invalid compare param is ignored rather than erroring the page", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2026/3?compare_year=abc&compare_month=xyz")
      assert html =~ "Março"
      refute html =~ "Mês Base (Referência)"
    end

    test "a base month that is not before the analysed month falls back to the previous month",
         %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=5")

      assert html =~ "Mês Base (Referência)"
      assert has_element?(live, "#base-month-form option[value='2'][selected]")
      refute has_element?(live, "#base-month-form option[value='5'][selected]")

      # And the corrected pair is what the controls act on from there.
      live |> element("#base-prev-month") |> render_click()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=1")
    end

    test "the base month cannot be moved onto or past the analysed month", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      assert has_element?(live, "#base-next-month[disabled]")
      assert has_element?(live, "#base-next-year[disabled]")

      # And the event itself is refused, not only hidden behind a disabled button.
      render_click(live, "nav", %{"scope" => "base", "unit" => "month", "dir" => "1"})
      assert has_element?(live, "#base-month-form option[value='2'][selected]")
    end

    test "the analysed month cannot be moved onto or before the base month", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      assert has_element?(live, "#analysis-prev-month[disabled]")
      assert has_element?(live, "#analysis-prev-year[disabled]")

      render_click(live, "nav", %{"scope" => "analysis", "unit" => "month", "dir" => "-1"})
      assert has_element?(live, "#analysis-month-form option[value='3'][selected]")
    end

    test "both sides still navigate away from each other", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      live |> element("#base-prev-month") |> render_click()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=1")

      live |> element("#analysis-next-month") |> render_click()
      assert_patch(live, ~p"/months/2026/4?compare_year=2026&compare_month=1")
    end

    test "the base select cannot pick a month at or after the analysed month", %{conn: conn} do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      live |> form("#base-month-form", %{"month" => "1"}) |> render_change()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=1")

      live |> form("#base-month-form", %{"month" => "6"}) |> render_change()
      assert has_element?(live, "#base-month-form option[value='1'][selected]")
    end

    test "comparing the same month of different years is allowed", %{conn: conn} do
      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2025&compare_month=3")

      assert html =~ "Mês Base (Referência)"
      assert has_element?(live, "#base-year-form option[value='2025'][selected]")
      assert has_element?(live, "#analysis-year-form option[value='2026'][selected]")
    end
  end

  describe "comparison mode category union" do
    test "a category active only in the base month shows R$ 0,00 and a delta on the analysed side",
         %{conn: conn, acc: acc} do
      only_base = category_fixture(%{name: "SoBase", slug: "so-base", type: "variable"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: only_base.id,
        amount: "-40.00",
        date: ~D[2026-02-05],
        description: "Só em fevereiro"
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      base_row = live |> element("#base-expense-row-#{only_base.id}") |> render()
      assert base_row =~ "SoBase"
      assert base_row =~ "R$ 40,00"

      analysis_row = live |> element("#analysis-expense-row-#{only_base.id}") |> render()
      assert analysis_row =~ "SoBase"
      assert analysis_row =~ "R$ 0,00"
      assert analysis_row =~ "-R$ 40,00"
    end

    test "a category active only in the analysed month shows R$ 0,00 on the base side", %{
      conn: conn,
      expense_cat: expense_cat
    } do
      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      base_row = live |> element("#base-expense-row-#{expense_cat.id}") |> render()
      assert base_row =~ "Mercado"
      assert base_row =~ "R$ 0,00"

      analysis_row = live |> element("#analysis-expense-row-#{expense_cat.id}") |> render()
      assert analysis_row =~ "R$ 120,00"
      assert analysis_row =~ "+R$ 120,00"
    end

    test "comparison percentages use the cash-account total", %{
      conn: conn,
      expense_cat: expense_cat
    } do
      card = account_fixture(%{is_credit_card: true})
      bank = account_fixture()
      transport = category_fixture(%{name: "Transporte", slug: "transporte", type: "variable"})

      transaction_fixture(%{
        account_id: card.id,
        category_id: expense_cat.id,
        amount: "-1000.00",
        date: ~D[2026-03-11],
        description: "Mercado no cartao"
      })

      transaction_fixture(%{
        account_id: bank.id,
        category_id: transport.id,
        amount: "-880.00",
        date: ~D[2026-03-13],
        description: "Transporte no debito"
      })

      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      # Same arrangement as the single-month regression, seen from the analysed
      # side of a comparison: the card purchase is out, so Mercado is 120,00 of
      # the month's 1.000,00 and Transporte carries the remaining 88%.
      analysis_row = live |> element("#analysis-expense-row-#{expense_cat.id}") |> render()
      assert analysis_row =~ "R$ 120,00"
      assert analysis_row =~ "12.0%"

      transport_row = live |> element("#analysis-expense-row-#{transport.id}") |> render()
      assert transport_row =~ "88.0%"

      # The panel's own "Total Gastos" line agrees with the rows above it.
      assert html =~ "R$ 1.000,00"
      refute html =~ "R$ 2.000,00"
    end

    test "a category with no movement in either month is not listed at all", %{
      conn: conn,
      acc: acc
    } do
      dormant = category_fixture(%{name: "Dormente", slug: "dormente", type: "variable"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: dormant.id,
        amount: "-33.00",
        date: ~D[2026-01-05],
        description: "Só em janeiro"
      })

      {:ok, live, html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      refute html =~ "Dormente"
      refute has_element?(live, "#base-expense-row-#{dormant.id}")
      refute has_element?(live, "#analysis-expense-row-#{dormant.id}")
    end

    test "income categories follow the same union rule", %{
      conn: conn,
      acc: acc,
      income_cat: income_cat
    } do
      only_base_income = category_fixture(%{name: "RendaExtra", slug: "renda-extra"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: only_base_income.id,
        amount: "60.00",
        date: ~D[2026-02-08],
        description: "Renda extra fevereiro"
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      analysis_row = live |> element("#analysis-income-row-#{only_base_income.id}") |> render()
      assert analysis_row =~ "R$ 0,00"
      assert analysis_row =~ "-R$ 60,00"

      base_row = live |> element("#base-income-row-#{income_cat.id}") |> render()
      assert base_row =~ "R$ 0,00"
    end

    test "both panels list exactly the same categories in the same order", %{
      conn: conn,
      acc: acc
    } do
      cat_a = category_fixture(%{name: "CatA", slug: "cat-a", type: "variable"})
      cat_b = category_fixture(%{name: "CatB", slug: "cat-b", type: "variable"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: cat_a.id,
        amount: "-300.00",
        date: ~D[2026-03-05],
        description: "Análise CatA"
      })

      transaction_fixture(%{
        account_id: acc.id,
        category_id: cat_b.id,
        amount: "-100.00",
        date: ~D[2026-03-06],
        description: "Análise CatB"
      })

      transaction_fixture(%{
        account_id: acc.id,
        category_id: cat_b.id,
        amount: "-900.00",
        date: ~D[2026-02-06],
        description: "Base CatB"
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      base_ids = rendered_row_ids(live, "base-expense-row-")
      analysis_ids = rendered_row_ids(live, "analysis-expense-row-")

      assert base_ids == analysis_ids
      assert cat_a.id in base_ids
      assert cat_b.id in base_ids

      # The analysed month's own ranking drives the shared order (CatA > CatB in March),
      # even though the base month ranks CatB first.
      assert Enum.find_index(base_ids, &(&1 == cat_a.id)) <
               Enum.find_index(base_ids, &(&1 == cat_b.id))
    end

    test "an uncategorized row participates in the union", %{conn: conn, acc: acc} do
      transaction_fixture(%{
        account_id: acc.id,
        amount: "-15.00",
        date: ~D[2026-03-07],
        description: "Sem categoria em março"
      })

      {:ok, live, _html} = live(conn, ~p"/months/2026/3?compare_year=2026&compare_month=2")

      analysis_row = live |> element("#analysis-expense-row-nil") |> render()
      assert analysis_row =~ "R$ 15,00"

      base_row = live |> element("#base-expense-row-nil") |> render()
      assert base_row =~ "R$ 0,00"
    end

    test "a month pair with no movement at all renders the empty states", %{conn: conn} do
      {:ok, _live, html} = live(conn, ~p"/months/2024/7?compare_year=2024&compare_month=6")

      assert html =~ "Nenhuma receita registrada neste mês."
      assert html =~ "Nenhuma despesa registrada neste mês."
    end
  end

  describe "comparison drill-down" do
    @compare_path "/months/2026/3?compare_year=2026&compare_month=2"

    setup %{acc: acc, expense_cat: expense_cat, income_cat: income_cat} do
      transaction_fixture(%{
        account_id: acc.id,
        category_id: expense_cat.id,
        amount: "-80.00",
        date: ~D[2026-02-10],
        description: "Mercado fevereiro"
      })

      transaction_fixture(%{
        account_id: acc.id,
        category_id: income_cat.id,
        amount: "100.00",
        date: ~D[2026-02-12],
        description: "Renda fevereiro"
      })

      :ok
    end

    test "clicking a row in either panel opens and closes it in both panels", %{
      conn: conn,
      expense_cat: cat
    } do
      {:ok, live, _html} = live(conn, @compare_path)

      refute has_element?(live, "[id*='-detail-']")

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()

      base_detail = live |> element("#base-expense-detail-#{cat.id}") |> render()
      analysis_detail = live |> element("#analysis-expense-detail-#{cat.id}") |> render()

      assert base_detail =~ "Mercado fevereiro"
      assert base_detail =~ "R$ -80,00"
      refute base_detail =~ "Compra mercado"
      assert analysis_detail =~ "Compra mercado"
      assert analysis_detail =~ "R$ -120,00"
      refute analysis_detail =~ "Mercado fevereiro"
      assert live |> element("#analysis-expense-row-#{cat.id}") |> render() =~ "⌄"

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()
      refute has_element?(live, "[id*='-detail-']")

      live |> element("#base-expense-row-#{cat.id}") |> render_click()
      assert has_element?(live, "#base-expense-detail-#{cat.id}")
      assert has_element?(live, "#analysis-expense-detail-#{cat.id}")

      live |> element("#base-expense-row-#{cat.id}") |> render_click()
      refute has_element?(live, "[id*='-detail-']")
    end

    test "row amounts, section totals and deltas do not change while expanding", %{
      conn: conn,
      expense_cat: cat,
      income_cat: income_cat
    } do
      {:ok, live, _html} = live(conn, @compare_path)

      before = figures(live, [cat.id], [income_cat.id])

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()
      live |> element("#base-income-row-#{income_cat.id}") |> render_click()
      assert figures(live, [cat.id], [income_cat.id]) == before

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()
      live |> element("#base-income-row-#{income_cat.id}") |> render_click()
      assert figures(live, [cat.id], [income_cat.id]) == before
    end

    test "each side's listed amounts add up to that side's row amount", %{
      conn: conn,
      expense_cat: cat
    } do
      # base: 80 cash + 100 card purchase; analysis: 120 cash + 300 card purchase.
      card_bill(cat, "-500.00", "-100.00", ~D[2026-02-20])
      card_bill(cat, "-500.00", "-300.00", ~D[2026-03-20], "Fatura marco")

      {:ok, live, _html} = live(conn, @compare_path)

      assert live |> element("#base-expense-row-#{cat.id}") |> render() =~ "R$ 180,00"
      assert live |> element("#analysis-expense-row-#{cat.id}") |> render() =~ "R$ 420,00"

      live |> element("#base-expense-row-#{cat.id}") |> render_click()

      assert compare_sum(live, :base, "debit:#{cat.id}") == Decimal.new("-180.00")
      assert compare_sum(live, :analysis, "debit:#{cat.id}") == Decimal.new("-420.00")

      assert live |> element("#analysis-expense-detail-#{cat.id}") |> render() =~
               "Mercado no cartao"
    end

    test "an income row expands the same way", %{conn: conn, income_cat: cat} do
      {:ok, live, _html} = live(conn, @compare_path)

      live |> element("#base-income-row-#{cat.id}") |> render_click()

      assert live |> element("#base-income-detail-#{cat.id}") |> render() =~ "Renda fevereiro"
      assert live |> element("#analysis-income-detail-#{cat.id}") |> render() =~ "Salário"
      assert compare_sum(live, :base, "credit:#{cat.id}") == Decimal.new("100.00")
      assert compare_sum(live, :analysis, "credit:#{cat.id}") == Decimal.new("500.00")
    end

    test "a zero side has no expand control and says it has no entries when opened", %{
      conn: conn,
      acc: acc
    } do
      only_analysis = category_fixture(%{name: "SoMarco", slug: "so-marco", type: "variable"})

      transaction_fixture(%{
        account_id: acc.id,
        category_id: only_analysis.id,
        amount: "-45.00",
        date: ~D[2026-03-08],
        description: "Só em março"
      })

      {:ok, live, _html} = live(conn, @compare_path)

      refute has_element?(live, "#base-expense-row-#{only_analysis.id}[phx-click]")
      refute live |> element("#base-expense-row-#{only_analysis.id}") |> render() =~ "›"
      assert has_element?(live, "#analysis-expense-row-#{only_analysis.id}[phx-click]")
      assert live |> element("#analysis-expense-row-#{only_analysis.id}") |> render() =~ "›"

      live |> element("#analysis-expense-row-#{only_analysis.id}") |> render_click()

      base_detail = live |> element("#base-expense-detail-#{only_analysis.id}") |> render()
      assert base_detail =~ "Sem lançamentos neste mês."
      refute base_detail =~ "Só em março"

      assert live |> element("#analysis-expense-detail-#{only_analysis.id}") |> render() =~
               "Só em março"
    end

    test "changing the compared months collapses every row", %{conn: conn, expense_cat: cat} do
      {:ok, live, _html} = live(conn, @compare_path)

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()
      assert has_element?(live, "#base-expense-detail-#{cat.id}")

      live |> element("#base-prev-month") |> render_click()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=1")
      refute has_element?(live, "[id*='-detail-']")

      live |> form("#base-month-form", %{"month" => "2"}) |> render_change()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=2")
      refute has_element?(live, "[id*='-detail-']")

      live |> element("#analysis-expense-row-#{cat.id}") |> render_click()
      assert has_element?(live, "#analysis-expense-detail-#{cat.id}")

      live |> element("#toggle-compare") |> render_click()
      assert_patch(live, ~p"/months/2026/3")
      live |> element("#toggle-compare") |> render_click()
      assert_patch(live, ~p"/months/2026/3?compare_year=2026&compare_month=2")
      refute has_element?(live, "[id*='-detail-']")

      %{socket: socket} = :sys.get_state(live.pid)
      assert MapSet.size(socket.assigns.comparison.expanded) == 0
    end
  end

  # The rendered money of the given rows and of the section totals, with the
  # chevron left out, in both panels.
  defp figures(live, expense_ids, income_ids) do
    rows =
      for side <- ["base", "analysis"],
          {section, ids} <- [{"expense", expense_ids}, {"income", income_ids}],
          id <- ids,
          do: "##{side}-#{section}-row-#{id}"

    totals =
      for side <- ["base", "analysis"], section <- ["expense", "income"] do
        "##{side}-#{section}-total"
      end

    Map.new(rows ++ totals, fn selector ->
      html = live |> element(selector) |> render()
      {selector, Regex.scan(~r/[+-]?R\$ [\d.,]+|[\d.]+%/, html)}
    end)
  end

  defp compare_sum(live, side, row_key) do
    %{socket: socket} = :sys.get_state(live.pid)

    socket.assigns.comparison.transactions
    |> Map.fetch!(side)
    |> Map.fetch!(row_key)
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.amount))
  end

  # A bill payment on a cash account with one card purchase of `cat` linked to it.
  defp card_bill(cat, payment_amount, child_amount, date, description \\ "Fatura") do
    cc =
      CashLens.Categories.get_category_by_slug(
        CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id()),
        "cartao-de-credito"
      ) ||
        category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})

    card = account_fixture(%{is_credit_card: true})
    bank = account_fixture(%{is_credit_card: false})

    payment =
      transaction_fixture(%{
        account_id: bank.id,
        category_id: cc.id,
        amount: payment_amount,
        date: date,
        description: description
      })

    child =
      transaction_fixture(%{
        account_id: card.id,
        category_id: cat.id,
        amount: child_amount,
        date: Date.add(date, -40),
        description: "Mercado no cartao"
      })

    {1, _} =
      from(t in CashLens.Transactions.Transaction, where: t.id == ^child.id)
      |> CashLens.Repo.update_all(set: [parent_transaction_id: payment.id])

    %{cc: cc, payment: payment}
  end

  # October 2026: a Pix opened into two orders and a card charge (inside a bill
  # payment) opened into one; September has a partly explained Pix of its own.
  defp linked_orders_month do
    user = CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())

    cc =
      CashLens.Categories.get_category_by_slug(user, "cartao-de-credito") ||
        category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})

    casa = category_fixture(%{name: "Casa", slug: "casa"})
    compras = category_fixture(%{name: "Compras", slug: "compras"})
    bank = account_fixture(%{is_credit_card: false})
    card = account_fixture(%{is_credit_card: true})

    ledger =
      account_fixture(%{name: "Mercado Livre", is_order_ledger: true, accepts_import: false})

    tx = fn account, category, amount, date, description ->
      transaction_fixture(%{
        account_id: account.id,
        category_id: category && category.id,
        amount: amount,
        date: date,
        description: description
      })
    end

    parent = fn child, parent ->
      {1, _} =
        from(t in CashLens.Transactions.Transaction, where: t.id == ^child.id)
        |> CashLens.Repo.update_all(set: [parent_transaction_id: parent.id])
    end

    tx.(bank, casa, "-90.00", ~D[2026-10-03], "Loja casa")
    pix = tx.(bank, compras, "-389.90", ~D[2026-10-05], "Pix Mercado Pago")
    parent.(tx.(ledger, casa, "-249.90", ~D[2026-10-01], "Pedido Casa Pix"), pix)
    parent.(tx.(ledger, nil, "-140.00", ~D[2026-10-01], "Pedido sem categoria"), pix)

    payment = tx.(bank, cc, "-1000.00", ~D[2026-10-10], "Fatura outubro")
    charge = tx.(card, compras, "-450.00", ~D[2026-09-15], "MERCADOLIVRE compra")
    parent.(charge, payment)
    parent.(tx.(ledger, casa, "-320.00", ~D[2026-09-14], "Pedido Casa cartao"), charge)

    september = tx.(bank, compras, "-50.00", ~D[2026-09-20], "Pix setembro")
    parent.(tx.(ledger, casa, "-30.00", ~D[2026-09-19], "Pedido setembro"), september)

    %{casa: casa, ml_key: CashLens.Transactions.order_remainder_key()}
  end

  defp expanded_sum(live, row_key) do
    %{socket: socket} = :sys.get_state(live.pid)

    socket.assigns.single.transactions
    |> Map.fetch!(row_key)
    |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.amount))
  end

  defp rendered_row_ids(live, prefix) do
    live
    |> render()
    |> then(&Regex.scan(~r/id="#{prefix}([^"]+)"/, &1))
    |> Enum.map(fn [_, id] -> id end)
  end

  describe "tenancy" do
    test "the month page does not count another user's balances", %{conn: conn} do
      %{a: other} = cross_tenant()
      account = account_fixture(%{user: other, name: "Foreign account", is_credit_card: false})

      balance_fixture(%{
        user: other,
        account_id: account.id,
        year: 2026,
        month: 3,
        initial_balance: "7777.00",
        final_balance: "8888.00"
      })

      {:ok, _live, html} = live(conn, ~p"/months/2026/3")
      refute html =~ "Foreign account"
      refute html =~ "7.777,00"
      refute html =~ "8.888,00"
    end
  end
end
