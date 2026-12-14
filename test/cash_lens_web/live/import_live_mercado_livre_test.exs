defmodule CashLensWeb.ImportLiveMercadoLivreTest do
  @moduledoc """
  The Mercado Livre refresh on `/imports` (CL-92): the card that runs the
  scraper as an external process through `CashLens.MercadoLivre.Runner` and
  imports the order file it writes. The scraper is a shell stub here.
  """
  # Not async: the runner's command comes from the application environment, the
  # run is a process of its own (shared sandbox) and the Registry is global.
  use CashLensWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  alias CashLens.Accounts.Account
  alias CashLens.AccountsFixtures
  alias CashLens.MercadoLivre.Runner
  alias CashLens.Ownership
  alias CashLens.Repo
  alias CashLens.Settings
  alias CashLens.Tenancy
  alias CashLens.Transactions.Transaction

  @root_setting "last_batch_import_path"
  @runner_env CashLens.MercadoLivre.Runner
  @login_wait "Sessão expirada ou ausente — aguardando login no navegador (timeout: 300s)..."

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

  setup %{user: user} do
    previous_root = Settings.get(@root_setting, "")
    on_exit(fn -> Settings.put(@root_setting, previous_root) end)

    dir = Path.join(System.tmp_dir!(), "ml_live_#{System.unique_integer([:positive])}")
    File.mkdir_p!(Path.join(dir, "root"))
    on_exit(fn -> File.rm_rf(dir) end)
    Settings.put(@root_setting, Path.join(dir, "root"))

    source = Path.join(dir, "source.json")
    File.write!(source, Jason.encode!(@orders))

    previous_env = Application.get_env(:cash_lens, @runner_env)

    on_exit(fn ->
      if previous_env,
        do: Application.put_env(:cash_lens, @runner_env, previous_env),
        else: Application.delete_env(:cash_lens, @runner_env)
    end)

    ctx = %{
      dir: dir,
      source: source,
      out: Path.join(dir, "out.json"),
      launches: Path.join(dir, "launches"),
      gate: Path.join(dir, "logged_in")
    }

    use_scraper(ctx)
    :ok = Runner.subscribe(user)
    ctx
  end

  # A stand-in for the scraper: records each launch, prints progress, warns that
  # it waits for the login, waits until the test logs in (the gate file), then
  # writes the order file.
  defp use_scraper(ctx, opts \\ []) do
    script = """
    echo launched >> "#{ctx.launches}"
    echo "Iniciando navegador Chromium visível..."
    echo "Navegando para o Mercado Livre..."
    echo "#{@login_wait}" >&2
    while [ ! -f "#{ctx.gate}" ]; do sleep 0.02; done
    echo "Lista de compras carregada."
    echo "Extraindo dados da página 1..."
    cp "#{ctx.source}" "#{ctx.out}"
    exit #{Keyword.get(opts, :exit, 0)}
    """

    Application.put_env(:cash_lens, @runner_env,
      command: {"/bin/sh", ["-c", script]},
      cd: ctx.dir,
      order_file: ctx.out
    )
  end

  defp start(conn) do
    {:ok, view, _html} = live(conn, ~p"/imports")
    view |> element("#ml-start-button") |> render_click()
    view
  end

  # Logs in "in the browser window": the stub sees the gate and goes on.
  defp log_in(view, ctx) do
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000
    await(view, "#ml-login-prompt")
    File.touch!(ctx.gate)
  end

  defp finish(view, selector, ctx) do
    finish(view, selector)
    File.rm(ctx.gate)
  end

  defp finish(view, selector) do
    assert_receive {:mercado_livre, {:finished, _}}, 2000
    await(view, selector)
  end

  # The LiveView gets the run's broadcasts in its own time: poll its render.
  defp await(view, selector, text \\ nil, tries \\ 100) do
    cond do
      has_element?(view, selector, text) ->
        :ok

      tries == 0 ->
        flunk("#{selector} #{inspect(text)} never appeared in:\n#{render(view)}")

      true ->
        Process.sleep(20)
        await(view, selector, text, tries - 1)
    end
  end

  defp count(schema, user), do: schema |> Ownership.scope(user) |> Repo.aggregate(:count)

  test "renders the card with the server-machine note", %{conn: conn} do
    {:ok, view, _html} = live(conn, ~p"/imports")

    assert has_element?(view, "#mercado-livre-card", "máquina do servidor")
    assert has_element?(view, "#ml-start-button", "Atualizar pedidos do Mercado Livre")
    refute has_element?(view, "#ml-progress-log")
    refute has_element?(view, "#ml-scroll-to-end")
    refute has_element?(view, "#ml-login-prompt")
  end

  test "starts scraper and imports orders", %{conn: conn, user: user} = ctx do
    view = start(conn)
    assert Runner.running?(user)

    log_in(view, ctx)
    finish(view, "#ml-result")

    assert File.read!(ctx.launches) == "launched\n"

    assert count(Transaction, user) == 2
    assert [%Account{name: "Mercado Livre"}] = Account |> Ownership.scope(user) |> Repo.all()
  end

  test "streams progress lines while active", %{conn: conn, user: user} = ctx do
    view = start(conn)

    await(view, "#ml-progress-log", "Iniciando navegador Chromium visível...")
    await(view, "#ml-progress-log", "Navegando para o Mercado Livre...")

    assert has_element?(
             view,
             ~s(#ml-progress-log[phx-hook="StickToBottom"][data-scroll-button="ml-scroll-to-end"])
           )

    assert has_element?(
             view,
             ~s(button#ml-scroll-to-end[hidden][aria-label="Ir para a última linha"]),
             "Ir para a última linha"
           )

    assert Runner.running?(user)
    assert has_element?(view, "#ml-status-badge")

    log_in(view, ctx)
    await(view, "#ml-progress-log", "Extraindo dados da página 1...")
    finish(view, "#ml-result")
  end

  test "shows the wait for the login until the purchases list loads", %{conn: conn} = ctx do
    view = start(conn)
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000
    await(view, "#ml-login-prompt", "a extração começa sozinha")

    # The stub waits for the login: nothing past the warning happens.
    refute_receive {:mercado_livre, {:line, "Extraindo dados da página 1..."}}, 200
    refute File.exists?(ctx.out)

    File.touch!(ctx.gate)
    assert_receive {:mercado_livre, {:status, :scraping}}, 2000
    assert_receive {:mercado_livre, {:line, "Extraindo dados da página 1..."}}, 2000
    finish(view, "#ml-result")
    refute has_element?(view, "#ml-login-prompt")
  end

  test "shows imported, existing and skipped counts", %{conn: conn} = ctx do
    view = start(conn)
    log_in(view, ctx)
    finish(view, "#ml-result", ctx)

    assert has_element?(
             view,
             "#ml-result",
             "✓ 2 importados, 0 já existiam, 1 ignorados (sem valor ou data)"
           )

    assert has_element?(view, "#ml-result-imported", "2")
    assert has_element?(view, "#ml-result-existing", "0")
    assert has_element?(view, "#ml-result-skipped", "1")
    refute has_element?(view, "#ml-progress-log", "Erro")

    # A second refresh of the same file finds every order already present.
    view |> element("#ml-start-button") |> render_click()
    refute has_element?(view, "#ml-result")
    log_in(view, ctx)
    finish(view, "#ml-result")

    assert has_element?(
             view,
             "#ml-result",
             "✓ 0 importados, 2 já existiam, 1 ignorados (sem valor ou data)"
           )
  end

  test "refuses a second concurrent start for the same user", %{conn: conn, user: user} = ctx do
    view = start(conn)
    assert_receive {:mercado_livre, {:status, :awaiting_login}}, 2000

    view |> element("#ml-start-button") |> render_click()

    assert has_element?(
             view,
             "#ml-refused",
             "Já existe uma atualização do Mercado Livre em andamento"
           )

    assert File.read!(ctx.launches) == "launched\n"
    assert length(Registry.lookup(CashLens.MercadoLivre.Registry, user.id)) == 1

    # A second tab of the same user is refused too, and sees the running state.
    {:ok, other, _html} = live(conn, ~p"/imports")
    await(other, "#ml-login-prompt")
    assert has_element?(other, "#ml-progress-log", "Navegando para o Mercado Livre...")
    other |> element("#ml-start-button") |> render_click()
    assert has_element?(other, "#ml-refused")
    assert File.read!(ctx.launches) == "launched\n"

    view |> element("#ml-dismiss-refused") |> render_click()
    refute has_element?(view, "#ml-refused")

    File.touch!(ctx.gate)
    finish(view, "#ml-result")
    await(other, "#ml-result")
  end

  test "shows failure on non-zero exit without importing", %{conn: conn, user: user} = ctx do
    use_scraper(ctx, exit: 1)
    # The order file is already there: only the exit status stops the import.
    File.cp!(ctx.source, ctx.out)

    view = start(conn)
    log_in(view, ctx)
    finish(view, "#ml-error")

    assert has_element?(view, "#ml-error", "código de saída 1")
    assert has_element?(view, "#ml-error", "Nenhuma importação foi executada")
    refute has_element?(view, "#ml-result")
    assert has_element?(view, "#ml-progress-log", "Extraindo dados da página 1...")

    assert count(Transaction, user) == 0
    assert count(Account, user) == 0
  end

  test "describes a run that could not import the order file", %{conn: conn} = ctx do
    cases = [
      {~s(echo '{"not": "a list"}' > "#{ctx.out}"), "não é uma lista de pedidos JSON"},
      {"rm -f \"#{ctx.out}\"", "Não foi possível ler o arquivo de pedidos"}
    ]

    for {script, message} <- cases do
      Application.put_env(:cash_lens, @runner_env,
        command: {"/bin/sh", ["-c", script]},
        cd: ctx.dir,
        order_file: ctx.out
      )

      view = start(conn)
      finish(view, "#ml-error")
      assert has_element?(view, "#ml-error", message)
    end
  end

  test "describes a scraper that could not be started", %{conn: conn} = ctx do
    Application.put_env(:cash_lens, @runner_env,
      command: {"no-such-scraper-binary", []},
      cd: ctx.dir,
      order_file: ctx.out
    )

    view = start(conn)
    finish(view, "#ml-error")
    assert has_element?(view, "#ml-error", "Não foi possível iniciar o scraper")
  end

  test "every run failure has a description" do
    alias CashLensWeb.ImportLive.MercadoLivreCard

    assert MercadoLivreCard.error_message(:spawn_failed) == "Não foi possível iniciar o scraper."
    assert MercadoLivreCard.error_message(:not_started) == "Não foi possível iniciar o scraper."
    assert MercadoLivreCard.error_message(:unexpected) =~ "Erro inesperado"
    assert MercadoLivreCard.error_message(:invalid_json) =~ "não é uma lista de pedidos JSON"
  end

  test "imports only for the logged-in user", %{conn: conn, user: user_a} = ctx do
    %{b: user_b} = Tenancy.cross_tenant()

    Tenancy.acting_as(user_b, fn ->
      AccountsFixtures.account_fixture(%{user: user_b, name: "Conta B"})
    end)

    before_b =
      Tenancy.acting_as(user_b, fn -> {count(Account, user_b), count(Transaction, user_b)} end)

    view = start(conn)
    log_in(view, ctx)
    finish(view, "#ml-result")

    assert count(Transaction, user_a) == 2

    assert Tenancy.acting_as(user_b, fn ->
             {count(Account, user_b), count(Transaction, user_b)}
           end) == before_b
  end
end
