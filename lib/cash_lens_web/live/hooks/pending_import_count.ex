defmodule CashLensWeb.PendingImportCount do
  @moduledoc """
  Assigns `:pending_import_count` to every LiveView in the app `live_session`.

  The global layout shows a badge on the "Central de Importação" sidebar entry
  with the number of possible duplicates still waiting for review (CL-102), so
  they are noticed from any screen. The count is read once on mount; on
  `/imports` the LiveView keeps it current as rows are imported and resolved.

  Runs after `CashLensWeb.UserAuth`'s `:require_enabled_user`, which assigns
  `:current_user` and pins it for row-level security.
  """
  import Phoenix.Component, only: [assign: 3]

  alias CashLens.Transactions

  def on_mount(:default, _params, _session, socket) do
    {:cont, assign(socket, :pending_import_count, count(socket.assigns[:current_user]))}
  end

  @doc "The pending-row count for `user`, `0` without one."
  def count(nil), do: 0
  def count(user), do: Transactions.count_pending_rows(user)
end
