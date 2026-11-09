defmodule CashLens.CreditCardsTest do
  use CashLens.DataCase, async: true

  defp user, do: CashLens.Repo.get!(CashLens.Users.User, CashLens.Repo.current_user_id())
  alias CashLens.CreditCards
  alias CashLens.CreditCards.Statement
  import Ecto.Query
  import CashLens.CreditCardsFixtures

  test "create_statement and get_statement!" do
    s = statement_fixture()
    assert CreditCards.get_statement!(user(), s.id).id == s.id
  end

  test "get_statement_by_account_and_competencia/2 tolerates duplicate rows for the same account+competencia, returning the most recent" do
    account = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    competencia = ~D[2026-06-01]

    {:ok, older} =
      CreditCards.create_statement(user(), %{
        account_id: account.id,
        competencia: competencia,
        due_date: ~D[2026-06-15],
        total_a_pagar: Decimal.new("100.00"),
        source_file: "fatura1.pdf"
      })

    # Force a distinct, later inserted_at so ordering is deterministic
    older
    |> Ecto.Changeset.change(inserted_at: DateTime.add(older.inserted_at, -60, :second))
    |> CashLens.Repo.update!()

    {:ok, newer} =
      CreditCards.create_statement(user(), %{
        account_id: account.id,
        competencia: competencia,
        due_date: ~D[2026-06-15],
        total_a_pagar: Decimal.new("200.00"),
        source_file: "fatura2.pdf"
      })

    result = CreditCards.get_statement_by_account_and_competencia(user(), account.id, competencia)

    assert result.id == newer.id
  end

  test "create_statement/2 updates the cycle's existing statement instead of inserting another" do
    account = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})

    {:ok, first} =
      CreditCards.create_statement(user(), %{
        account_id: account.id,
        competencia: ~D[2026-09-01],
        due_date: ~D[2026-09-15],
        total_a_pagar: Decimal.new("100.00"),
        source_file: "fatura.pdf"
      })

    {:ok, second} =
      CreditCards.create_statement(user(), %{
        account_id: account.id,
        competencia: ~D[2026-09-01],
        due_date: ~D[2026-09-15],
        total_a_pagar: Decimal.new("150.00"),
        source_file: "fatura-corrigida.pdf"
      })

    assert second.id == first.id
    assert Decimal.equal?(CreditCards.get_statement!(user(), first.id).total_a_pagar, "150.00")
    assert CashLens.Repo.aggregate(Statement, :count) == 1
  end

  describe "create_manual_statement/3 on a cycle that already has a statement" do
    alias CashLens.Transactions.Transaction

    setup do
      %{account: CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})}
    end

    defp existing_statement(account, attrs) do
      {:ok, statement} =
        CreditCards.create_statement(
          user(),
          Map.merge(
            %{
              account_id: account.id,
              due_date: ~D[2026-09-15],
              total_a_pagar: Decimal.new("100.00"),
              source_file: "fatura.pdf"
            },
            attrs
          )
        )

      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: account.id,
        import_batch_id: statement.id,
        date: ~D[2026-09-02],
        description: "COMPRA IMPORTADA",
        amount: "-100.00"
      })

      CashLens.Repo.get!(Statement, statement.id)
    end

    defp manual_line,
      do: [%{date: ~D[2026-09-03], description: "COMPRA DIGITADA", amount: Decimal.new("-5.00")}]

    defp assert_untouched(existing, tx_count) do
      reloaded = CashLens.Repo.get!(Statement, existing.id)
      assert reloaded.total_a_pagar == existing.total_a_pagar
      assert reloaded.due_date == existing.due_date
      assert reloaded.source_file == existing.source_file
      assert reloaded.updated_at == existing.updated_at
      assert CashLens.Repo.aggregate(Statement, :count) == 1
      assert CashLens.Repo.aggregate(Transaction, :count) == tx_count
    end

    test "refuses by competência and writes nothing", %{account: account} do
      existing = existing_statement(account, %{competencia: ~D[2026-09-01]})
      tx_count = CashLens.Repo.aggregate(Transaction, :count)
      existing_id = existing.id

      assert {:error, {:already_exists, %Statement{id: ^existing_id}}} =
               CreditCards.create_manual_statement(
                 user(),
                 %{
                   account_id: account.id,
                   competencia: ~D[2026-09-01],
                   due_date: ~D[2026-09-20],
                   total_a_pagar: nil
                 },
                 manual_line()
               )

      assert_untouched(existing, tx_count)
    end

    test "refuses by due date when neither has a competência", %{account: account} do
      existing = existing_statement(account, %{competencia: nil})
      tx_count = CashLens.Repo.aggregate(Transaction, :count)
      existing_id = existing.id

      assert {:error, {:already_exists, %Statement{id: ^existing_id}}} =
               CreditCards.create_manual_statement(
                 user(),
                 %{
                   account_id: account.id,
                   competencia: nil,
                   due_date: ~D[2026-09-15],
                   total_a_pagar: Decimal.new("1.00")
                 },
                 manual_line()
               )

      assert_untouched(existing, tx_count)
    end

    test "an absorbed statement still counts as existing", %{account: account} do
      existing = existing_statement(account, %{competencia: ~D[2026-09-01]})

      target =
        statement_fixture(%{
          account: account,
          competencia: ~D[2026-10-01],
          due_date: ~D[2026-10-15]
        })

      existing
      |> Ecto.Changeset.change(absorbed_by_statement_id: target.id)
      |> CashLens.Repo.update!()

      assert {:error, {:already_exists, %Statement{}}} =
               CreditCards.create_manual_statement(user(), %{
                 account_id: account.id,
                 competencia: ~D[2026-09-01],
                 due_date: ~D[2026-09-15],
                 total_a_pagar: nil
               })
    end

    test "a new cycle is inserted as manual with its lines", %{account: account} do
      existing = existing_statement(account, %{competencia: ~D[2026-09-01]})

      assert {:ok, %Statement{} = created} =
               CreditCards.create_manual_statement(
                 user(),
                 %{
                   account_id: account.id,
                   competencia: ~D[2026-10-01],
                   due_date: ~D[2026-10-15],
                   total_a_pagar: Decimal.new("5.00")
                 },
                 manual_line()
               )

      assert created.id != existing.id
      assert created.source_file == "manual"

      assert [%Transaction{description: "COMPRA DIGITADA"}] =
               CashLens.Repo.all(from(t in Transaction, where: t.import_batch_id == ^created.id))
    end
  end

  test "statement_status is :open without a payment" do
    s = statement_fixture(%{payment_transaction_id: nil})
    assert CreditCards.statement_status(s, Decimal.new("100.00")) == :open
  end

  describe "statement_status pending/absorbed" do
    test ":absorbed when absorbed_by is set (highest priority)" do
      s = %CashLens.CreditCards.Statement{
        absorbed_by_statement_id: Ecto.UUID.generate(),
        due_date: nil
      }

      assert CashLens.CreditCards.statement_status(s, Decimal.new("0")) == :absorbed
    end

    test ":pending when no Vencimento, no payment, not absorbed" do
      s = %CashLens.CreditCards.Statement{
        due_date: nil,
        payment_transaction_id: nil,
        absorbed_by_statement_id: nil
      }

      assert CashLens.CreditCards.statement_status(s, Decimal.new("0")) == :pending
    end

    test ":open still applies to an unpaid boleto (has Vencimento)" do
      s = %CashLens.CreditCards.Statement{
        due_date: ~D[2026-03-10],
        payment_transaction_id: nil,
        absorbed_by_statement_id: nil
      }

      assert CashLens.CreditCards.statement_status(s, Decimal.new("0")) == :open
    end
  end

  describe "competencia_from/2" do
    test "keeps the parsed due-date competência when present" do
      txns = [%{date: ~D[2026-05-20]}]
      assert CreditCards.competencia_from(~D[2026-06-01], txns) == ~D[2026-06-01]
    end

    test "falls back to the latest transaction's month when competência is nil" do
      txns = [%{date: ~D[2026-05-03]}, %{date: ~D[2026-05-28]}, %{date: ~D[2026-04-11]}]
      assert CreditCards.competencia_from(nil, txns) == ~D[2026-05-01]
    end

    test "is nil when there is no competência and no dated transaction" do
      assert CreditCards.competencia_from(nil, []) == nil
    end
  end

  describe "competencia_for/3" do
    @cycle %{closing_day: 3, due_day: 10}

    test "boleto uses the parsed competência (due month)" do
      meta = %{due_date: ~D[2026-03-10], total_a_pagar: nil, competencia: ~D[2026-03-01]}
      assert CashLens.CreditCards.competencia_for(@cycle, meta, []) == ~D[2026-03-01]
    end

    test "non-boleto with cycle: latest tx 27/01, closing 3, due 10 -> Fev/26" do
      meta = %{due_date: nil, total_a_pagar: nil, competencia: nil}
      txns = [%{date: ~D[2026-01-12]}, %{date: ~D[2026-01-27]}]
      assert CashLens.CreditCards.competencia_for(@cycle, meta, txns) == ~D[2026-02-01]
    end

    test "non-boleto, tx before closing_day stays in the same closing month" do
      meta = %{due_date: nil, competencia: nil}

      # closing 25, due 10 (due <= closing -> due next month). tx 20/06 -> closing 25/06 -> due 10/07
      cycle = %{closing_day: 25, due_day: 10}

      assert CashLens.CreditCards.competencia_for(cycle, meta, [%{date: ~D[2026-06-20]}]) ==
               ~D[2026-07-01]
    end

    test "non-boleto without cycle falls back to transaction month" do
      meta = %{due_date: nil, competencia: nil}
      cycle = %{closing_day: nil, due_day: nil}

      assert CashLens.CreditCards.competencia_for(cycle, meta, [%{date: ~D[2026-01-27]}]) ==
               ~D[2026-01-01]
    end

    test "non-boleto with cycle but no transactions -> nil" do
      assert CashLens.CreditCards.competencia_for(@cycle, %{due_date: nil, competencia: nil}, []) ==
               nil
    end
  end

  test "list_statements returns rows with line totals and status" do
    account = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    s = statement_fixture(%{account: account, total_a_pagar: Decimal.new("30.00")})

    CashLens.TransactionsFixtures.transaction_fixture(%{
      account_id: account.id,
      amount: Decimal.new("10.00"),
      import_batch_id: s.id
    })

    CashLens.TransactionsFixtures.transaction_fixture(%{
      account_id: account.id,
      amount: Decimal.new("20.00"),
      import_batch_id: s.id
    })

    [row] = CashLens.CreditCards.list_statements(user())
    assert row.statement.id == s.id
    assert Decimal.equal?(row.line_total, Decimal.new("30.00"))
    assert row.line_count == 2
    assert row.status == :open
    assert row.absorbed_into == nil
  end

  test "list_statements orders by competência descending (nulls last)" do
    account = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    older = statement_fixture(%{account: account, competencia: ~D[2026-01-01]})
    newer = statement_fixture(%{account: account, competencia: ~D[2026-03-01]})
    no_comp = statement_fixture(%{account: account, competencia: nil, due_date: nil})

    ids = CashLens.CreditCards.list_statements(user()) |> Enum.map(& &1.statement.id)
    assert ids == [newer.id, older.id, no_comp.id]
  end

  test "get_statement_detail returns transactions and payment" do
    account = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    s = statement_fixture(%{account: account})

    CashLens.TransactionsFixtures.transaction_fixture(%{
      account_id: account.id,
      amount: Decimal.new("5.00"),
      import_batch_id: s.id
    })

    detail = CashLens.CreditCards.get_statement_detail(user(), s.id)
    assert length(detail.transactions) == 1
    assert detail.payment == nil
  end

  test "link_payment sets statement payment and children parents" do
    card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    bank = CashLens.AccountsFixtures.account_fixture(%{})
    s = statement_fixture(%{account: card, total_a_pagar: Decimal.new("30.00")})

    child =
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: card.id,
        amount: Decimal.new("30.00"),
        import_batch_id: s.id
      })

    payment =
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: bank.id,
        amount: Decimal.new("30.00")
      })

    {:ok, s2} = CashLens.CreditCards.link_payment(user(), s, payment.id)
    assert s2.payment_transaction_id == payment.id

    assert CashLens.Repo.get!(CashLens.Transactions.Transaction, child.id).parent_transaction_id ==
             payment.id

    {:ok, s3} = CashLens.CreditCards.unlink_payment(user(), s2)
    assert s3.payment_transaction_id == nil

    assert CashLens.Repo.get!(CashLens.Transactions.Transaction, child.id).parent_transaction_id ==
             nil
  end

  test "link_payment also parents transactions of absorbed statements" do
    card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    bank = CashLens.AccountsFixtures.account_fixture(%{})

    boleto =
      statement_fixture(%{account: card, total_a_pagar: Decimal.new("56.53")})

    # Create absorbed statement with unique source_file to avoid collisions
    absorbed =
      statement_fixture(%{
        account: card,
        due_date: nil,
        total_a_pagar: Decimal.new("3.40"),
        absorbed_by_statement_id: boleto.id,
        source_file: "absorbed-#{Ecto.UUID.generate()}.pdf"
      })

    boleto_tx =
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: card.id,
        import_batch_id: boleto.id,
        amount: "50.00",
        date: ~D[2026-02-20],
        description: "boleto tx"
      })

    absorbed_tx =
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: card.id,
        import_batch_id: absorbed.id,
        amount: "60.00",
        date: ~D[2026-02-21],
        description: "absorbed tx"
      })

    payment = CashLens.TransactionsFixtures.transaction_fixture(%{account_id: bank.id})

    {:ok, _} = CashLens.CreditCards.link_payment(user(), boleto, payment.id)

    reload = fn id ->
      CashLens.Repo.get!(CashLens.Transactions.Transaction, id).parent_transaction_id
    end

    assert reload.(boleto_tx.id) == payment.id
    assert reload.(absorbed_tx.id) == payment.id

    {:ok, _} = CashLens.CreditCards.unlink_payment(user(), boleto)
    assert reload.(boleto_tx.id) == nil
    assert reload.(absorbed_tx.id) == nil
  end

  test "suggest_payment does not offer a payment already reconciled elsewhere" do
    # This test used to assert the opposite: that the top-ranked candidate was
    # returned even when it was already some statement's payment. That is the
    # defect that put an 11.938,58 Ourocard payment under "Pagamento Detectado"
    # on a 1.357,95 Mercado Pago bill.
    card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    bank = CashLens.AccountsFixtures.account_fixture(%{})

    {:ok, category} =
      CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
        name: "Cartão de Crédito",
        slug: "cartao-de-credito"
      })

    today = Date.utc_today()
    s = statement_fixture(%{account: card, total_a_pagar: Decimal.new("100.00"), due_date: today})

    paid =
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: bank.id,
        amount: Decimal.new("-100.00"),
        category_id: category.id,
        date: today,
        parent_transaction_id: nil
      })

    # The auto-matcher claims it on sight, which is the correct outcome.
    assert CashLens.Repo.get!(Statement, s.id).payment_transaction_id == paid.id

    other =
      statement_fixture(%{
        account: CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true}),
        total_a_pagar: Decimal.new("100.00"),
        due_date: today
      })

    assert CashLens.CreditCards.suggest_payment(user(), other) == nil
  end

  test "suggest_payment returns nil when no category exists" do
    card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
    s = statement_fixture(%{account: card})

    assert CashLens.CreditCards.suggest_payment(user(), s) == nil
  end

  describe "payment matching with real-world signs" do
    # A card payment leaves the current account, so its stored amount is
    # NEGATIVE while `total_a_pagar` is positive. Comparing the two unsigned
    # made `|amount - total|` equal `|amount| + total`, which ranks by the
    # SMALLEST payment rather than the closest one.
    #
    # Note that `CashLens.CreditCards.Matcher` auto-links an exact-amount
    # payment inside its own 15-day window the moment either side is created,
    # so a test that wants an exact payment to stay *unlinked* has to avoid
    # that path -- hence the near-miss amounts below.
    setup do
      card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})
      bank = CashLens.AccountsFixtures.account_fixture(%{})

      {:ok, category} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Cartão de Crédito",
          slug: "cartao-de-credito"
        })

      %{card: card, bank: bank, category: category, today: Date.utc_today()}
    end

    # The description varies because two otherwise-identical rows are rejected
    # as duplicates at insert, so an "ambiguous" pair cannot be built without it.
    defp payment(bank, category, amount, date, description \\ nil) do
      CashLens.TransactionsFixtures.transaction_fixture(%{
        account_id: bank.id,
        amount: Decimal.new(amount),
        category_id: category.id,
        date: date,
        description: description || "Pagto cartao #{System.unique_integer([:positive])}",
        parent_transaction_id: nil
      })
    end

    test "ranks by magnitude, so the nearest payment wins over a smaller one", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("11938.58"),
          due_date: ctx.today
        })

      _small = payment(ctx.bank, ctx.category, "-100.00", ctx.today)
      near = payment(ctx.bank, ctx.category, "-11900.00", ctx.today)

      assert [first | _] = CashLens.CreditCards.payment_candidates(user(), statement)

      # Under the old unsigned comparison the -100,00 payment won, because
      # |amount| + total is monotonic in |amount|.
      assert first.id == near.id
    end

    test "a payment reconciled to another statement is not offered here", ctx do
      other_card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})

      other =
        statement_fixture(%{
          account: other_card,
          total_a_pagar: Decimal.new("11938.58"),
          due_date: ctx.today
        })

      # Auto-linked to `other` on creation; this is the real-world shape of the
      # defect -- the Ourocard payment being offered to the Mercado Pago bill.
      taken = payment(ctx.bank, ctx.category, "-11938.58", ctx.today)
      assert CashLens.Repo.get!(Statement, other.id).payment_transaction_id == taken.id

      mine =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      ids =
        mine |> then(&CashLens.CreditCards.payment_candidates(user(), &1)) |> Enum.map(& &1.id)

      refute taken.id in ids
      assert CashLens.CreditCards.suggest_payment(user(), mine) == nil
    end

    test "no suggestion when the amount does not match the total", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      payment(ctx.bank, ctx.category, "-11938.58", ctx.today)

      # Still listed for manual linking -- just not announced as detected.
      assert length(CashLens.CreditCards.payment_candidates(user(), statement)) == 1
      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "suggests one of two identical payments the auto-matcher refused as ambiguous", ctx do
      a = payment(ctx.bank, ctx.category, "-500.00", ctx.today, "Pagto cartao A")
      b = payment(ctx.bank, ctx.category, "-500.00", ctx.today, "Pagto cartao B")

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: ctx.today
        })

      # Both payments must exist BEFORE the statement: created afterwards, the
      # first one auto-links on its own and there is never any ambiguity.
      assert CashLens.Repo.get!(Statement, statement.id).payment_transaction_id == nil

      suggestion = CashLens.CreditCards.suggest_payment(user(), statement)
      assert suggestion.id in [a.id, b.id]
    end

    test "a late payment above the total is suggested after the due date", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      # Fine and interest push a late payment ABOVE the bill.
      late = payment(ctx.bank, ctx.category, "-1047.30", Date.add(ctx.today, 5))

      assert CashLens.CreditCards.suggest_payment(user(), statement).id == late.id
    end

    test "the same amount BEFORE the due date is not a late payment", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      payment(ctx.bank, ctx.category, "-1047.30", Date.add(ctx.today, -5))

      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "a payment BELOW the total is never suggested, late or not", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      # A partial payment is not a settlement.
      payment(ctx.bank, ctx.category, "-900.00", Date.add(ctx.today, 5))

      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "a late payment more than 20% over the total is not suggested", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      at_ceiling = payment(ctx.bank, ctx.category, "-1200.00", Date.add(ctx.today, 5))
      assert CashLens.CreditCards.suggest_payment(user(), statement).id == at_ceiling.id

      {:ok, _} =
        CashLens.Transactions.delete_transaction(
          user(),
          CashLens.Transactions.get_transaction!(user(), at_ceiling.id)
        )

      payment(ctx.bank, ctx.category, "-1200.01", Date.add(ctx.today, 5))
      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "a late payment beyond 30 days is not suggested", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      payment(ctx.bank, ctx.category, "-1050.00", Date.add(ctx.today, 31))

      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "an exact match wins over a late one even when the late one is nearer in date", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1000.00"),
          due_date: ctx.today
        })

      _late = payment(ctx.bank, ctx.category, "-1050.00", Date.add(ctx.today, 1))
      exact = payment(ctx.bank, ctx.category, "-1000.00", Date.add(ctx.today, 8))

      # The exact payment is auto-linked on sight, which is the strongest
      # possible outcome -- the statement needs no suggestion at all.
      assert CashLens.Repo.get!(Statement, statement.id).payment_transaction_id == exact.id
    end

    test "unlinked_card_payments reads the whole cartao-de-credito subtree", ctx do
      {:ok, child} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Ourocard",
          slug: "cartao-de-credito-ourocard",
          parent_id: ctx.category.id
        })

      # payment_candidates no longer filters by category at all, so the subtree
      # only still matters here.
      in_child = payment(ctx.bank, child, "-800.00", ctx.today, "Pagto Ourocard")

      ids = Enum.map(CashLens.CreditCards.unlinked_card_payments(user()), & &1.id)
      assert in_child.id in ids
    end

    test "a credit sitting on a card account is never a candidate", ctx do
      other_card = CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true})

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: ctx.today
        })

      # The card side of a payment: positive, and on a credit-card account.
      # Money leaving for a bill never comes from another card.
      #
      # The amount deliberately does NOT equal the total: an exact one would be
      # auto-linked on creation and then excluded as "already reconciled",
      # which would make this test pass without the account filter doing
      # anything at all.
      payment(other_card, ctx.category, "499.00", ctx.today)

      assert CashLens.CreditCards.payment_candidates(user(), statement) == []
      assert CashLens.CreditCards.suggest_payment(user(), statement) == nil
    end

    test "a payment with an unrelated category is still a candidate", ctx do
      {:ok, outros} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Outros",
          slug: "outros"
        })

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      # The real case: a Pix paying the bill, filed as "Outros". Filtering by
      # category is what hid it.
      pix =
        payment(ctx.bank, outros, "-1357.95", ctx.today, "Pix - Enviado - MERCADO PAGO")

      ids =
        statement
        |> then(&CashLens.CreditCards.payment_candidates(user(), &1))
        |> Enum.map(& &1.id)

      assert pix.id in ids
    end

    test "a credit is never a candidate, whatever its category", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: ctx.today
        })

      payment(ctx.bank, ctx.category, "499.00", ctx.today)

      assert CashLens.CreditCards.payment_candidates(user(), statement) == []
    end

    test "candidates outside the due-date window are not listed", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: ctx.today
        })

      inside = payment(ctx.bank, ctx.category, "-480.00", Date.add(ctx.today, -45))
      _early = payment(ctx.bank, ctx.category, "-470.00", Date.add(ctx.today, -46))
      _late = payment(ctx.bank, ctx.category, "-460.00", Date.add(ctx.today, 31))

      ids =
        statement
        |> then(&CashLens.CreditCards.payment_candidates(user(), &1))
        |> Enum.map(& &1.id)

      assert ids == [inside.id]
    end

    test "linking files the payment under Cartão de Crédito", ctx do
      {:ok, outros} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Outros",
          slug: "outros"
        })

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      pix = payment(ctx.bank, outros, "-1300.00", ctx.today, "Pix - Enviado")
      assert pix.category_id == outros.id

      {:ok, _} = CashLens.CreditCards.link_payment(user(), statement, pix.id)

      assert CashLens.Transactions.get_transaction!(user(), pix.id).category_id == ctx.category.id
    end

    test "linking leaves a more specific card subcategory alone", ctx do
      {:ok, child} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Ourocard",
          slug: "cartao-de-credito-ourocard",
          parent_id: ctx.category.id
        })

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("900.00"),
          due_date: ctx.today
        })

      already = payment(ctx.bank, child, "-880.00", ctx.today)

      {:ok, _} = CashLens.CreditCards.link_payment(user(), statement, already.id)

      # The operator's own, narrower choice is not overwritten by the parent.
      assert CashLens.Transactions.get_transaction!(user(), already.id).category_id == child.id
    end

    test "an internal transfer is not a candidate", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      # Money moving between the operator's own accounts. The amount is
      # deliberately NOT the statement total: an exact one is auto-linked on
      # creation and then excluded as "already reconciled", which would make
      # this test pass with the transfer guard removed.
      transfer =
        payment(ctx.bank, ctx.category, "-1300.00", ctx.today, "Transferencia interna")

      {:ok, _} =
        CashLens.Transactions.update_transaction(user(), transfer, %{
          transfer_key: Ecto.UUID.generate()
        })

      ids =
        statement
        |> then(&CashLens.CreditCards.payment_candidates(user(), &1))
        |> Enum.map(& &1.id)

      refute transfer.id in ids
    end

    test "unlinked_card_payments lists what no statement claims", ctx do
      {:ok, outros} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Outros",
          slug: "outros"
        })

      loose = payment(ctx.bank, ctx.category, "-321.00", ctx.today, "Pagto solto")
      _other_category = payment(ctx.bank, outros, "-99.00", ctx.today, "Nao e cartao")

      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("777.00"),
          due_date: ctx.today
        })

      claimed = payment(ctx.bank, ctx.category, "-777.00", ctx.today, "Pagto da fatura")
      assert CashLens.Repo.get!(Statement, statement.id).payment_transaction_id == claimed.id

      ids = Enum.map(CashLens.CreditCards.unlinked_card_payments(user()), & &1.id)

      assert loose.id in ids
      refute claimed.id in ids
    end

    test "a credit that is a line of some statement is not unlinked", ctx do
      statement =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("1357.95"),
          due_date: ctx.today
        })

      # "Pagamento da fatura de junho/2026": the receipt for the previous bill,
      # printed as a line of the next one. It belongs to that cycle.
      receipt = payment(ctx.card, ctx.category, "1412.10", ctx.today, "Pagamento da fatura")

      {:ok, _} =
        CashLens.Transactions.update_transaction(user(), receipt, %{import_batch_id: statement.id})

      ids = Enum.map(CashLens.CreditCards.unlinked_card_payments(user()), & &1.id)
      refute receipt.id in ids
    end

    test "a card credit belonging to no statement is still surfaced", ctx do
      stray = payment(ctx.card, ctx.category, "1412.10", ctx.today, "Credito orfao")

      ids = Enum.map(CashLens.CreditCards.unlinked_card_payments(user()), & &1.id)
      assert stray.id in ids
    end

    test "unlinked_card_payments ignores transactions outside the category", ctx do
      {:ok, outros} =
        CashLens.Categories.create_category(CashLens.Tenancy.current_user(), %{
          name: "Outros",
          slug: "outros"
        })

      not_card = payment(ctx.bank, outros, "-50.00", ctx.today, "Mercado")

      ids = Enum.map(CashLens.CreditCards.unlinked_card_payments(user()), & &1.id)

      refute not_card.id in ids
    end

    test "no suggestion without a total or without a due date", ctx do
      payment(ctx.bank, ctx.category, "-500.00", ctx.today)

      no_total = statement_fixture(%{account: ctx.card, total_a_pagar: nil, due_date: ctx.today})

      no_due =
        statement_fixture(%{
          account: ctx.card,
          total_a_pagar: Decimal.new("500.00"),
          due_date: nil
        })

      assert CashLens.CreditCards.suggest_payment(user(), no_total) == nil
      assert CashLens.CreditCards.suggest_payment(user(), no_due) == nil
    end
  end

  describe "closed_without_statement/2" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures

    defp card(attrs) do
      account_fixture(Map.merge(%{is_credit_card: true}, attrs))
    end

    test "reports a cycle whose closing day has passed with no statement" do
      # Closes on the 3rd, due on the 10th: the cycle closing 03/10 is the
      # October competência.
      account = card(%{name: "AMAZON", closing_day: 3, due_day: 10})

      assert [gap] = CreditCards.closed_without_statement(user(), ~D[2026-10-06], 1)
      assert gap.account.id == account.id
      assert gap.competencia == ~D[2026-10-01]
      assert gap.closed_on == ~D[2026-10-03]
    end

    test "says nothing while the cycle is still open" do
      # Closes on the 12th; on the 6th that has not happened yet, so the newest
      # closed cycle is September's.
      account = card(%{name: "CARTAO", closing_day: 12, due_day: 17})

      statement_fixture(%{
        account: account,
        competencia: ~D[2026-09-01],
        due_date: ~D[2026-09-17]
      })

      assert CreditCards.closed_without_statement(user(), ~D[2026-10-06], 1) == []
    end

    test "says nothing once the statement is on record" do
      account = card(%{name: "AMEX", closing_day: 6, due_day: 16})

      statement_fixture(%{
        account: account,
        competencia: ~D[2026-10-01],
        due_date: ~D[2026-10-16]
      })

      assert CreditCards.closed_without_statement(user(), ~D[2026-10-07], 1) == []
    end

    test "does not report a cycle on its closing day itself" do
      # Closes on the 6th: the bill is only available on the 7th, so on the 6th
      # the newest closed cycle is still September's.
      card(%{name: "HOJE", closing_day: 6, due_day: 16})

      assert [gap] = CreditCards.closed_without_statement(user(), ~D[2026-10-06], 1)
      assert gap.competencia == ~D[2026-09-01]
      assert gap.closed_on == ~D[2026-09-06]
    end

    test "reports the cycle the day after its closing day" do
      card(%{name: "ONTEM", closing_day: 6, due_day: 16})

      assert [gap] = CreditCards.closed_without_statement(user(), ~D[2026-10-07], 1)
      assert gap.competencia == ~D[2026-10-01]
      assert gap.closed_on == ~D[2026-10-06]
    end

    test "places the competência in the next month when closing follows the due day" do
      # Closes on the 25th, due on the 5th: the cycle closing 25/09 is due in
      # October, so its competência is October.
      card(%{name: "TARDIO", closing_day: 25, due_day: 5})

      assert [gap] = CreditCards.closed_without_statement(user(), ~D[2026-10-06], 1)
      assert gap.competencia == ~D[2026-10-01]
      assert gap.closed_on == ~D[2026-09-25]
    end

    test "looks back over several cycles, newest first" do
      card(%{name: "ATRASADO", closing_day: 3, due_day: 10})

      gaps = CreditCards.closed_without_statement(user(), ~D[2026-10-06], 3)

      assert Enum.map(gaps, & &1.competencia) == [~D[2026-10-01], ~D[2026-09-01], ~D[2026-08-01]]
    end

    test "skips cards with no cycle configured and closed cards" do
      card(%{name: "SEM CICLO", closing_day: nil, due_day: nil})
      card(%{name: "ENCERRADO", closing_day: 3, due_day: 10, is_closed: true})

      assert CreditCards.closed_without_statement(user(), ~D[2026-10-06], 3) == []
    end
  end

  describe "attaching transactions to a statement" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures
    import CashLens.TransactionsFixtures

    setup do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})
      statement = statement_fixture(%{account: card})
      %{card: card, statement: statement}
    end

    test "offers only loose debits of the statement's own card", %{card: card, statement: st} do
      loose = transaction_fixture(%{account_id: card.id, amount: "-50.00", description: "SOLTA"})

      transaction_fixture(%{
        account_id: card.id,
        amount: "-60.00",
        description: "JA NA FATURA",
        import_batch_id: st.id
      })

      outro = account_fixture(%{is_credit_card: true, name: "OUTRO"})
      transaction_fixture(%{account_id: outro.id, amount: "-70.00", description: "OUTRO CARTAO"})

      assert [offered] = CreditCards.attachable_transactions(user(), st)
      assert offered.id == loose.id
    end

    test "attaches a loose debit", %{card: card, statement: st} do
      tx = transaction_fixture(%{account_id: card.id, amount: "-50.00"})

      assert {:ok, 1} = CreditCards.attach_transactions(user(), st, [tx.id])
      assert [line] = CreditCards.statement_transactions(user(), st.id)
      assert line.id == tx.id
      assert CreditCards.attachable_transactions(user(), st) == []
    end

    test "refuses a debit that belongs to another statement", %{card: card, statement: st} do
      other =
        statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: ~D[2026-07-15]})

      tx =
        transaction_fixture(%{account_id: card.id, amount: "-50.00", import_batch_id: other.id})

      assert {:ok, 0} = CreditCards.attach_transactions(user(), st, [tx.id])
      assert CashLens.Transactions.get_transaction!(user(), tx.id).import_batch_id == other.id
    end

    test "refuses a debit from a different card", %{statement: st} do
      outro = account_fixture(%{is_credit_card: true, name: "OUTRO"})
      tx = transaction_fixture(%{account_id: outro.id, amount: "-50.00"})

      assert {:ok, 0} = CreditCards.attach_transactions(user(), st, [tx.id])
      assert CashLens.Transactions.get_transaction!(user(), tx.id).import_batch_id == nil
    end

    test "detaching leaves the transaction itself alone", %{card: card, statement: st} do
      tx = transaction_fixture(%{account_id: card.id, amount: "-50.00"})
      {:ok, 1} = CreditCards.attach_transactions(user(), st, [tx.id])

      assert {:ok, 1} = CreditCards.detach_transaction(user(), st, tx.id)

      survivor = CashLens.Transactions.get_transaction!(user(), tx.id)
      assert survivor.import_batch_id == nil
      assert Decimal.equal?(survivor.amount, Decimal.new("-50.00"))
    end

    test "detaching touches nothing when the line is on another statement", %{
      card: card,
      statement: st
    } do
      other =
        statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: ~D[2026-07-15]})

      tx =
        transaction_fixture(%{account_id: card.id, amount: "-50.00", import_batch_id: other.id})

      assert {:ok, 0} = CreditCards.detach_transaction(user(), st, tx.id)
      assert CashLens.Transactions.get_transaction!(user(), tx.id).import_batch_id == other.id
    end
  end

  describe "manual absorption" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures

    setup do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      julho =
        statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: ~D[2026-07-15]})

      agosto =
        statement_fixture(%{account: card, competencia: ~D[2026-08-01], due_date: ~D[2026-08-15]})

      %{card: card, julho: julho, agosto: agosto}
    end

    test "folds one statement into another by hand", %{julho: julho, agosto: agosto} do
      assert {:ok, updated} = CreditCards.absorb_into(user(), julho, agosto)
      assert updated.absorbed_by_statement_id == agosto.id
    end

    test "releasing puts it back on its own feet", %{julho: julho, agosto: agosto} do
      {:ok, absorbed} = CreditCards.absorb_into(user(), julho, agosto)

      assert {:ok, released} = CreditCards.release_absorption(user(), absorbed)
      assert released.absorbed_by_statement_id == nil
    end

    test "refuses to absorb a statement into itself", %{julho: julho} do
      assert {:error, :same_statement} = CreditCards.absorb_into(user(), julho, julho)
    end

    test "refuses to absorb across cards", %{julho: julho} do
      outro = account_fixture(%{is_credit_card: true, name: "OUTRO"})
      alheia = statement_fixture(%{account: outro, competencia: ~D[2026-08-01]})

      assert {:error, :different_account} = CreditCards.absorb_into(user(), julho, alheia)
    end

    test "refuses a target that is itself absorbed", %{card: card, julho: julho, agosto: agosto} do
      setembro =
        statement_fixture(%{account: card, competencia: ~D[2026-09-01], due_date: ~D[2026-09-15]})

      {:ok, agosto} = CreditCards.absorb_into(user(), agosto, setembro)

      # A chain would leave julho pointing at something that no longer stands
      # on its own.
      assert {:error, :target_absorbed} = CreditCards.absorb_into(user(), julho, agosto)
    end

    test "offers only same-card statements that are not themselves absorbed", %{
      card: card,
      julho: julho,
      agosto: agosto
    } do
      outro = account_fixture(%{is_credit_card: true, name: "OUTRO"})
      statement_fixture(%{account: outro, competencia: ~D[2026-08-01]})

      setembro =
        statement_fixture(%{account: card, competencia: ~D[2026-09-01], due_date: ~D[2026-09-15]})

      {:ok, _} = CreditCards.absorb_into(user(), agosto, setembro)

      ids = julho |> then(&CreditCards.absorption_targets(user(), &1)) |> Enum.map(& &1.id)

      assert ids == [setembro.id]
    end
  end

  describe "absorption only rolls forward" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures
    import CashLens.TransactionsFixtures

    setup do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      julho =
        statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: ~D[2026-07-15]})

      agosto =
        statement_fixture(%{account: card, competencia: ~D[2026-08-01], due_date: ~D[2026-08-15]})

      %{card: card, julho: julho, agosto: agosto}
    end

    test "refuses an earlier cycle as the target", %{julho: julho, agosto: agosto} do
      # A cycle rolls what it did not settle onto the NEXT bill. Backwards reads
      # as a bill paid before it existed.
      assert {:error, :target_earlier} = CreditCards.absorb_into(user(), agosto, julho)
      assert CreditCards.get_statement!(user(), agosto.id).absorbed_by_statement_id == nil
    end

    test "refuses a target in the same cycle", %{card: card, julho: julho} do
      # Two rows for one competência happen (two files for the same month), and
      # neither rolls into the other: they are the same cycle.
      gemea =
        %Statement{user_id: user().id}
        |> Statement.changeset(%{
          account_id: card.id,
          competencia: ~D[2026-07-01],
          due_date: ~D[2026-07-20],
          total_a_pagar: Decimal.new("10.00"),
          source_file: "gemea.pdf"
        })
        |> CashLens.Repo.insert!()

      assert {:error, :target_earlier} = CreditCards.absorb_into(user(), julho, gemea)
    end

    test "allows a later cycle", %{julho: julho, agosto: agosto} do
      assert {:ok, _} = CreditCards.absorb_into(user(), julho, agosto)
      assert CreditCards.get_statement!(user(), julho.id).absorbed_by_statement_id == agosto.id
    end

    test "offers only later cycles as targets, nearest first", %{
      card: card,
      julho: julho,
      agosto: agosto
    } do
      setembro =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-09-01],
          due_date: ~D[2026-09-15]
        })

      statement_fixture(%{account: card, competencia: ~D[2026-06-01], due_date: ~D[2026-06-15]})

      ids = julho |> then(&CreditCards.absorption_targets(user(), &1)) |> Enum.map(& &1.id)

      assert ids == [agosto.id, setembro.id]
    end

    test "a pending statement with no competência is placed by its due date", %{
      card: card,
      agosto: agosto
    } do
      pendente = statement_fixture(%{account: card, competencia: nil, due_date: ~D[2026-09-20]})

      assert {:error, :target_earlier} = CreditCards.absorb_into(user(), pendente, agosto)
      assert {:ok, _} = CreditCards.absorb_into(user(), agosto, pendente)
    end
  end

  describe "absorbed_groups/1" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures
    import CashLens.TransactionsFixtures

    test "groups each absorbed cycle's lines under that cycle, oldest first" do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      boleto =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-08-01],
          due_date: ~D[2026-08-10],
          total_a_pagar: Decimal.new("300.00")
        })

      junho = statement_fixture(%{account: card, competencia: ~D[2026-06-01], due_date: nil})
      julho = statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: nil})

      jun_line =
        transaction_fixture(%{
          account_id: card.id,
          amount: "-100.00",
          description: "JUNHO",
          import_batch_id: junho.id
        })

      jul_line =
        transaction_fixture(%{
          account_id: card.id,
          amount: "-200.00",
          description: "JULHO",
          import_batch_id: julho.id
        })

      {:ok, _} = CreditCards.absorb_into(user(), junho, boleto)
      {:ok, _} = CreditCards.absorb_into(user(), julho, boleto)

      assert [jun, jul] = CreditCards.absorbed_groups(user(), boleto.id)

      assert jun.statement.id == junho.id
      assert Enum.map(jun.transactions, & &1.id) == [jun_line.id]
      assert Decimal.equal?(jun.line_total, Decimal.new("-100.00"))

      assert jul.statement.id == julho.id
      assert Enum.map(jul.transactions, & &1.id) == [jul_line.id]
      assert Decimal.equal?(jul.line_total, Decimal.new("-200.00"))
    end

    test "the detail of an absorbing statement carries the groups" do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      boleto =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-08-01],
          due_date: ~D[2026-08-10]
        })

      julho = statement_fixture(%{account: card, competencia: ~D[2026-07-01], due_date: nil})
      {:ok, _} = CreditCards.absorb_into(user(), julho, boleto)

      assert [%{statement: %{id: id}}] =
               CreditCards.get_statement_detail(user(), boleto.id).absorbed

      assert id == julho.id
      assert CreditCards.get_statement_detail(user(), julho.id).absorbed == []
    end

    # The group's amount follows the bill convention, as the statement's own
    # does: a cycle with no total owes the negated sum of its purchases.
    test "a nil-total absorbed cycle's amount is its negated line total" do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      boleto =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-10-01],
          due_date: ~D[2026-10-10],
          total_a_pagar: Decimal.new("300.00")
        })

      setembro =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-09-01],
          due_date: nil,
          total_a_pagar: nil
        })

      transaction_fixture(%{
        account_id: card.id,
        amount: "-66.28",
        description: "SETEMBRO",
        import_batch_id: setembro.id
      })

      {:ok, _} = CreditCards.absorb_into(user(), setembro, boleto)

      assert [group] = CreditCards.absorbed_groups(user(), boleto.id)
      assert Decimal.equal?(group.amount, Decimal.new("66.28"))
      assert Decimal.equal?(group.line_total, Decimal.new("-66.28"))
    end
  end

  describe "statement amount in the bill convention" do
    import CashLens.AccountsFixtures
    import CashLens.CreditCardsFixtures
    import CashLens.TransactionsFixtures

    defp statement_with_lines(total, amounts) do
      card = account_fixture(%{is_credit_card: true, name: "CARTAO"})

      statement =
        statement_fixture(%{
          account: card,
          competencia: ~D[2026-10-01],
          due_date: ~D[2026-10-10],
          total_a_pagar: total
        })

      for amount <- amounts do
        transaction_fixture(%{
          account_id: card.id,
          amount: amount,
          description: "LINHA #{amount}",
          import_batch_id: statement.id
        })
      end

      statement
    end

    defp listed(statement) do
      Enum.find(CreditCards.list_statements(user()), &(&1.statement.id == statement.id))
    end

    test "a nil-total statement whose only line is a credit is a credit" do
      statement = statement_with_lines(nil, ["46.70"])
      detail = CreditCards.get_statement_detail(user(), statement.id)
      entry = listed(statement)

      assert Decimal.equal?(entry.amount, Decimal.new("-46.70"))
      assert Decimal.equal?(entry.line_total, Decimal.new("46.70"))
      assert Decimal.equal?(detail.amount, Decimal.new("-46.70"))
      assert Decimal.equal?(detail.line_total, Decimal.new("46.70"))
    end

    test "a nil-total statement of purchases is owed" do
      statement = statement_with_lines(nil, ["-40.00", "-6.70"])
      detail = CreditCards.get_statement_detail(user(), statement.id)
      entry = listed(statement)

      assert Decimal.equal?(entry.amount, Decimal.new("46.70"))
      assert Decimal.equal?(entry.line_total, Decimal.new("-46.70"))
      assert Decimal.equal?(detail.amount, Decimal.new("46.70"))
      assert Decimal.equal?(detail.line_total, Decimal.new("-46.70"))
    end

    test "a statement with a total shows that total, whatever its lines sum to" do
      statement = statement_with_lines(Decimal.new("500.00"), ["10.00"])
      detail = CreditCards.get_statement_detail(user(), statement.id)
      entry = listed(statement)

      assert Decimal.equal?(entry.amount, Decimal.new("500.00"))
      assert Decimal.equal?(entry.line_total, Decimal.new("10.00"))
      assert Decimal.equal?(detail.amount, Decimal.new("500.00"))
      assert Decimal.equal?(detail.line_total, Decimal.new("10.00"))
    end
  end

  describe "pending_cycles/2" do
    import CashLens.AccountsFixtures

    @today ~D[2026-10-09]

    test "a card past its closing day with no statement is waiting for one" do
      card = account_fixture(%{name: "Ourocard", is_credit_card: true, closing_day: 3})

      assert [pending] = CreditCards.pending_cycles(user(), [], @today)
      assert pending.account.id == card.id
      assert pending.lifecycle == :awaiting
      assert pending.competencia == ~D[2026-10-01]
      assert pending.statement == nil
      assert pending.amount == nil
    end

    test "a card whose cycle has not closed yet is not late" do
      account_fixture(%{name: "Amex", is_credit_card: true, closing_day: 20})

      assert [pending] = CreditCards.pending_cycles(user(), [], @today)
      assert pending.lifecycle == :not_closed
    end

    # Without a closing day there is no day to be past, and accusing an import
    # of being late would be a claim the data does not support.
    test "a card with no closing day is never accused of a late statement" do
      account_fixture(%{name: "Sem ciclo", is_credit_card: true, closing_day: nil})

      assert [pending] = CreditCards.pending_cycles(user(), [], @today)
      assert pending.lifecycle == :not_closed
    end

    test "a card that already has this cycle's statement is not listed" do
      card = account_fixture(%{name: "Ourocard", is_credit_card: true, closing_day: 3})

      statement =
        statement_fixture(%{account: card, competencia: ~D[2026-10-01], due_date: ~D[2026-10-10]})

      entries =
        Enum.filter(CreditCards.list_statements(user()), &(&1.statement.id == statement.id))

      assert CreditCards.pending_cycles(user(), entries, @today) == []
    end

    # Last month's statement says nothing about this month's.
    test "a statement from another cycle does not cover the current one" do
      card = account_fixture(%{name: "Ourocard", is_credit_card: true, closing_day: 3})
      statement_fixture(%{account: card, competencia: ~D[2026-09-01], due_date: ~D[2026-09-10]})

      assert [pending] =
               CreditCards.pending_cycles(user(), CreditCards.list_statements(user()), @today)

      assert pending.account.id == card.id
    end

    test "archived cards are waiting for nothing" do
      account_fixture(%{name: "Antigo", is_credit_card: true, closing_day: 3, is_closed: true})

      assert CreditCards.pending_cycles(user(), [], @today) == []
    end

    test "bank accounts are not cards and are never listed" do
      account_fixture(%{name: "Conta Corrente", is_credit_card: false})

      assert CreditCards.pending_cycles(user(), [], @today) == []
    end
  end

  describe "statements with nothing to pay" do
    for {label, total} <- [{"negative", "-112.28"}, {"zero", "0.00"}] do
      @total total

      test "#{label} total: lifecycle is :paid and status is :settled without a due date" do
        s = statement_fixture(%{total_a_pagar: Decimal.new(@total), due_date: nil})

        assert CreditCards.lifecycle_status(s) == :paid
        assert CreditCards.statement_status(s, Decimal.new("10")) == :settled

        assert CreditCards.statement_status(%{s | due_date: ~D[2026-06-15]}, Decimal.new("10")) ==
                 :settled

        assert CreditCards.settled?(s)
      end

      test "#{label} total: hub_metrics and statement_gaps ignore the bill" do
        statement_fixture(%{
          account: CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true}),
          total_a_pagar: Decimal.new(@total),
          due_date: ~D[2026-06-10]
        })

        statement_fixture(%{
          account: CashLens.AccountsFixtures.account_fixture(%{is_credit_card: true}),
          total_a_pagar: Decimal.new("40.00"),
          due_date: ~D[2026-06-20],
          competencia: ~D[2026-06-01]
        })

        entries = CreditCards.list_statements(user())
        today = ~D[2026-06-05]

        metrics = CreditCards.hub_metrics(entries, today)
        assert metrics.awaiting_count == 1
        assert Decimal.equal?(metrics.total_due, Decimal.new("40.00"))
        assert metrics.next_due.due_date == ~D[2026-06-20]

        assert CreditCards.statement_gaps(entries, ~D[2026-07-01]).overdue
               |> Enum.map(& &1.statement.due_date) == [~D[2026-06-20]]
      end
    end

    test "positive stays :closed, nil stays :open, absorbed still wins" do
      assert CreditCards.lifecycle_status(statement_fixture(%{total_a_pagar: Decimal.new("1")})) ==
               :closed

      assert CreditCards.lifecycle_status(statement_fixture(%{total_a_pagar: nil})) == :open
      refute CreditCards.settled?(statement_fixture(%{total_a_pagar: nil}))

      other = statement_fixture(%{competencia: ~D[2026-07-01]})
      s = statement_fixture(%{total_a_pagar: Decimal.new("0")})
      absorbed = %{s | absorbed_by_statement_id: other.id}
      assert CreditCards.lifecycle_status(absorbed) == :absorbed
      assert CreditCards.statement_status(absorbed, Decimal.new("0")) == :absorbed
      refute CreditCards.settled?(absorbed)
    end

    test "a settled total with a linked payment keeps the payment logic" do
      s = statement_fixture(%{total_a_pagar: Decimal.new("0")})

      payment =
        CashLens.TransactionsFixtures.transaction_fixture(%{
          account_id: CashLens.AccountsFixtures.account_fixture(%{name: "Conta"}).id,
          amount: "-50.00",
          date: ~D[2026-06-15]
        })

      {:ok, s} = CreditCards.update_statement(user(), s, %{payment_transaction_id: payment.id})
      refute CreditCards.settled?(s)
      assert CreditCards.lifecycle_status(s) == :paid
      assert CreditCards.statement_status(s, Decimal.new("0")) == :divergent
    end
  end
end
