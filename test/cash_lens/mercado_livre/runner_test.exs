defmodule CashLens.MercadoLivre.RunnerTest do
  # Not async: each run is a process of its own, so the sandbox is shared, and
  # the Registry the single-run guard reads is global.
  use CashLens.DataCase, async: false

  import ExUnit.CaptureLog

  alias CashLens.Accounts.Account
  alias CashLens.MercadoLivre.Runner
  alias CashLens.Ownership
  alias CashLens.Tenancy
  alias CashLens.Transactions.Transaction
  alias CashLens.Users.User

  @login_wait "Sessão expirada ou ausente — aguardando login no navegador (timeout: 300s)..."
  @list_loaded "Lista de compras carregada."

  @orders [
    %{
      "orderId" => "2000011234567890",
      "title" => "Fone Bluetooth",
      "priceStr" => "1.588,90",
      "dateStr" => "12 de dezembro de 2025",
      "url" => "https://example.com/1"
    },
    %{
      "orderId" => "2000011234567891",
      "title" => "Cabo USB",
      "priceStr" => "65,94",
      "dateStr" => "13 de dezembro de 2025",
      "url" => "https://example.com/2"
    },
    %{
      "orderId" => "2000011234567892",
      "title" => "Produto Mercado Livre",
      "priceStr" => "0,00",
      "dateStr" => "14 de dezembro de 2025",
      "url" => "https://example.com/3"
    }
  ]

  setup %{current_user_id: user_id} do
    dir = Path.join(System.tmp_dir!(), "ml_runner_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf(dir) end)

    source = Path.join(dir, "source.json")
    File.write!(source, Jason.encode!(@orders))

    user = Repo.get!(User, user_id)
    :ok = Runner.subscribe(user)

    %{
      user: user,
      dir: dir,
      source: source,
      out: Path.join(dir, "out.json"),
      gate: Path.join(dir, "logged_in")
    }
  end

  # A stand-in for the scraper: prints progress, warns (on stderr) that it waits
  # for the login, waits until the test logs in (the gate file), then writes the
  # order file the way the scraper does.
  defp scraper(ctx, opts \\ []) do
    exit_code = Keyword.get(opts, :exit, 0)

    script = """
    echo "Iniciando navegador Chromium visível..."
    #{wait_for_login(ctx)}
    echo "Extraindo dados da página 1..."
    cp "#{ctx.source}" "#{ctx.out}"
    exit #{exit_code}
    """

    [command: {"/bin/sh", ["-c", script]}, cd: ctx.dir, order_file: ctx.out]
  end

  defp wait_for_login(ctx) do
    """
    echo "#{@login_wait}" >&2
    while [ ! -f "#{ctx.gate}" ]; do sleep 0.02; done
    echo "#{@list_loaded}"
    """
  end

  defp log_in(ctx), do: File.touch!(ctx.gate)

  defp count(schema, user), do: schema |> Ownership.scope(user) |> Repo.aggregate(:count)

  test "streams lines, reports the wait for the login, then imports for the user", ctx do
    %{user: user} = ctx
    {:ok, _pid} = Runner.start(user, scraper(ctx))

    assert_receive {:mercado_livre, {:line, "Iniciando navegador Chromium visível..."}}, 2000
    assert_receive {:mercado_livre, {:line, @login_wait}}, 2000
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000

    assert Runner.running?(user)
    assert %{status: :awaiting_login, lines: [_, @login_wait]} = Runner.snapshot(user)

    # The scraper waits by itself until the purchases list loads.
    refute_receive {:mercado_livre, {:line, "Extraindo dados da página 1..."}}, 200
    refute File.exists?(ctx.out)

    log_in(ctx)
    assert_receive {:mercado_livre, {:line, @list_loaded}}, 2000
    assert_receive {:mercado_livre, {:status, :scraping}}, 2000
    assert_receive {:mercado_livre, {:line, "Extraindo dados da página 1..."}}, 2000

    assert_receive {:mercado_livre,
                    {:finished,
                     {:ok, %{imported: 2, existing: 0, skipped: 1, account_created: true}}}},
                   2000

    refute Runner.running?(user)
    assert Runner.snapshot(user) == nil
    assert count(Transaction, user) == 2
  end

  test "a second import of the same file counts the orders as already present", ctx do
    %{user: user} = ctx

    for expected <- [%{imported: 2, existing: 0}, %{imported: 0, existing: 2}] do
      {:ok, _pid} = Runner.start(user, scraper(ctx))
      assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000
      log_in(ctx)
      assert_receive {:mercado_livre, {:finished, {:ok, result}}}, 2000
      File.rm!(ctx.gate)
      assert Map.take(result, [:imported, :existing]) == expected
    end
  end

  test "a second start for the same user is refused and spawns nothing", ctx do
    %{user: user} = ctx
    marker = Path.join(ctx.dir, "launches")

    script = """
    echo launched >> "#{marker}"
    #{wait_for_login(ctx)}
    exit 1
    """

    opts = [command: {"/bin/sh", ["-c", script]}, cd: ctx.dir, order_file: ctx.out]

    {:ok, _pid} = Runner.start(user, opts)
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000

    assert {:error, :already_running} = Runner.start(user, opts)
    assert length(Registry.lookup(CashLens.MercadoLivre.Registry, user.id)) == 1

    log_in(ctx)
    assert_receive {:mercado_livre, {:finished, {:error, {:exit_status, 1}}}}, 2000
    assert File.read!(marker) == "launched\n"
  end

  test "a non-zero exit reports the status and imports nothing", ctx do
    %{user: user} = ctx
    # The order file is already there: only the exit status stops the import.
    File.cp!(ctx.source, ctx.out)

    {:ok, _pid} = Runner.start(user, scraper(ctx, exit: 3))
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000
    log_in(ctx)

    assert_receive {:mercado_livre, {:finished, {:error, {:exit_status, 3}}}}, 2000
    assert count(Transaction, user) == 0
    assert count(Account, user) == 0
  end

  test "an order file that is not a list of orders is reported", ctx do
    %{user: user} = ctx
    script = ~s(echo '{"not": "a list"}' > "#{ctx.out}")
    opts = [command: {"/bin/sh", ["-c", script]}, cd: ctx.dir, order_file: ctx.out]

    {:ok, _pid} = Runner.start(user, opts)
    assert_receive {:mercado_livre, {:finished, {:error, :invalid_format}}}, 2000
  end

  test "a missing order file is reported", ctx do
    opts = [command: {"/bin/sh", ["-c", "true"]}, cd: ctx.dir, order_file: ctx.out]

    {:ok, _pid} = Runner.start(ctx.user, opts)
    assert_receive {:mercado_livre, {:finished, {:error, :enoent}}}, 2000
  end

  test "a command that cannot be found is reported without spawning", ctx do
    opts = [command: {"no-such-scraper-binary", []}, cd: ctx.dir, order_file: ctx.out]

    {:ok, _pid} = Runner.start(ctx.user, opts)
    assert_receive {:mercado_livre, {:finished, {:error, :command_not_found}}}, 2000
    refute Runner.running?(ctx.user)
  end

  test "a command that cannot be spawned is reported", ctx do
    opts = [
      command: {"/bin/sh", ["-c", "true"]},
      cd: Path.join(ctx.dir, "missing"),
      order_file: ctx.out
    ]

    {:ok, _pid} = Runner.start(ctx.user, opts)
    assert_receive {:mercado_livre, {:finished, {:error, :spawn_failed}}}, 2000
  end

  test "a crash during the import becomes :unexpected and is logged", ctx do
    File.cp!(ctx.source, ctx.out)

    opts = [
      command: {"/bin/sh", ["-c", "true"]},
      cd: ctx.dir,
      order_file: ctx.out,
      import_opts: [reference_date: :not_a_date]
    ]

    log =
      capture_log(fn ->
        {:ok, _pid} = Runner.start(ctx.user, opts)
        assert_receive {:mercado_livre, {:finished, {:error, :unexpected}}}, 2000
      end)

    assert log =~ "mercado livre import for user #{ctx.user.id} raised"
    refute Runner.running?(ctx.user)
  end

  test "a last line without a trailing newline is still streamed", ctx do
    opts = [command: {"/bin/sh", ["-c", "printf 'sem quebra'"]}, cd: ctx.dir, order_file: ctx.out]

    {:ok, _pid} = Runner.start(ctx.user, opts)
    assert_receive {:mercado_livre, {:line, "sem quebra"}}, 2000
    assert_receive {:mercado_livre, {:finished, _}}, 2000
  end

  test "a scraper with a saved session never reports a wait for the login", ctx do
    script = """
    echo "#{@list_loaded}"
    cp "#{ctx.source}" "#{ctx.out}"
    """

    opts = [command: {"/bin/sh", ["-c", script]}, cd: ctx.dir, order_file: ctx.out]
    {:ok, _pid} = Runner.start(ctx.user, opts)

    assert_receive {:mercado_livre, {:finished, {:ok, %{imported: 2}}}}, 2000
    refute_received {:mercado_livre, {:status, :awaiting_login}}
    refute_received {:mercado_livre, {:status, :scraping}}
  end

  test "imports only for the user who started the run", ctx do
    %{a: user_a, b: user_b} = Tenancy.cross_tenant()
    :ok = Runner.subscribe(user_a)

    Tenancy.acting_as(user_b, fn ->
      CashLens.AccountsFixtures.account_fixture(%{user: user_b, name: "Conta B"})
    end)

    before_b =
      Tenancy.acting_as(user_b, fn -> {count(Account, user_b), count(Transaction, user_b)} end)

    {:ok, _pid} = Runner.start(user_a, scraper(ctx))
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000
    log_in(ctx)
    assert_receive {:mercado_livre, {:finished, {:ok, %{imported: 2}}}}, 2000

    Tenancy.acting_as(user_a, fn ->
      assert count(Transaction, user_a) == 2
      assert [%Account{name: "Mercado Livre"}] = Account |> Ownership.scope(user_a) |> Repo.all()
    end)

    assert Tenancy.acting_as(user_b, fn ->
             {count(Account, user_b), count(Transaction, user_b)}
           end) == before_b
  end
end
