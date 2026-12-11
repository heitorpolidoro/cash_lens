defmodule CashLensWeb.ReactivateAccountModalTest do
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures
  import CashLens.TransactionsFixtures

  alias CashLens.Accounting
  alias CashLens.Accounts

  describe "TransactionLive.Index (TC-1, TC-4, TC-5, TC-6)" do
    test "creating a manual transaction on a closed account opens #reactivate-account-modal and confirming reactivates it",
         %{conn: conn, user: user} do
      closed =
        account_fixture(%{
          name: "BB RF Simples",
          bank: "Banco do Brasil",
          is_closed: true,
          balance: "0"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions/new")

      view
      |> form("#transaction-form",
        transaction: %{
          amount: "150,00",
          date: "2025-01-15",
          description: "Resgate tardio",
          account_id: closed.id
        }
      )
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      html = render(view)
      assert html =~ "BB RF Simples"
      assert html =~ "Banco do Brasil"
      assert html =~ "150,00"

      # Confirming reactivates the account and rebuilds balances through the current month
      view
      |> element("#reactivate-account-modal button[data-modal-default]")
      |> render_click()

      refute has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Conta BB RF Simples reativada e saldos recalculados."
      assert Accounts.get_account!(user, closed.id).is_closed == false

      today = Date.utc_today()
      latest = Accounting.get_latest_balance_for_account(user, closed.id)
      assert {latest.year, latest.month} == {today.year, today.month}
      assert Decimal.equal?(latest.final_balance, Decimal.new("150.00"))
    end

    test "editing a transaction amount on a closed account opens #reactivate-account-modal and dismissing keeps it closed",
         %{conn: conn, user: user} do
      closed = account_fixture(%{name: "Poupança Itaú", is_closed: true, balance: "0"})

      tx1 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "100.00",
          date: ~D[2025-02-10],
          description: "Depósito"
        })

      _tx2 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "-100.00",
          date: ~D[2025-02-11],
          description: "Saque"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions/#{tx1.id}/edit")

      view
      |> form("#transaction-form",
        transaction: %{
          amount: "180,00",
          date: "2025-02-10",
          description: "Depósito ajustado",
          account_id: closed.id
        }
      )
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Poupança Itaú"

      # Dismiss via secondary cancel button
      view
      |> element("#reactivate-account-modal button", "Manter Encerrada")
      |> render_click()

      refute has_element?(view, "#reactivate-account-modal")
      assert Accounts.get_account!(user, closed.id).is_closed == true
    end

    test "editing a transaction to move it out of a closed account opens #reactivate-account-modal and on_cancel keeps it closed",
         %{conn: conn, user: user} do
      closed = account_fixture(%{name: "Conta Encerrada Origem", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Conta Aberta Destino", is_closed: false, balance: "0"})

      _tx1 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "200.00",
          date: ~D[2025-02-01],
          description: "Entrada"
        })

      tx2 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "-200.00",
          date: ~D[2025-02-02],
          description: "Saída"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions/#{tx2.id}/edit")

      view
      |> form("#transaction-form",
        transaction: %{
          amount: "-200,00",
          date: "2025-02-02",
          description: "Saída movida",
          account_id: open.id
        }
      )
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Conta Encerrada Origem"

      # Dismiss via modal close X button (on_cancel)
      view
      |> element("#reactivate-account-modal button[aria-label]")
      |> render_click()

      refute has_element?(view, "#reactivate-account-modal")
      assert Accounts.get_account!(user, closed.id).is_closed == true
    end

    test "deleting a transaction that leaves a closed account with non-zero balance opens #reactivate-account-modal",
         %{conn: conn} do
      closed = account_fixture(%{name: "Carteira Encerrada", is_closed: true, balance: "0"})

      _tx1 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "90.00",
          date: ~D[2025-03-01],
          description: "Entrada"
        })

      tx2 =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "-90.00",
          date: ~D[2025-03-02],
          description: "Saída para zerar"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions")

      render_click(view, "delete", %{"id" => tx2.id})

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Carteira Encerrada"
    end

    test "does not render #reactivate-account-modal for open accounts or closed accounts left at zero",
         %{conn: conn} do
      open = account_fixture(%{name: "Conta Corrente", is_closed: false, balance: "0"})
      closed = account_fixture(%{name: "Carteira Antiga", is_closed: true, balance: "0"})

      tx_to_zero =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "50.00",
          date: ~D[2025-03-05],
          description: "Lançamento único"
        })

      # 1. Create on open account -> no modal
      {:ok, view, _html} = live(conn, ~p"/transactions/new")

      view
      |> form("#transaction-form",
        transaction: %{
          amount: "120,00",
          date: "2025-03-10",
          description: "Salário",
          account_id: open.id
        }
      )
      |> render_submit()

      refute has_element?(view, "#reactivate-account-modal")

      # 2. Delete on closed account leaving balance == 0 -> no modal
      render_click(view, "delete", %{"id" => tx_to_zero.id})
      refute has_element?(view, "#reactivate-account-modal")
    end
  end

  describe "TransferLive.Index and TransferLinkComponent (TC-2)" do
    setup do
      transfer_cat = category_fixture(%{name: "Transferência", slug: "transfer"})
      {:ok, transfer_cat: transfer_cat}
    end

    test "confirm_pair in TransferLive opens #reactivate-account-modal for affected closed account",
         %{conn: conn, transfer_cat: transfer_cat} do
      closed = account_fixture(%{name: "Conta Fechada Origem", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Conta Aberta", is_closed: false, balance: "0"})

      tx_out =
        transaction_fixture(%{
          account_id: closed.id,
          category_id: transfer_cat.id,
          amount: "-200.00",
          date: ~D[2025-04-10],
          description: "Pix saída"
        })

      tx_in =
        transaction_fixture(%{
          account_id: open.id,
          category_id: transfer_cat.id,
          amount: "200.00",
          date: ~D[2025-04-10],
          description: "Pix entrada"
        })

      {:ok, view, _html} = live(conn, ~p"/transfers")

      render_click(view, "confirm_pair", %{"a" => tx_out.id, "b" => tx_in.id})

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Conta Fechada Origem"
    end

    test "confirm_all in TransferLive queues multiple closed accounts and advances through them",
         %{conn: conn, user: user, transfer_cat: transfer_cat} do
      closed_a = account_fixture(%{name: "Alpha Fechada", is_closed: true, balance: "0"})
      closed_b = account_fixture(%{name: "Beta Fechada", is_closed: true, balance: "0"})

      tx_out =
        transaction_fixture(%{
          account_id: closed_a.id,
          category_id: transfer_cat.id,
          amount: "-300.00",
          date: ~D[2025-04-12],
          description: "Transf saída"
        })

      tx_in =
        transaction_fixture(%{
          account_id: closed_b.id,
          category_id: transfer_cat.id,
          amount: "300.00",
          date: ~D[2025-04-12],
          description: "Transf entrada"
        })

      # Auto-matcher may have linked them during fixture creation; unlink so they appear in suggestions.
      if key = CashLens.Transactions.get_transaction!(user, tx_in.id).transfer_key do
        CashLens.Transactions.unlink_transfer_pair(user, key)
      end

      _ = tx_out

      {:ok, view, _html} = live(conn, ~p"/transfers")

      render_click(view, "confirm_all", %{})

      assert has_element?(view, "#reactivate-account-modal")
      html = render(view)
      assert html =~ "Alpha Fechada"
      assert html =~ "1 de 2"

      # Confirm first -> advances to second
      view
      |> element("#reactivate-account-modal button[data-modal-default]")
      |> render_click()

      assert Accounts.get_account!(user, closed_a.id).is_closed == false
      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Beta Fechada"

      # Dismiss second -> closes modal and keeps second closed
      view
      |> element("#reactivate-account-modal button", "Manter Encerrada")
      |> render_click()

      refute has_element?(view, "#reactivate-account-modal")
      assert Accounts.get_account!(user, closed_b.id).is_closed == true
    end

    test "link_candidate in TransferLive opens #reactivate-account-modal", %{
      conn: conn,
      transfer_cat: transfer_cat
    } do
      closed = account_fixture(%{name: "Fechada Candidata", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Aberta Origem", is_closed: false, balance: "0"})

      origin =
        transaction_fixture(%{
          account_id: open.id,
          category_id: transfer_cat.id,
          amount: "-150.00",
          date: ~D[2025-04-01],
          description: "TED enviada"
        })

      candidate =
        transaction_fixture(%{
          account_id: closed.id,
          category_id: transfer_cat.id,
          amount: "150.00",
          date: ~D[2025-04-15],
          description: "TED recebida"
        })

      {:ok, view, _html} = live(conn, ~p"/transfers")

      render_click(view, "open_link_modal", %{"id" => origin.id})
      render_click(view, "link_candidate", %{"id" => candidate.id})

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Fechada Candidata"
    end

    test "create_mirror in TransferLive opens #reactivate-account-modal when closed account ends non-zero",
         %{conn: conn, transfer_cat: transfer_cat} do
      closed = account_fixture(%{name: "Fechada Espelho", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Aberta Espelho", is_closed: false, balance: "0"})

      origin =
        transaction_fixture(%{
          account_id: open.id,
          category_id: transfer_cat.id,
          amount: "-75.00",
          date: ~D[2025-04-20],
          description: "Pix espelho"
        })

      {:ok, view, _html} = live(conn, ~p"/transfers")

      render_click(view, "open_mirror_modal", %{"id" => origin.id})
      render_submit(view, "create_mirror", %{"account_id" => closed.id})

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Fechada Espelho"
    end

    test "TransferLinkComponent link_transfer opens #reactivate-account-modal in TransactionLive",
         %{conn: conn, user: user, transfer_cat: transfer_cat} do
      closed = account_fixture(%{name: "Fechada LinkComp", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Aberta LinkComp", is_closed: false, balance: "0"})

      origin =
        transaction_fixture(%{
          account_id: open.id,
          category_id: transfer_cat.id,
          amount: "-80.00",
          date: ~D[2025-05-01],
          description: "Saída"
        })

      pair =
        transaction_fixture(%{
          account_id: closed.id,
          category_id: transfer_cat.id,
          amount: "80.00",
          date: ~D[2025-05-01],
          description: "Entrada"
        })

      if key = CashLens.Transactions.get_transaction!(user, pair.id).transfer_key do
        CashLens.Transactions.unlink_transfer_pair(user, key)
      end

      {:ok, view, _html} = live(conn, ~p"/transactions")

      render_click(view, "open_transfer_link", %{"id" => origin.id})

      view
      |> element(
        "#transfer-modal button[phx-click='link_transfer'][phx-value-pair-id='#{pair.id}']"
      )
      |> render_click()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Fechada LinkComp"
    end

    test "TransferLinkComponent save_quick_transfer opens #reactivate-account-modal in TransactionLive",
         %{conn: conn, transfer_cat: transfer_cat} do
      closed = account_fixture(%{name: "Fechada QuickTransf", is_closed: true, balance: "0"})
      open = account_fixture(%{name: "Aberta QuickTransf", is_closed: false, balance: "0"})

      origin =
        transaction_fixture(%{
          account_id: open.id,
          category_id: transfer_cat.id,
          amount: "-60.00",
          date: ~D[2025-05-02],
          description: "Saída rápida"
        })

      {:ok, view, _html} = live(conn, ~p"/transactions")

      render_click(view, "open_transfer_link", %{"id" => origin.id})

      view
      |> element("#transfer-modal button[phx-click='open_quick_transfer']")
      |> render_click()

      view
      |> form("#quick-transfer-form", %{
        "account_id" => closed.id,
        "description" => "Entrada rápida",
        "date" => "2025-05-02",
        "amount" => "60.00"
      })
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Fechada QuickTransf"
    end
  end

  describe "BalanceLive.Index (TC-3, TC-6)" do
    setup do
      category_fixture(%{name: "Rendimento", slug: "rendimento"})
      :ok
    end

    test "apply_adjust with :rendimento on a closed account opens #reactivate-account-modal", %{
      conn: conn
    } do
      today = Date.utc_today()
      closed = account_fixture(%{name: "CDB Encerrado", is_closed: true, balance: "0"})

      _tx =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "0.00",
          date: today,
          description: "Marco"
        })

      {:ok, view, _html} = live(conn, ~p"/balances?year=#{today.year}&month=#{today.month}")

      render_click(view, "open_adjust", %{
        "account_id" => closed.id,
        "year" => to_string(today.year),
        "month" => to_string(today.month)
      })

      view
      |> form("#adjust-form",
        adjust: %{real_balance: "42.50", adjust_type: "rendimento"}
      )
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "CDB Encerrado"
    end

    test "apply_adjust with :correcao on a closed account opens #reactivate-account-modal", %{
      conn: conn
    } do
      today = Date.utc_today()
      closed = account_fixture(%{name: "Poupança Correção", is_closed: true, balance: "0"})

      _tx =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "0.00",
          date: today,
          description: "Marco"
        })

      {:ok, view, _html} = live(conn, ~p"/balances?year=#{today.year}&month=#{today.month}")

      render_click(view, "open_adjust", %{
        "account_id" => closed.id,
        "year" => to_string(today.year),
        "month" => to_string(today.month)
      })

      view
      |> form("#adjust-form",
        adjust: %{real_balance: "15.00", adjust_type: "correcao"}
      )
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Poupança Correção"
    end

    test "apply_adjust leaving closed account at zero does not open #reactivate-account-modal", %{
      conn: conn
    } do
      today = Date.utc_today()
      closed = account_fixture(%{name: "Zerada no Ajuste", is_closed: true, balance: "10.00"})

      _tx =
        transaction_fixture(%{
          account_id: closed.id,
          amount: "0.00",
          date: today,
          description: "Marco"
        })

      {:ok, view, _html} = live(conn, ~p"/balances?year=#{today.year}&month=#{today.month}")

      render_click(view, "open_adjust", %{
        "account_id" => closed.id,
        "year" => to_string(today.year),
        "month" => to_string(today.month)
      })

      view
      |> form("#adjust-form",
        adjust: %{real_balance: "0.00", adjust_type: "correcao"}
      )
      |> render_submit()

      refute has_element?(view, "#reactivate-account-modal")
    end
  end

  describe "AccountLive.Index (TC-3, TC-6)" do
    setup do
      category_fixture(%{name: "Rendimento", slug: "rendimento"})
      :ok
    end

    test "update_balance_with_income on a closed account opens #reactivate-account-modal", %{
      conn: conn
    } do
      closed = account_fixture(%{name: "Fundo Encerrado", is_closed: true, balance: "0"})

      {:ok, view, _html} = live(conn, ~p"/accounts")

      render_click(view, "open_update_balance_modal", %{"id" => closed.id})

      render_submit(view, "update_balance_with_income", %{
        "balance" => %{"new_balance" => "55.00"}
      })

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Fundo Encerrado"
    end

    test "editing initial balance on a closed account opens #reactivate-account-modal and stays on /accounts",
         %{conn: conn} do
      closed = account_fixture(%{name: "Conta Edit Inicial", is_closed: true, balance: "0"})

      {:ok, view, _html} = live(conn, ~p"/accounts/#{closed.id}/edit?return_to=transactions")

      view
      |> form("#account-form", account: %{balance: "125.00"})
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Conta Edit Inicial"
    end

    test "editing current_balance on a closed account opens #reactivate-account-modal", %{
      conn: conn
    } do
      closed = account_fixture(%{name: "Conta Edit Atual", is_closed: true, balance: "0"})

      {:ok, view, _html} = live(conn, ~p"/accounts/#{closed.id}/edit")

      view
      |> form("#account-form", account: %{current_balance: "88.00"})
      |> render_submit()

      assert has_element?(view, "#reactivate-account-modal")
      assert render(view) =~ "Conta Edit Atual"
    end

    test "editing only the name of a closed account (without balance change) does not open #reactivate-account-modal",
         %{conn: conn} do
      closed = account_fixture(%{name: "Conta Só Nome", is_closed: true, balance: "50.00"})

      {:ok, view, _html} = live(conn, ~p"/accounts/#{closed.id}/edit")

      view
      |> form("#account-form", account: %{name: "Conta Só Nome Renomeada"})
      |> render_submit()

      refute has_element?(view, "#reactivate-account-modal")
    end
  end
end
