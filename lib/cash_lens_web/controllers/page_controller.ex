defmodule CashLensWeb.PageController do
  use CashLensWeb, :controller

  alias CashLensWeb.DashboardSummary

  def home(conn, _params) do
    assigns = DashboardSummary.build(conn.assigns.current_user, Date.utc_today())

    render(conn, :home, Map.put(assigns, :layout, {CashLensWeb.Layouts, :app}))
  end

  def chrome_devtools(conn, _params) do
    send_resp(conn, :no_content, "")
  end
end
