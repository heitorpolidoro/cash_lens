defmodule CashLensWeb.RlsBindBudgetTest do
  @moduledoc """
  How many times a screen binds the current user for row-level security.

  `CashLens.Repo` binds the user with `BEGIN`, `set_config`, the query and
  `COMMIT` — once per call made outside a bound transaction. These screens run
  each data-loading callback inside one `Repo.scoped/1` transaction instead, so
  their cost is one bind per callback whatever the number of queries.

  The budgets count the binds that stay outside the screen's own callbacks: the
  `PendingImportCount` plug on every HTTP request and the `PendingImportCount`
  on_mount hook on every LiveView mount, one bind each. The fixture set gives
  every screen several queries to make, so a callback that lost its wrapper
  shows up as several binds, not one.
  """
  # Never async: binds are counted from telemetry, which is global.
  use CashLensWeb.ConnCase, async: false

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.CreditCardsFixtures
  import CashLens.ForecastFixtures
  import CashLens.TransactionsFixtures
  import Phoenix.LiveViewTest

  alias CashLens.QueryCounter

  # The plug, then the whole dashboard action.
  @dashboard_budget 2
  # The plug, the on_mount hook, `mount`, `handle_params`.
  @disconnected_budget 4
  # The on_mount hook, `mount`, `handle_params`.
  @connected_budget 3
  # The event handler.
  @event_budget 1

  setup do
    today = Date.utc_today()
    groceries = category_fixture(%{name: "Mercado", type: "variable"})
    rent = category_fixture(%{name: "Aluguel", type: "fixed"})
    cash = account_fixture(%{name: "Conta Corrente", balance: "1000.00"})
    card = account_fixture(%{name: "Cartão", is_credit_card: true, closing_day: 5, due_day: 15})

    [_rent, expense | _] =
      for {account, category, amount} <- [
            {cash, rent, "-1500.00"},
            {cash, groceries, "-200.00"},
            {card, groceries, "-120.00"},
            {cash, nil, "3000.00"}
          ] do
        transaction_fixture(%{
          account_id: account.id,
          category_id: category && category.id,
          amount: amount,
          date: today,
          description: "Movimento #{amount}"
        })
      end

    competencia = Date.beginning_of_month(today)

    statement =
      statement_fixture(%{
        account: card,
        competencia: competencia,
        due_date: Date.new!(competencia.year, competencia.month, card.due_day),
        total_a_pagar: Decimal.new("120.00")
      })

    item =
      recurring_item_fixture(%{
        category_id: rent.id,
        label: "Aluguel",
        day_of_month: 10,
        amount: "-1500.00"
      })

    %{today: today, groceries: groceries, item: item, expense: expense, statement: statement}
  end

  # `users` has no row-level security, and on the disconnected render the plug
  # has already pinned the user when the `UserAuth` hook reads it again.
  test "the UserAuth session lookup binds nothing, even with a user pinned", %{user: user} do
    session = %{"user_id" => user.id, "session_nonce" => user.session_nonce}

    {{:cont, socket}, counts} =
      QueryCounter.count(fn ->
        CashLensWeb.UserAuth.on_mount(
          :require_enabled_user,
          %{},
          session,
          %Phoenix.LiveView.Socket{}
        )
      end)

    assert socket.assigns.current_user.id == user.id
    assert QueryCounter.binds(counts, self()) == 0
  end

  test "GET / binds once for the whole dashboard action", %{conn: conn} do
    {conn, counts} = QueryCounter.count(fn -> get(conn, ~p"/") end)

    assert html_response(conn, 200) =~ "Dashboard Financeiro"
    assert_binds(counts, self(), @dashboard_budget, "GET /")
  end

  for screen <- [:transactions, :month, :forecast, :statements, :reimbursements] do
    @screen screen

    describe "#{screen}" do
      test "the disconnected render stays inside its bind budget", %{conn: conn} = context do
        {path, _event, _payload} = screen(@screen, context)

        {conn, counts} = QueryCounter.count(fn -> get(conn, path) end)

        assert html_response(conn, 200)
        assert_binds(counts, self(), @disconnected_budget, "GET #{path}")
      end

      test "the connected mount stays inside its bind budget", %{conn: conn} = context do
        {path, _event, _payload} = screen(@screen, context)

        {{:ok, view, _html}, counts} = QueryCounter.count(fn -> live(conn, path) end)

        assert_binds(counts, view.pid, @connected_budget, "connected mount of #{path}")
      end

      test "a data-reloading event binds once", %{conn: conn} = context do
        {path, event, payload} = screen(@screen, context)
        {:ok, view, _html} = live(conn, path)

        {_html, counts} = QueryCounter.count(fn -> render_hook(view, event, payload) end)

        assert_binds(counts, view.pid, @event_budget, "#{event} on #{path}")
      end
    end
  end

  @scoped_live_views ~w(
    lib/cash_lens_web/live/credit_card_statement_live/index.ex
    lib/cash_lens_web/live/forecast_live/index.ex
    lib/cash_lens_web/live/month_live/show.ex
    lib/cash_lens_web/live/reimbursement_live/index.ex
    lib/cash_lens_web/live/transaction_live/index.ex
  )

  # The scoped transaction must never stay open across an external call, a
  # task or file IO, so opting a screen in is a reviewed decision.
  test "only the listed LiveViews opt in, and none of them nor the dashboard leaves the database" do
    opted_in =
      "lib/**/*.ex"
      |> Path.wildcard()
      |> Enum.filter(&(File.read!(&1) =~ ~r/^\s*use CashLensWeb\.RlsScopedLive\b/m))
      |> Enum.sort()

    assert opted_in == @scoped_live_views

    for path <- ["lib/cash_lens_web/dashboard_summary.ex" | @scoped_live_views] do
      refute File.read!(path) =~ ~r/Anthropic|\bReq\.|\bFile\.|\bTask\.|start_async/,
             "#{path} calls an external service, a task or the filesystem"
    end
  end

  # One event per screen that reads and writes the database in its own handler.
  # Filter events that patch the URL are not used: their reload runs in
  # `handle_params`, a callback of its own (and a bind of its own).
  defp screen(:transactions, %{expense: expense}),
    do: {~p"/transactions", "mark_reimbursable", %{"id" => expense.id}}

  defp screen(:month, %{today: today, groceries: groceries}),
    do:
      {~p"/months/#{today.year}/#{today.month}", "toggle_category",
       %{"category_id" => "expense:#{groceries.id}"}}

  defp screen(:forecast, %{item: item}),
    do: {~p"/forecast", "toggle_active", %{"id" => item.id}}

  defp screen(:statements, %{statement: statement}),
    do: {~p"/statements?id=#{statement.id}", "save_total", %{"total_a_pagar" => "130,00"}}

  defp screen(:reimbursements, %{expense: expense}),
    do: {~p"/reimbursements", "mark_reimbursable", %{"id" => expense.id}}

  defp assert_binds(counts, pid, budget, label) do
    binds = QueryCounter.binds(counts, pid)

    assert binds > 0,
           "#{label} recorded 0 binds for #{inspect(pid)}."

    assert binds <= budget,
           "#{label} bound the user #{binds} times, over the budget of #{budget}."
  end
end
