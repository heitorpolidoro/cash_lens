defmodule Mix.Tasks.CashLens.LinkMercadoLivreTest do
  use CashLens.DataCase, async: false

  import ExUnit.CaptureIO

  alias CashLens.AccountsFixtures
  alias CashLens.Repo
  alias CashLens.Transactions.Transaction
  alias CashLens.TransactionsFixtures
  alias CashLens.Users.User
  alias Mix.Tasks.CashLens.LinkMercadoLivre

  setup %{current_user_id: user_id} do
    user = Repo.get!(User, user_id)

    ledger_account =
      AccountsFixtures.account_fixture(%{
        user: user,
        name: "Mercado Livre",
        bank: "Mercado Livre",
        is_order_ledger: true,
        is_credit_card: false,
        balance: Decimal.new("0")
      })

    card_account =
      AccountsFixtures.account_fixture(%{
        user: user,
        name: "Cartão XP",
        bank: "XP",
        is_credit_card: true,
        is_order_ledger: false
      })

    %{user: user, ledger_account: ledger_account, card_account: card_account}
  end

  test "runs auto_link and prints the summary line", %{
    user: user,
    ledger_account: ledger_account,
    card_account: card_account
  } do
    # 1 matching pair
    order1 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: ledger_account.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML 1",
        source: "file"
      })

    line1 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-50.00"),
        date: ~D[2026-03-12],
        description: "MERCADOLIVRE COMPRA"
      })

    # 1 ambiguous order (matches two lines)
    _order2 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: ledger_account.id,
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML 2",
        source: "file"
      })

    _line2a =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-09],
        description: "Mercado Pago Line A"
      })

    _line2b =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: card_account.id,
        amount: Decimal.new("-80.00"),
        date: ~D[2026-03-11],
        description: "Mercado Pago Line B"
      })

    # 1 unmatched order
    _order3 =
      TransactionsFixtures.transaction_fixture(%{
        user: user,
        account_id: ledger_account.id,
        amount: Decimal.new("-30.00"),
        date: ~D[2026-03-10],
        description: "Pedido ML 3",
        source: "file"
      })

    output =
      capture_io(fn ->
        LinkMercadoLivre.run(["--user", user.email])
      end)

    assert output =~ "Linked: 1, skipped: 2 (ambiguous: 1, unmatched: 1)"
    assert Repo.get!(Transaction, order1.id).parent_transaction_id == line1.id
  end

  test "prints usage and exits with status 2 on unexpected argument", %{user: user} do
    err =
      capture_io(:stderr, fn ->
        assert catch_exit(LinkMercadoLivre.run(["--user", user.email, "unexpected_arg"])) ==
                 {:shutdown, 2}
      end)

    assert err =~ "Uso: mix cash_lens.link_mercado_livre [--user <email>]"
  end
end
