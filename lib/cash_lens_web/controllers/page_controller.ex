defmodule CashLensWeb.PageController do
  use CashLensWeb, :controller

  alias CashLens.Repo
  alias CashLensWeb.DashboardSummary

  def action(conn, _opts) do
    # Every dashboard query runs in one transaction bound to the user for
    # row-level security, not one per query. `DashboardSummary` calls no
    # external service and reads no file, so the transaction stays short.
    Repo.scoped(fn -> apply(__MODULE__, action_name(conn), [conn, conn.params]) end)
  end

  def home(conn, _params) do
    assigns = DashboardSummary.build(conn.assigns.current_user, Date.utc_today())
    render(conn, :home, Map.put(assigns, :layout, {CashLensWeb.Layouts, :app}))
  end

  def chrome_devtools(conn, _params) do
    send_resp(conn, :no_content, "")
  end
end
