defmodule CashLens.RlsTest do
  # The suite itself runs as the unprivileged `cash_lens_app` role; this file
  # proves the isolation that guarantees. Not async: it flips the pinned user of
  # the test process several times, which is cheap but keeps the output readable.
  use CashLens.DataCase, async: false

  import CashLens.UsersFixtures

  alias CashLens.Accounts.Account

  @tables ~w(
    accounts categories installment_groups transactions transaction_items balances
    bulk_ignore_patterns transfer_rules rejected_reimbursement_pairs
    recurring_items credit_card_statements imported_files import_runs
    pending_import_rows assistant_conversations assistant_messages
    rejected_refund_order_pairs exchange_rates
  )

  @moduletag :no_current_user

  setup do
    a = user_fixture()
    b = user_fixture()
    seed(a.id)
    seed(b.id)
    %{a: a.id, b: b.id}
  end

  defp uuid, do: Ecto.UUID.bingenerate()

  defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

  defp insert(table, user_id, fields) do
    id = uuid()

    row =
      Map.merge(
        %{id: id, user_id: Ecto.UUID.dump!(user_id), inserted_at: now(), updated_at: now()},
        fields
      )

    {1, _} = Repo.insert_all(table, [row])
    id
  end

  # One row in every user-owned table for `user_id`, parents first.
  defp seed(user_id) do
    Repo.with_user(user_id, fn ->
      account = insert("accounts", user_id, %{})
      other_account = insert("accounts", user_id, %{})
      category = insert("categories", user_id, %{})
      tx_a = insert("transactions", user_id, %{})
      tx_b = insert("transactions", user_id, %{})

      insert("transaction_items", user_id, %{
        transaction_id: tx_a,
        category_id: category,
        description: "item-#{user_id}",
        amount: Decimal.new("-10.00")
      })

      insert("installment_groups", user_id, %{
        description_pattern: "x-#{user_id}",
        installments: 2,
        start_date: ~D[2026-01-01]
      })

      insert("balances", user_id, %{})
      insert("bulk_ignore_patterns", user_id, %{pattern: "x-#{user_id}"})

      insert("transfer_rules", user_id, %{
        source_account_id: account,
        destination_account_id: other_account
      })

      insert("rejected_reimbursement_pairs", user_id, %{
        transaction_a_id: tx_a,
        transaction_b_id: tx_b
      })

      insert("rejected_refund_order_pairs", user_id, %{refund_id: tx_a, order_id: tx_b})

      insert("recurring_items", user_id, %{
        category_id: category,
        label: "x-#{user_id}",
        day_of_month: 1,
        amount: Decimal.new("1.00")
      })

      insert("credit_card_statements", user_id, %{account_id: account})

      insert("pending_import_rows", user_id, %{
        account_id: account,
        matched_transaction_id: tx_a,
        date: ~D[2026-01-01],
        description: "x",
        amount: Decimal.new("1.00"),
        fingerprint: "x-#{user_id}"
      })

      insert("imported_files", user_id, %{path: "/x-#{user_id}"})
      insert("import_runs", user_id, %{ran_at: now(), file_path: "/x-#{user_id}", status: "ok"})

      insert("exchange_rates", user_id, %{
        currency: "USD",
        rate: Decimal.new("5.00"),
        quoted_on: ~D[2026-11-27],
        fetched_at: now()
      })

      conversation = insert("assistant_conversations", user_id, %{})
      insert("assistant_messages", user_id, message_fields(conversation))
    end)
  end

  defp message_fields(conversation_id) do
    %{
      conversation_id: conversation_id,
      role: "user",
      content: [%{"type" => "text", "text" => "hi"}]
    }
  end

  # Raw SQL as the pinned user (`Repo.query/3` itself is not wrapped).
  defp rows(sql, params \\ []) do
    {:ok, %{rows: rows}} = Repo.scoped_query(sql, params)
    rows
  end

  describe "isolation in every user-owned table" do
    for table <- @tables do
      test "#{table}: each user sees only their own rows", %{a: a, b: b} do
        for {me, them} <- [{a, b}, {b, a}] do
          Repo.with_user(me, fn ->
            assert rows("SELECT DISTINCT user_id::text FROM #{unquote(table)}") ==
                     [[me]]

            assert rows(
                     "SELECT count(*) FROM #{unquote(table)} WHERE user_id = $1::uuid",
                     [Ecto.UUID.dump!(them)]
                   ) == [[0]]
          end)
        end
      end

      test "#{table}: nothing is visible when no user is set", %{a: a} do
        # Positive control: the user's own rows exist.
        Repo.with_user(a, fn ->
          assert [[n]] = rows("SELECT count(*) FROM #{unquote(table)}")
          assert n > 0
        end)

        Repo.put_current_user_id(nil)
        assert Repo.query!("SELECT count(*) FROM #{unquote(table)}").rows == [[0]]
      end
    end

    test "the Ecto API is filtered too (all, get, aggregate, preload)", %{a: a, b: b} do
      theirs_id =
        Repo.with_user(b, fn -> Repo.one(from a in Account, limit: 1).id end)

      Repo.with_user(a, fn ->
        refute Repo.get(Account, theirs_id)
        assert Repo.aggregate(Account, :count) == 2
        assert Enum.all?(Repo.all(Account), &(&1.user_id == a))
      end)
    end
  end

  describe "writes" do
    test "inserting a row for another user is rejected", %{a: a, b: b} do
      Repo.with_user(a, fn ->
        assert_raise Postgrex.Error, ~r/row-level security/, fn ->
          insert("accounts", b, %{})
        end
      end)
    end

    test "assistant_messages: a user cannot insert a message for another user", %{a: a, b: b} do
      theirs =
        Repo.with_user(b, fn ->
          [[id]] = rows("SELECT id FROM assistant_conversations")
          id
        end)

      Repo.with_user(a, fn ->
        assert_raise Postgrex.Error, ~r/row-level security/, fn ->
          insert("assistant_messages", b, message_fields(theirs))
        end
      end)

      Repo.with_user(b, fn ->
        assert rows("SELECT count(*) FROM assistant_messages") == [[1]]
      end)
    end

    test "inserting with no user set is rejected", %{a: a} do
      Repo.put_current_user_id(nil)

      assert_raise Postgrex.Error, ~r/row-level security/, fn ->
        Repo.insert_all("accounts", [
          %{id: uuid(), user_id: Ecto.UUID.dump!(a), inserted_at: now(), updated_at: now()}
        ])
      end
    end

    test "a user cannot move a row to another user", %{a: a, b: b} do
      Repo.with_user(a, fn ->
        assert_raise Postgrex.Error, ~r/row-level security/, fn ->
          Repo.update_all("accounts", set: [user_id: Ecto.UUID.dump!(b)])
        end
      end)
    end

    test "update and delete under A touch none of B's rows", %{a: a, b: b} do
      Repo.with_user(a, fn ->
        {updated, _} = Repo.update_all("accounts", set: [name: "touched"])
        assert updated == 2
        {deleted, _} = Repo.delete_all("categories")
        assert deleted == 1
      end)

      Repo.with_user(b, fn ->
        assert rows("SELECT count(*) FROM accounts WHERE name = 'touched'") ==
                 [[0]]

        assert rows("SELECT count(*) FROM categories") == [[1]]
      end)
    end
  end

  describe "the binding" do
    # Outside the sandbox, on a one-connection pool: the next checkout of the
    # very same connection must not see the previous user. The explicit reset
    # the sandbox needs is switched off, so only transaction-locality is tested.
    test "does not leak to the next checkout of a pooled connection", %{a: a} do
      Application.put_env(:cash_lens, :sql_sandbox, false)
      on_exit(fn -> Application.put_env(:cash_lens, :sql_sandbox, true) end)

      {:ok, pool} =
        Repo.start_link(name: nil, pool: DBConnection.ConnectionPool, pool_size: 1)

      Repo.put_dynamic_repo(pool)
      on_exit(fn -> Repo.put_dynamic_repo(Repo) end)

      Repo.put_current_user_id(a)
      assert [] = Repo.all(Account)

      assert Repo.query!("SELECT current_setting('app.current_user_id', true)").rows in [
               [[nil]],
               [[""]]
             ]

      assert Repo.query!("SELECT count(*) FROM accounts").rows == [[0]]

      Repo.put_dynamic_repo(Repo)
      Supervisor.stop(pool)
    end

    test "with_user restores the previous user, also when nested", %{a: a, b: b} do
      Repo.put_current_user_id(a)

      Repo.transaction(fn ->
        Repo.with_user(b, fn ->
          assert Enum.all?(Repo.all(Account), &(&1.user_id == b))
        end)

        assert Repo.current_user_id() == a
        assert Enum.all?(Repo.all(Account), &(&1.user_id == a))
      end)
    end

    test "a transaction is bound too, and a Multi keeps its own result keys", %{a: a} do
      Repo.put_current_user_id(a)

      assert {:ok, %{count: 2}} =
               Ecto.Multi.new()
               |> Ecto.Multi.run(:count, fn repo, _ ->
                 {:ok, repo.aggregate(Account, :count)}
               end)
               |> Repo.transaction()
    end

    test "a constraint error comes back as a changeset and the connection stays usable", %{a: a} do
      alias CashLens.Transactions.BulkIgnorePattern

      Repo.put_current_user_id(a)
      attrs = %{pattern: "dup-#{a}"}

      assert {:ok, _} =
               %BulkIgnorePattern{user_id: CashLens.Repo.current_user_id()}
               |> BulkIgnorePattern.changeset(attrs)
               |> Repo.insert()

      assert {:error, changeset} =
               %BulkIgnorePattern{user_id: CashLens.Repo.current_user_id()}
               |> BulkIgnorePattern.changeset(attrs)
               |> Repo.insert()

      assert %{pattern: ["has already been taken"]} = errors_on(changeset)
      assert Repo.aggregate(Account, :count) == 2
    end
  end

  describe "scoped/1" do
    alias CashLens.QueryCounter

    test "with no user pinned sees no rows and binds nothing", %{a: a} do
      Repo.put_current_user_id(nil)

      {result, counts} =
        QueryCounter.count(fn ->
          Repo.scoped(fn -> {Repo.all(Account), Repo.aggregate(Account, :count)} end)
        end)

      assert result == {[], 0}
      assert QueryCounter.binds(counts, self()) == 0

      # Positive control: the rows exist for their owner.
      assert Repo.with_user(a, fn -> Repo.aggregate(Account, :count) end) == 2
    end

    test "binds once for several reads, which see only the pinned user's rows",
         %{a: a, b: b} do
      theirs_id = Repo.with_user(b, fn -> Repo.one(from x in Account, limit: 1).id end)
      Repo.put_current_user_id(a)

      {{all, theirs, count}, counts} =
        QueryCounter.count(fn ->
          Repo.scoped(fn ->
            {Repo.all(Account), Repo.get(Account, theirs_id), Repo.aggregate(Account, :count)}
          end)
        end)

      assert QueryCounter.binds(counts, self()) == 1
      assert length(all) == 2 and Enum.all?(all, &(&1.user_id == a))
      assert theirs == nil
      assert count == 2
    end

    test "nested calls add no bind", %{a: a} do
      Repo.put_current_user_id(a)

      {count, counts} =
        QueryCounter.count(fn ->
          Repo.scoped(fn ->
            Repo.all(Account)
            Repo.scoped(fn -> Repo.aggregate(Account, :count) end)
          end)
        end)

      assert count == 2
      assert QueryCounter.binds(counts, self()) == 1
    end

    test "an exception re-raises and leaves no bound flag behind", %{a: a} do
      Repo.put_current_user_id(a)

      assert_raise RuntimeError, "boom", fn ->
        Repo.scoped(fn ->
          Repo.all(Account)
          raise "boom"
        end)
      end

      assert Process.get(:cash_lens_rls_bound) == nil

      # The next read binds again on its own.
      {count, counts} = QueryCounter.count(fn -> Repo.aggregate(Account, :count) end)
      assert count == 2
      assert QueryCounter.binds(counts, self()) == 1
    end

    test "a constraint error comes back as a changeset and later reads still run", %{a: a} do
      alias CashLens.Transactions.BulkIgnorePattern

      Repo.put_current_user_id(a)

      insert = fn ->
        %BulkIgnorePattern{user_id: a} |> BulkIgnorePattern.changeset(%{pattern: "dup"})
      end

      result =
        Repo.scoped(fn ->
          {:ok, _} = Repo.insert(insert.())
          {:error, changeset} = Repo.insert(insert.())
          {errors_on(changeset), Repo.aggregate(Account, :count)}
        end)

      assert result == {%{pattern: ["has already been taken"]}, 2}
    end

    test "a nested transaction that rolls back still returns the callback's value", %{a: a} do
      Repo.put_current_user_id(a)

      result =
        Repo.scoped(fn ->
          {:error, :nope} = Repo.transaction(fn -> Repo.rollback(:nope) end)
          :done
        end)

      assert result == :done
      assert Process.get(:cash_lens_rls_bound) == nil
      assert Repo.aggregate(Account, :count) == 2
    end
  end

  describe "the schema" do
    test "every user-owned table has RLS enabled and forced with one user_id policy" do
      rows =
        Repo.query!(
          """
          SELECT c.relname, c.relrowsecurity, c.relforcerowsecurity,
                 (SELECT count(*) FROM pg_policies p
                   WHERE p.tablename = c.relname AND p.schemaname = 'public'
                     AND p.qual LIKE '%app.current_user_id%' AND p.with_check LIKE '%app.current_user_id%')
          FROM pg_class c
          WHERE c.relname = ANY($1) AND c.relkind = 'r'
          ORDER BY c.relname
          """,
          [@tables]
        ).rows

      assert length(rows) == length(@tables)

      assert Enum.all?(rows, fn [_table, enabled, forced, policies] ->
               enabled and forced and policies == 1
             end)
    end

    test "every table with a user_id column is covered (new tables must opt in)" do
      %{rows: rows} =
        Repo.query!("""
        SELECT table_name FROM information_schema.columns
        WHERE table_schema = 'public' AND column_name = 'user_id'
        """)

      with_user_id = rows |> List.flatten() |> MapSet.new()

      # Account tables are reached before anyone is logged in, so they are the
      # documented exceptions (docs/security.md).
      exceptions = MapSet.new(~w(user_tokens login_attempts))

      uncovered =
        with_user_id |> MapSet.difference(MapSet.new(@tables)) |> MapSet.difference(exceptions)

      assert MapSet.to_list(uncovered) == []
    end
  end
end
