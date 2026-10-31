defmodule Mix.Tasks.CashLens.LinkMercadoLivre do
  @shortdoc "Vincula automaticamente compras do Mercado Livre aos lançamentos que as pagaram"
  @moduledoc """
  Vincula automaticamente pedidos do Mercado Livre aos lançamentos de cartão ou Pix.

      mix cash_lens.link_mercado_livre [--user <email>]
  """
  use Mix.Task

  alias CashLens.MercadoLivre
  alias CashLens.Ownership

  @impl Mix.Task
  def run(args) do
    case OptionParser.parse(args, strict: [user: :string]) do
      {_opts, [], []} ->
        {email, []} = Ownership.operator_parse_args(args)
        run_link(email)

      _ ->
        usage()
    end
  end

  defp run_link(email) do
    Mix.Task.run("app.start")
    user = Ownership.operator_user!(email)

    result = MercadoLivre.auto_link(user)
    skipped = result.ambiguous + result.unmatched

    Mix.shell().info(
      "Linked: #{result.linked}, skipped: #{skipped} (ambiguous: #{result.ambiguous}, unmatched: #{result.unmatched})"
    )
  end

  defp usage do
    Mix.shell().error("Uso: mix cash_lens.link_mercado_livre [--user <email>]")
    exit({:shutdown, 2})
  end
end
