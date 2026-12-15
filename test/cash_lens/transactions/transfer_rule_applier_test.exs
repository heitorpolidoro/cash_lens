defmodule CashLens.Transactions.TransferRuleApplierTest do
  use CashLens.DataCase, async: false

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())

  import CashLens.AccountsFixtures
  import CashLens.CategoriesFixtures

  alias CashLens.Repo
  alias CashLens.Transactions
  alias CashLens.Transactions.Transaction
  alias CashLens.Transactions.TransferRule
  alias CashLens.Transactions.TransferRuleApplier

  defp create_transfer_category do
    category_fixture(%{name: "Transfer", slug: "transfer"})
  end

  defp create_rule(source_id, dest_id, patterns) do
    {:ok, rule} =
      Repo.insert(%TransferRule{
        user_id: CashLens.Repo.current_user_id(),
        description_patterns: patterns,
        source_account_id: source_id,
        destination_account_id: dest_id
      })

    rule
  end

  # Insert a transaction directly (bypassing context hooks like maybe_apply_rule)
  # so we can test apply_rules in isolation.
  defp insert_raw_transaction(attrs) do
    %Transaction{user_id: CashLens.Repo.current_user_id()}
    |> Transaction.changeset(attrs)
    |> Repo.insert!()
  end

  describe "apply_rules/1" do
    test "creates a mirror transaction when a rule matches" do
      transfer_cat = create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])

      assert length(mirrors) == 1
      [mirror] = mirrors
      assert mirror.account_id == destination.id
      assert mirror.description == "Salary Payment"
      assert Decimal.equal?(mirror.amount, Decimal.new("-1000.00"))
      assert mirror.date == ~D[2026-01-15]
      assert mirror.category_id == transfer_cat.id

      # Source transaction should have transfer category and a transfer_key
      updated_tx = Repo.get!(Transaction, tx.id)
      assert updated_tx.category_id == transfer_cat.id
      assert updated_tx.transfer_key != nil

      # Mirror should share the same transfer_key
      updated_mirror = Repo.get!(Transaction, mirror.id)
      assert updated_mirror.transfer_key == updated_tx.transfer_key
    end

    test "does not create a mirror transaction when create_mirror is false" do
      transfer_cat = create_transfer_category()
      source = account_fixture()
      destination = account_fixture()

      {:ok, _rule} =
        Repo.insert(%TransferRule{
          user_id: CashLens.Repo.current_user_id(),
          description_patterns: ["salary payment"],
          source_account_id: source.id,
          destination_account_id: destination.id,
          create_mirror: false
        })

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])

      assert mirrors == []

      # Source transaction should have transfer category but NO transfer_key
      updated_tx = Repo.get!(Transaction, tx.id)
      assert updated_tx.category_id == transfer_cat.id
      assert updated_tx.transfer_key == nil

      # No mirror transaction should exist in destination
      assert Repo.all(from t in Transaction, where: t.account_id == ^destination.id) == []
    end

    test "handles conflict gracefully when mirror already exists" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      # Pre-create the mirror
      existing_mirror =
        insert_raw_transaction(%{
          account_id: destination.id,
          description: "Salary Payment",
          amount: "-1000.00",
          date: ~D[2026-01-15]
        })

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      # Should NOT crash and should return [] because it's not a NEW transaction
      mirrors = TransferRuleApplier.apply_rules(user(), [tx])

      assert mirrors == []

      # Should be linked
      updated_tx = Repo.get!(Transaction, tx.id)
      assert updated_tx.transfer_key != nil

      # Mirror should share the same transfer_key
      updated_mirror = Repo.get!(Transaction, existing_mirror.id)
      assert updated_mirror.transfer_key == updated_tx.transfer_key
    end

    test "matching is case-insensitive" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["SALARY PAYMENT"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "salary payment",
          amount: "500.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])
      assert length(mirrors) == 1
    end

    test "matching supports substring contains" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["OUROCARD FACIL VISA"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Pagto cartão crédito - OUROCARD FACIL VISA",
          amount: "-6114.94",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])
      assert length(mirrors) == 1
    end

    test "does not create mirror when description does not match" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "some other transaction",
          amount: "200.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])
      assert mirrors == []
    end

    test "links source to existing unlinked mirror in destination account" do
      transfer_cat = create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      # Pre-insert the mirror transaction in the destination account without a transfer_key
      existing_mirror =
        insert_raw_transaction(%{
          account_id: destination.id,
          description: "Salary Payment",
          amount: "-1000.00",
          date: ~D[2026-01-15]
        })

      assert is_nil(existing_mirror.transfer_key)

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      # apply_rules should find the existing mirror and link both — no new transaction created
      result = TransferRuleApplier.apply_rules(user(), [tx])
      assert result == []

      updated_tx = Repo.get!(Transaction, tx.id)
      updated_mirror = Repo.get!(Transaction, existing_mirror.id)

      refute is_nil(updated_tx.transfer_key)
      assert updated_tx.transfer_key == updated_mirror.transfer_key
      assert updated_tx.category_id == transfer_cat.id
      assert updated_mirror.category_id == transfer_cat.id
    end

    test "idempotency: does not create mirror if one already exists" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      # First application creates the mirror
      mirrors1 = TransferRuleApplier.apply_rules(user(), [tx])
      assert length(mirrors1) == 1
      [mirror] = mirrors1

      # Second application should be idempotent
      mirrors2 = TransferRuleApplier.apply_rules(user(), [tx])
      assert mirrors2 == []

      # Both source and mirror should still share the same transfer_key
      updated_tx = Repo.get!(Transaction, tx.id)
      updated_mirror = Repo.get!(Transaction, mirror.id)
      assert updated_tx.transfer_key != nil
      assert updated_tx.transfer_key == updated_mirror.transfer_key
    end

    test "returns empty list and logs warning when transfer category does not exist" do
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      assert ExUnit.CaptureLog.capture_log(fn ->
               mirrors = TransferRuleApplier.apply_rules(user(), [tx])
               assert mirrors == []
             end) =~ "TransferRuleApplier: 'transfer' category not found"
    end

    test "handles empty list of transactions" do
      create_transfer_category()
      assert TransferRuleApplier.apply_rules(user(), []) == []
    end

    test "returns [] and logs warning when mirror insert fails" do
      import Mox

      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["salary payment"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Salary Payment",
          amount: "1000.00",
          date: ~D[2026-01-15]
        })

      Application.put_env(:cash_lens, :transfer_rule_repo, CashLens.Transactions.RepoMock)

      expect(CashLens.Transactions.RepoMock, :insert, fn _changeset, _opts ->
        {:error, :simulated_db_failure}
      end)

      try do
        assert ExUnit.CaptureLog.capture_log(fn ->
                 assert TransferRuleApplier.apply_rules(user(), [tx]) == []
               end) =~ "TransferRuleApplier: Failed to insert mirror transaction"
      after
        Application.delete_env(:cash_lens, :transfer_rule_repo)
      end
    end

    test "only matches rules for the transaction's source account" do
      create_transfer_category()
      source_a = account_fixture()
      source_b = account_fixture()
      destination = account_fixture()
      create_rule(source_a.id, destination.id, ["matched description"])

      tx =
        insert_raw_transaction(%{
          account_id: source_b.id,
          description: "matched description",
          amount: "300.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])
      assert mirrors == []
    end

    test "categorizes as Cartão de Crédito and creates no mirror when destination is a credit-card account" do
      cc_category = category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})
      source = account_fixture()
      card = account_fixture(%{is_credit_card: true})
      create_rule(source.id, card.id, ["pagamento fatura"])

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Pagamento Fatura Cartão",
          amount: "-500.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])

      assert mirrors == []
      updated_tx = Repo.get!(Transaction, tx.id)
      assert updated_tx.category_id == cc_category.id
      assert is_nil(updated_tx.transfer_key)
      assert Repo.all(from t in Transaction, where: t.account_id == ^card.id) == []
    end

    test "credit-card branch tries to link an existing orphan batch on the destination card" do
      cc_category = category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})
      source = account_fixture()
      card = account_fixture(%{is_credit_card: true})
      create_rule(source.id, card.id, ["pagamento fatura"])

      statement =
        CashLens.CreditCardsFixtures.statement_fixture(%{
          account: card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: ~D[2026-01-15]
        })

      purchase =
        insert_raw_transaction(%{
          account_id: card.id,
          description: "Uber",
          amount: "-500.00",
          date: ~D[2026-01-10],
          import_batch_id: statement.id
        })

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Pagamento Fatura Cartão",
          amount: "-500.00",
          date: ~D[2026-01-15]
        })

      TransferRuleApplier.apply_rules(user(), [tx])

      updated_tx = Repo.get!(Transaction, tx.id)
      updated_purchase = Repo.get!(Transaction, purchase.id)
      assert updated_tx.category_id == cc_category.id
      assert updated_purchase.parent_transaction_id == updated_tx.id
    end

    test "ignores create_mirror: true for credit-card destinations" do
      category_fixture(%{name: "Cartão de Crédito", slug: "cartao-de-credito"})
      source = account_fixture()
      card = account_fixture(%{is_credit_card: true})

      {:ok, _rule} =
        Repo.insert(%TransferRule{
          user_id: CashLens.Repo.current_user_id(),
          description_patterns: ["pagamento fatura"],
          source_account_id: source.id,
          destination_account_id: card.id,
          create_mirror: true
        })

      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Pagamento Fatura Cartão",
          amount: "-500.00",
          date: ~D[2026-01-15]
        })

      mirrors = TransferRuleApplier.apply_rules(user(), [tx])
      assert mirrors == []
      assert Repo.all(from t in Transaction, where: t.account_id == ^card.id) == []
    end

    test "supports ^, $, ^...$ anchors, whitespace normalization, and literal . and %" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()

      create_rule(source.id, destination.id, [
        "^PAGTO CARTAO CREDITO",
        "OUROCARD VISA$",
        "^TED RESERVA$",
        "TAXA 10% PREF. SP"
      ])

      matching = [
        insert_raw_transaction(%{
          account_id: source.id,
          description: "  pagto   cartao credito - BB",
          amount: "-100.00",
          date: ~D[2026-01-15]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Fatura OUROCARD VISA",
          amount: "-200.00",
          date: ~D[2026-01-16]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "  ted   reserva ",
          amount: "-300.00",
          date: ~D[2026-01-17]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "ENVIO TAXA 10% PREF. SP",
          amount: "-400.00",
          date: ~D[2026-01-18]
        })
      ]

      non_matching = [
        insert_raw_transaction(%{
          account_id: source.id,
          description: "ESTORNO PAGTO CARTAO CREDITO",
          amount: "-101.00",
          date: ~D[2026-01-15]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "OUROCARD VISA ANUIDADE",
          amount: "-201.00",
          date: ~D[2026-01-16]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "TED RESERVA EXTRA",
          amount: "-301.00",
          date: ~D[2026-01-17]
        }),
        insert_raw_transaction(%{
          account_id: source.id,
          description: "ENVIO TAXA 100 PREFX SP",
          amount: "-401.00",
          date: ~D[2026-01-18]
        })
      ]

      mirrors = TransferRuleApplier.apply_rules(user(), matching ++ non_matching)

      assert length(mirrors) == 4

      assert Enum.map(mirrors, & &1.description) |> Enum.sort() ==
               Enum.map(matching, & &1.description) |> Enum.sort()
    end
  end

  describe "maybe_apply_rule/1" do
    test "respects ^/$ anchors and whitespace normalization" do
      create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["^PIX RESERVA$"])

      non_match =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "PIX RESERVA EXTRA",
          amount: "-150.00",
          date: ~D[2026-02-10]
        })

      assert TransferRuleApplier.maybe_apply_rule(user(), non_match) == []

      match =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "  pix   reserva ",
          amount: "-150.00",
          date: ~D[2026-02-11]
        })

      assert [%Transaction{account_id: dest_id}] =
               TransferRuleApplier.maybe_apply_rule(user(), match)

      assert dest_id == destination.id
    end

    test "creates a mirror transaction when a rule matches" do
      transfer_cat = create_transfer_category()
      source = account_fixture()
      destination = account_fixture()
      create_rule(source.id, destination.id, ["bill payment"])

      # Insert the transaction bypassing context to control when maybe_apply_rule is called
      tx =
        insert_raw_transaction(%{
          account_id: source.id,
          description: "Bill Payment",
          amount: "250.00",
          date: ~D[2026-02-10]
        })

      mirrors = TransferRuleApplier.maybe_apply_rule(user(), tx)

      assert length(mirrors) == 1
      [mirror] = mirrors
      assert mirror.account_id == destination.id
      assert mirror.category_id == transfer_cat.id

      # Both source and mirror should share the same non-nil transfer_key
      updated_tx = Repo.get!(Transaction, tx.id)
      updated_mirror = Repo.get!(Transaction, mirror.id)
      assert updated_tx.transfer_key != nil
      assert updated_tx.transfer_key == updated_mirror.transfer_key
    end

    test "returns empty list when no rule matches" do
      create_transfer_category()
      source = account_fixture()

      {:ok, tx} =
        Transactions.create_transaction(user(), %{
          account_id: source.id,
          description: "Unmatched description",
          amount: "100.00",
          date: ~D[2026-02-10]
        })

      assert TransferRuleApplier.maybe_apply_rule(user(), tx) == []
    end
  end
end
