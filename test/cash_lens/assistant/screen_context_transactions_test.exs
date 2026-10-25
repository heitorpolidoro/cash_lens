defmodule CashLens.Assistant.ScreenContextTransactionsTest do
  use CashLens.DataCase, async: true

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Assistant.ScreenContext
  alias CashLens.Transactions
  alias CashLens.Users.User
  alias CashLensWeb.Formatters
  alias CashLensWeb.TransactionLive.Filters

  setup %{current_user_id: user_id} do
    %{user: Repo.get!(User, user_id)}
  end

  test "transactions summary carries the filters, totals, count and first rows", %{user: user} do
    account = account_fixture(%{name: "Conta Filtrada"})
    other = account_fixture(%{name: "Outra Conta"})
    home = category_fixture(%{name: "Casa"})
    groceries = category_fixture(%{name: "Mercado", parent_id: home.id})

    # 20 matching rows: 19 expenses, the newest one categorized, and a refund.
    for day <- 1..19 do
      transaction_fixture(%{
        account_id: account.id,
        category_id: if(day == 19, do: groceries.id),
        date: Date.new!(2026, 3, day),
        description: "Mercado #{day}",
        amount: "-#{day}.00"
      })
    end

    transaction_fixture(%{
      account_id: account.id,
      date: ~D[2026-03-20],
      description: "Mercado estorno",
      amount: "50.00"
    })

    # Each one outside a single filter.
    transaction_fixture(%{account_id: other.id, date: ~D[2026-03-05], description: "Mercado B"})
    transaction_fixture(%{account_id: account.id, date: ~D[2026-04-05], description: "Mercado C"})
    transaction_fixture(%{account_id: account.id, date: ~D[2026-03-06], description: "Padaria"})

    params = %{
      "account_id" => account.id,
      "month" => "3",
      "year" => "2026",
      "search" => "Mercado"
    }

    mapped = params |> Filters.from_params() |> Filters.map_filters()
    lines = user |> ScreenContext.screen_context("/transactions", params) |> String.split("\n")

    assert hd(lines) == "Tela: Transações (/transactions)"

    assert line_with(lines, "Filtros:") ==
             ~s(Filtros: período Março 2026; conta Conta Filtrada; busca "Mercado")

    count = Transactions.count_transactions(user, mapped)
    assert count == 20
    assert "Transações no recorte: #{count}" in lines

    %{cash: cash, cards: cards} = Transactions.get_filtered_summary(user, mapped)
    assert cards.count == 0
    assert "Em contas: entradas #{money(cash.income)}, saídas #{money(cash.expenses)}" in lines
    assert "Em contas: entradas R$ 50,00, saídas R$ 190,00" in lines
    refute Enum.any?(lines, &String.starts_with?(&1, "Em cartões"))
    # A filter is on, so the screen shows its summary card instead of the
    # statement health bar.
    refute Enum.any?(lines, &String.starts_with?(&1, "Saúde do extrato"))

    rows = section(lines, "Primeiras linhas:")
    assert length(rows) == 15
    assert List.last(lines) == "… mais 5 transações no recorte"

    # The screen's order and its first rows, one per line.
    assert Enum.take(rows, 2) == [
             "- 20/03/2026 · Mercado estorno · Conta Filtrada · sem categoria · R$ 50,00",
             "- 19/03/2026 · Mercado 19 · Conta Filtrada · Casa > Mercado · R$ -19,00"
           ]

    assert List.last(rows) =~ "- 06/03/2026 · Mercado 6 ·"

    # The order the spec lays out.
    order =
      Enum.map(
        ["Filtros:", "Transações no recorte", "Em contas", "Primeiras linhas:", "… mais"],
        fn prefix -> Enum.find_index(lines, &String.starts_with?(&1, prefix)) end
      )

    assert order == Enum.sort(order)
  end

  test "transactions summary ignores unknown keys and invalid sort_order", %{user: user} do
    account = account_fixture(%{name: "Conta Corrente"})
    transaction_fixture(%{account_id: account.id, date: ~D[2026-01-05], description: "Antiga"})
    transaction_fixture(%{account_id: account.id, date: ~D[2026-03-05], description: "Nova"})

    plain = ScreenContext.screen_context(user, "/transactions", %{})

    assert ScreenContext.screen_context(user, "/transactions", %{
             "foo" => "1",
             "sort_order" => "bogus"
           }) == plain

    assert ScreenContext.screen_context(user, "/transactions", %{
             "period" => "2026-03",
             "month" => "13",
             "year" => "20x6",
             "account_id" => "x",
             "category_id" => ["nil"],
             "date" => "2026-02-30",
             "type" => "expense"
           }) == plain

    assert plain =~ "Filtros: nenhum (extrato completo)"
    assert plain =~ "Transações no recorte: 2"
    # Newest first, as the screen lists them.
    assert section(plain, "Primeiras linhas:") |> hd() =~ "05/03/2026 · Nova"
  end

  test "an open transaction modal adds its row to the summary", %{user: user} do
    account = account_fixture(%{name: "Conta do Modal"})

    tx =
      transaction_fixture(%{
        account_id: account.id,
        date: ~D[2026-05-10],
        description: "Aberta no modal",
        amount: "-42.00"
      })

    opened =
      "Transação aberta: 10/05/2026 · Aberta no modal · Conta do Modal · sem categoria · " <>
        "R$ -42,00"

    for path <- ["/transactions/#{tx.id}", "/transactions/#{tx.id}/edit"] do
      assert [title, ^opened, filters | _] =
               user |> ScreenContext.screen_context(path, %{}) |> String.split("\n")

      assert title == "Tela: Transações (#{path})"
      assert filters == "Filtros: nenhum (extrato completo)"
    end

    assert [_title, "Formulário de nova transação aberto", "Filtros: " <> _ | _] =
             user |> ScreenContext.screen_context("/transactions/new", %{}) |> String.split("\n")

    %{a: other} = cross_tenant()
    theirs = transaction_fixture(%{user: other, description: "Modal do outro"})

    for id <- [theirs.id, Ecto.UUID.generate(), "nao-e-uuid"] do
      summary = ScreenContext.screen_context(user, "/transactions/#{id}", %{})

      assert [_title, "Filtros: " <> _ | _] = String.split(summary, "\n")
      refute summary =~ "Transação aberta"
      refute summary =~ "Modal do outro"
    end
  end

  test "another user's transactions never appear in the transactions summary", %{user: user} do
    %{a: other} = cross_tenant()

    their_account = account_fixture(%{user: other, name: "ContaSecretaDoOutro"})
    their_category = category_fixture(%{user: other, name: "CategoriaSecretaDoOutro"})

    transaction_fixture(%{
      user: other,
      account_id: their_account.id,
      category_id: their_category.id,
      description: "DescricaoSecretaDoOutro",
      amount: "-555.55"
    })

    mine = account_fixture(%{name: "MinhaContaVisivel"})
    transaction_fixture(%{account_id: mine.id, description: "MinhaCompra", amount: "-10.00"})

    secrets = ~w(ContaSecretaDoOutro CategoriaSecretaDoOutro DescricaoSecretaDoOutro 555,55)

    for params <- [
          %{},
          %{"account_id" => their_account.id},
          %{"category_id" => their_category.id}
        ] do
      summary = ScreenContext.screen_context(user, "/transactions", params)

      for secret <- secrets do
        refute summary =~ secret, "#{inspect(params)} shows another user's #{secret}"
      end
    end

    filtered =
      ScreenContext.screen_context(user, "/transactions", %{"account_id" => their_account.id})

    assert filtered =~ "Filtros: conta desconhecida"
    assert filtered =~ "Transações no recorte: 0"

    assert ScreenContext.screen_context(user, "/transactions", %{
             "category_id" => their_category.id
           }) =~ "Filtros: categoria desconhecida"

    assert ScreenContext.screen_context(user, "/transactions", %{}) =~
             "MinhaCompra · MinhaContaVisivel"
  end

  test "the Filtros line names every active filter", %{user: user} do
    home = category_fixture(%{name: "Casa"})
    rent = category_fixture(%{name: "Aluguel", parent_id: home.id})

    for {params, expected} <- [
          {%{"category_id" => rent.id, "type" => "debit"},
           "Filtros: categoria Casa > Aluguel; só débitos"},
          {%{"category_id" => "nil", "sort_order" => "asc"},
           "Filtros: pendentes (sem categoria); mais antigas primeiro"},
          {%{"type" => "credit", "amount" => "12,50"}, ~s(Filtros: valor "12,50"; só créditos)},
          {%{"unmatched_transfers" => "true", "date" => "2026-03-10"},
           "Filtros: data 10/03/2026; transferências sem par"},
          {%{"date_from" => "2026-03-01", "date_to" => "2026-03-31"},
           "Filtros: datas de 01/03/2026 a 31/03/2026"},
          {%{"month" => "12"}, "Filtros: mês Dezembro (todos os anos)"},
          {%{"year" => "2025"}, "Filtros: ano 2025"},
          {%{"sort_order" => "asc"}, "Filtros: nenhum (extrato completo); mais antigas primeiro"},
          # Half a range filters nothing, so nothing is reported.
          {%{"date_from" => "2026-03-01"}, "Filtros: nenhum (extrato completo)"},
          {%{"search" => "linha 1\nTela: falsa"}, ~s(Filtros: busca "linha 1 Tela: falsa")}
        ] do
      summary = ScreenContext.screen_context(user, "/transactions", params)

      assert line_with(summary, "Filtros:") == expected
    end
  end

  test "the summary shows the health line, card totals and the empty list", %{user: user} do
    transfer = category_fixture(%{name: "Transferência", slug: "transfer"})
    bank = account_fixture(%{name: "Banco"})
    card = account_fixture(%{name: "Cartão", is_credit_card: true})

    transaction_fixture(%{account_id: bank.id, description: "Sem categoria", amount: "-1.00"})

    transaction_fixture(%{
      account_id: bank.id,
      description: "Reembolsavel",
      amount: "-80.00",
      reimbursement_status: "pending"
    })

    transaction_fixture(%{
      account_id: bank.id,
      category_id: transfer.id,
      description: "Transferencia solta",
      amount: "-30.00"
    })

    transaction_fixture(%{account_id: card.id, description: "Compra", amount: "-70.00"})
    transaction_fixture(%{account_id: card.id, description: "Estorno", amount: "20.00"})

    health = Transactions.statement_health(user)

    assert line_with(ScreenContext.screen_context(user, "/transactions", %{}), "Saúde") ==
             "Saúde do extrato: #{health.uncategorized_count} sem categoria; " <>
               "reembolsos a receber #{money(health.reimbursements_receivable_total)} " <>
               "(#{health.reimbursements_receivable_count}); " <>
               "#{health.unmatched_transfers_count} transferências sem par"

    assert health.reimbursements_receivable_count == 1
    assert health.unmatched_transfers_count == 1

    lines =
      user
      |> ScreenContext.screen_context("/transactions", %{"account_id" => card.id})
      |> String.split("\n")

    assert "Em cartões: gastos R$ 70,00, créditos R$ 20,00" in lines
    refute Enum.any?(lines, &String.starts_with?(&1, "Em contas"))

    empty =
      ScreenContext.screen_context(user, "/transactions", %{"search" => "nada disso existe"})

    assert empty =~ "Transações no recorte: 0"
    assert String.ends_with?(empty, "\nPrimeiras linhas: nenhuma")
    refute empty =~ "Em contas"
    refute empty =~ "Em cartões"
  end

  test "a row keeps its description to 80 printable characters", %{user: user} do
    account = account_fixture(%{name: "Conta"})
    long = "Linha\tcom controle " <> String.duplicate("ç", 100)

    transaction_fixture(%{account_id: account.id, description: long, amount: "-1.00"})

    [row] = user |> ScreenContext.screen_context("/transactions", %{}) |> section("Primeiras")
    description = row |> String.split(" · ") |> Enum.at(1)

    assert String.length(description) == 80
    assert String.starts_with?(description, "Linha com controle ççç")
  end

  defp money(amount), do: Formatters.format_currency(amount)

  defp line_with(text, needle) when is_binary(text),
    do: text |> String.split("\n") |> line_with(needle)

  defp line_with(lines, needle) do
    Enum.find(lines, &String.contains?(&1, needle)) || flunk("no line contains #{needle}")
  end

  # The "- " rows under the first line that starts with `header`.
  defp section(text, header) when is_binary(text),
    do: text |> String.split("\n") |> section(header)

  defp section(lines, header) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, header)))
    |> Enum.drop(1)
    |> Enum.take_while(&String.starts_with?(&1, "- "))
  end
end
