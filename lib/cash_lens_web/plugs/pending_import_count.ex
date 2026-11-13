defmodule CashLensWeb.Plugs.PendingImportCount do
  @moduledoc """
  Assigns `:pending_import_count` on the conn for controller-rendered pages
  (the dashboard, `/account`), the counterpart of the
  `CashLensWeb.PendingImportCount` LiveView hook: the app layout's sidebar
  badge reads it on every screen (CL-102).

  Must run after `:fetch_current_user`, which assigns `:current_user` and pins
  it for row-level security; without a user the count is `0` and nothing is
  queried.
  """
  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    assign(
      conn,
      :pending_import_count,
      CashLensWeb.PendingImportCount.count(conn.assigns[:current_user])
    )
  end
end
