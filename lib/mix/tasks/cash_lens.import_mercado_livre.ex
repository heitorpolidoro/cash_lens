defmodule Mix.Tasks.CashLens.ImportMercadoLivre do
  @shortdoc "Importa compras do Mercado Livre para a conta de pedidos do usuário"
  @moduledoc """
  Importa pedidos do Mercado Livre a partir do arquivo gerado pelo scraper.

      mix cash_lens.import_mercado_livre [--user <email>] [--reference-date YYYY-MM-DD] [--clean] [<caminho>]

  `<caminho>` padrão: `statements/mercado_livre_compras.json`.
  """
  use Mix.Task

  alias CashLens.MercadoLivre
  alias CashLens.Ownership

  @default_path "statements/mercado_livre_compras.json"

  @impl Mix.Task
  def run(args) do
    {opts, rest, invalid} =
      OptionParser.parse(args, strict: [user: :string, reference_date: :string, clean: :boolean])

    cond do
      invalid != [] ->
        usage()

      length(rest) > 1 ->
        usage()

      true ->
        path = List.first(rest) || @default_path
        import_opts = build_import_opts(opts)
        run_import(Keyword.get(opts, :user), path, import_opts)
    end
  end

  defp build_import_opts(opts) do
    clean_opts = if Keyword.get(opts, :clean, false), do: [clean: true], else: []

    case Keyword.get(opts, :reference_date) do
      nil ->
        clean_opts

      date_str ->
        case Date.from_iso8601(date_str) do
          {:ok, date} ->
            [reference_date: date] ++ clean_opts

          _ ->
            Mix.shell().error("✗ Data de referência inválida: #{date_str} (use YYYY-MM-DD)")
            exit({:shutdown, 1})
        end
    end
  end

  defp run_import(email, path, import_opts) do
    Mix.Task.run("app.start")
    user = Ownership.operator_user!(email)

    case MercadoLivre.import_orders(user, path, import_opts) do
      {:ok, result} ->
        account_line =
          if result.account_created,
            do: "Conta: Mercado Livre (criada)",
            else: "Conta: Mercado Livre"

        Mix.shell().info(account_line)

        if Keyword.get(import_opts, :clean, false) do
          Mix.shell().info("✓ #{result.cleaned} pedidos não vinculados removidos")
        end

        Mix.shell().info(
          "✓ #{result.imported} importados, #{result.existing} já existiam, #{result.skipped} ignorados (sem valor ou data)"
        )

      {:error, reason} when reason in [:invalid_json, :invalid_format] ->
        Mix.shell().error("✗ #{path}: não é uma lista de pedidos JSON")
        exit({:shutdown, 1})

      {:error, reason} ->
        Mix.shell().error("✗ #{path}: #{:file.format_error(reason)}")
        exit({:shutdown, 1})
    end
  end

  defp usage do
    Mix.shell().error(
      "Uso: mix cash_lens.import_mercado_livre [--user <email>] [--reference-date YYYY-MM-DD] [--clean] [<caminho>]"
    )

    exit({:shutdown, 2})
  end
end
