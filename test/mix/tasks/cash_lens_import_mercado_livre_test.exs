defmodule Mix.Tasks.CashLens.ImportMercadoLivreTest do
  use CashLens.DataCase, async: false

  import ExUnit.CaptureIO

  alias CashLens.Accounts.Account
  alias CashLens.Ownership
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User
  alias Mix.Tasks.CashLens.ImportMercadoLivre

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id)}
  end

  defp write_tmp_file!(content) do
    path =
      Path.join(
        System.tmp_dir!(),
        "ml_task_#{System.unique_integer([:positive])}.json"
      )

    File.write!(path, content)
    on_exit(fn -> File.rm(path) end)
    path
  end

  test "imports orders and prints summary lines on first and second runs", %{user: user} do
    path =
      write_tmp_file!(
        Jason.encode!([
          %{
            "orderId" => "2000011234567890",
            "title" => "Produto X",
            "priceStr" => "65,94",
            "dateStr" => "13 de fev."
          },
          %{
            "orderId" => "2000011112223334",
            "title" => "Fone Bluetooth",
            "priceStr" => "1.200,00",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "2000011112223334-p2",
            "title" => "Fone Bluetooth",
            "priceStr" => "388,90",
            "dateStr" => "6 de fevereiro de 2025"
          },
          %{
            "orderId" => "2000011112229999",
            "title" => "Zero",
            "priceStr" => "0,00",
            "dateStr" => "1 de jan."
          }
        ])
      )

    out1 =
      capture_io(fn ->
        ImportMercadoLivre.run([
          "--user",
          user.email,
          "--reference-date",
          "2025-03-01",
          path
        ])
      end)

    assert out1 =~ "Conta: Mercado Livre (criada)"
    assert out1 =~ "✓ 3 importados, 0 já existiam, 1 ignorados (sem valor ou data)"

    out2 =
      capture_io(fn ->
        ImportMercadoLivre.run([
          "--user",
          user.email,
          "--reference-date",
          "2025-03-01",
          path
        ])
      end)

    assert out2 =~ "Conta: Mercado Livre\n"
    assert out2 =~ "✓ 0 importados, 3 já existiam, 1 ignorados (sem valor ou data)"
  end

  test "exits with status 1 and creates nothing on a malformed file", %{user: user} do
    path = write_tmp_file!(~s({"not": "an array"}))

    err =
      capture_io(:stderr, fn ->
        assert catch_exit(ImportMercadoLivre.run(["--user", user.email, path])) ==
                 {:shutdown, 1}
      end)

    assert err =~ path
    assert err =~ "não é uma lista de pedidos JSON"
    assert Repo.aggregate(Ownership.scope(Account, user), :count) == 0
    assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 0
  end

  test "accepts --clean flag and removes unlinked orders", %{user: user} do
    path1 =
      write_tmp_file!(
        Jason.encode!([
          %{
            "orderId" => "ORD-1",
            "title" => "Item 1",
            "priceStr" => "50,00",
            "dateStr" => "10 de janeiro de 2025"
          }
        ])
      )

    ImportMercadoLivre.run(["--user", user.email, "--reference-date", "2025-02-01", path1])

    assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 1

    path2 =
      write_tmp_file!(
        Jason.encode!([
          %{
            "orderId" => "ORD-2",
            "title" => "Item 2",
            "priceStr" => "75,00",
            "dateStr" => "11 de janeiro de 2025"
          }
        ])
      )

    out =
      capture_io(fn ->
        ImportMercadoLivre.run([
          "--user",
          user.email,
          "--reference-date",
          "2025-02-01",
          "--clean",
          path2
        ])
      end)

    assert out =~ "1 pedidos não vinculados removidos"
    assert out =~ "✓ 1 importados, 0 já existiam, 0 ignorados"
    assert Repo.aggregate(Ownership.scope(Transaction, user), :count) == 1

    assert Repo.one(from t in Ownership.scope(Transaction, user), select: t.external_id) ==
             "ORD-2"
  end

  # CL-101 reversed CL-84's write-only rule: the scraper now reads the existing
  # file to keep orders older than the SINCE cutoff, so no read-check here.
  test "replacement scraper is valid JS and old scripts are removed" do
    scraper_path = "assets/scrapers/mercado_livre_orders.js"
    assert File.regular?(scraper_path)

    {output, status} = System.cmd("node", ["--check", scraper_path], stderr_to_stdout: true)
    assert status == 0, "node --check failed: #{output}"

    refute File.exists?("scripts/extract_mercado_livre.js")
    refute File.exists?("scripts/match_mercado_livre.exs")
  end
end
