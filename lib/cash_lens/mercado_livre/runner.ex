defmodule CashLens.MercadoLivre.Runner do
  @moduledoc """
  Runs the Mercado Livre refresh for one user off the caller's process: the
  write-only Playwright scraper (`assets/scrapers/mercado_livre_orders.js`) as
  an external OS process on the machine running the server, then
  `CashLens.MercadoLivre.import_orders/3` on the file it wrote.

  Each run is a child of `CashLens.MercadoLivre.TaskSupervisor`, not linked to
  the caller, and registers itself in `CashLens.MercadoLivre.Registry` under
  the user id, so a user has at most one run at a time. Everything the run does
  is broadcast on `topic/1` as `{:mercado_livre, event}`:

    * `{:line, line}` — one line of scraper output (stderr merged into stdout);
    * `{:status, :awaiting_login | :scraping}` — the scraper warned that it is
      waiting for the login in its browser window, or reported that the
      purchases list loaded (it goes on by itself; nothing is sent to it);
    * `{:finished, result}` — the last event. `result` is the import's
      `{:ok, %{imported, existing, skipped, account_created}}`, its
      `{:error, reason}`, `{:error, {:exit_status, status}}` for a scraper that
      exited non-zero (nothing is imported then), `{:error, :command_not_found}`
      or `{:error, :spawn_failed}` when the scraper could not be started, or
      `{:error, :unexpected}` when the import crashed.

  The command, its working directory, the order file and the import options
  come from `config :cash_lens, #{inspect(__MODULE__)}` (`:command` as
  `{executable, args}`, `:cd`, `:order_file`, `:import_opts`), overridden by
  the options given to `start/2`.
  """

  require Logger

  alias CashLens.MercadoLivre
  alias CashLens.Repo
  alias CashLens.Users.User

  @supervisor CashLens.MercadoLivre.TaskSupervisor
  @registry CashLens.MercadoLivre.Registry
  @pubsub CashLens.PubSub

  # Lines of `assets/scrapers/mercado_livre_orders.js` (CL-103): the scraper
  # waits for the login by itself and says when it starts and stops waiting.
  @login_wait "aguardando login no navegador"
  @list_loaded "Lista de compras carregada."
  @max_line_bytes 8192
  # The run keeps the newest lines only, for a screen that (re)connects mid-run.
  @max_lines 1000
  @reply_timeout 5000

  @doc """
  Starts a run for `user`. Returns `{:ok, pid}`, or `{:error, :already_running}`
  without spawning anything when the user already has one.
  """
  def start(%User{} = user, opts \\ []) do
    config = config(opts)
    caller = self()
    ref = make_ref()

    {:ok, pid} =
      Task.Supervisor.start_child(@supervisor, fn -> run(user, config, caller, ref) end)

    monitor = Process.monitor(pid)

    receive do
      {^ref, reply} ->
        Process.demonitor(monitor, [:flush])
        if reply == :started, do: {:ok, pid}, else: {:error, reply}

      {:DOWN, ^monitor, :process, ^pid, _reason} ->
        {:error, :not_started}
    end
  end

  @doc "The status and output lines (oldest first) of `user`'s run, or `nil`."
  def snapshot(%User{} = user) do
    case request(user, :snapshot) do
      {:error, :not_running} -> nil
      snapshot -> snapshot
    end
  end

  @doc "Whether `user` has a run in flight."
  def running?(%User{} = user), do: whereis(user) != nil

  @doc "The PubSub topic a user's run events are broadcast on."
  def topic(user_id), do: "mercado_livre:#{user_id}"

  @doc "Subscribes the caller to the events of `user`'s runs."
  def subscribe(%User{id: user_id}), do: Phoenix.PubSub.subscribe(@pubsub, topic(user_id))

  defp whereis(%User{id: user_id}) do
    case Registry.lookup(@registry, user_id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  defp request(user, message) do
    case whereis(user) do
      nil ->
        {:error, :not_running}

      pid ->
        ref = make_ref()
        send(pid, {message, self(), ref})

        receive do
          {^ref, reply} -> reply
        after
          @reply_timeout -> {:error, :not_running}
        end
    end
  end

  defp config(opts) do
    root = File.cwd!()

    [
      command: {"node", ["scrapers/mercado_livre_orders.js"]},
      cd: Path.join(root, "assets"),
      order_file: Path.join(root, "statements/mercado_livre_compras.json"),
      import_opts: []
    ]
    |> Keyword.merge(Application.get_env(:cash_lens, __MODULE__, []))
    |> Keyword.merge(opts)
    |> Map.new()
  end

  defp run(user, config, caller, ref) do
    case Registry.register(@registry, user.id, nil) do
      {:ok, _owner} ->
        send(caller, {ref, :started})
        result = scrape_and_import(user, config)
        # Unregistered before the broadcast, so whoever gets the result and
        # asks `running?/1` right away already sees no run.
        Registry.unregister(@registry, user.id)
        broadcast(user, {:finished, result})

      {:error, {:already_registered, _pid}} ->
        send(caller, {ref, :already_running})
    end
  end

  defp scrape_and_import(user, config) do
    with {:ok, port} <- open_port(config),
         0 <- loop(new_state(user, port)) do
      Repo.with_user(user.id, fn -> import_orders(user, config) end)
    else
      {:error, _reason} = error -> error
      status when is_integer(status) -> {:error, {:exit_status, status}}
    end
  end

  defp new_state(user, port) do
    %{
      user: user,
      port: port,
      monitor: Port.monitor(port),
      status: :scraping,
      exit_status: nil,
      lines: [],
      partial: ""
    }
  end

  defp open_port(%{command: {command, args}, cd: cd}) do
    executable = System.find_executable(command)

    cond do
      is_nil(executable) ->
        {:error, :command_not_found}

      # The spawn itself does not fail on a missing directory: the child just
      # exits non-zero, which would read as a scraper failure.
      not File.dir?(cd) ->
        {:error, :spawn_failed}

      true ->
        {:ok,
         Port.open({:spawn_executable, executable}, [
           :binary,
           :exit_status,
           :stderr_to_stdout,
           :use_stdio,
           :hide,
           {:line, @max_line_bytes},
           {:args, args},
           {:cd, cd}
         ])}
    end
  end

  # Returns the scraper's exit status once its port is closed. The status can
  # arrive before the last, unterminated output line; the port's `:DOWN` comes
  # after every message the port sent.
  defp loop(%{port: port, monitor: monitor} = state) do
    receive do
      {^port, {:data, {:eol, chunk}}} ->
        state |> line(state.partial <> chunk) |> Map.put(:partial, "") |> loop()

      {^port, {:data, {:noeol, chunk}}} ->
        loop(%{state | partial: state.partial <> chunk})

      {^port, {:exit_status, status}} ->
        loop(%{state | exit_status: status})

      {:DOWN, ^monitor, :port, ^port, _reason} ->
        if state.partial != "", do: line(state, state.partial)
        state.exit_status

      {:snapshot, from, ref} ->
        send(from, {ref, %{status: state.status, lines: Enum.reverse(state.lines)}})
        loop(state)
    end
  end

  defp line(state, line) do
    broadcast(state.user, {:line, line})
    state = %{state | lines: Enum.take([line | state.lines], @max_lines)}

    cond do
      String.contains?(line, @login_wait) -> status(state, :awaiting_login)
      String.contains?(line, @list_loaded) -> status(state, :scraping)
      true -> state
    end
  end

  defp status(%{status: status} = state, status), do: state

  defp status(state, status) do
    broadcast(state.user, {:status, status})
    %{state | status: status}
  end

  # Like the assistant runner, only the user id and the kind of crash are
  # logged: an exception message may hold order titles or amounts.
  defp import_orders(user, config) do
    MercadoLivre.import_orders(user, config.order_file, config.import_opts)
  rescue
    exception ->
      Logger.error(
        "mercado livre import for user #{user.id} raised #{inspect(exception.__struct__)}"
      )

      {:error, :unexpected}
  end

  defp broadcast(%User{id: user_id}, event),
    do: Phoenix.PubSub.broadcast(@pubsub, topic(user_id), {:mercado_livre, event})
end
