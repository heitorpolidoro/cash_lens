defmodule CashLens.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  alias CashLens.Workers.RefreshExchangeRatesWorker

  @impl true
  def start(_type, _args) do
    # Reports logged errors to Sentry; a no-op while no DSN is configured.
    :logger.add_handler(:sentry_handler, Sentry.LoggerHandler, %{
      config: %{metadata: [:request_id]}
    })

    children =
      migration_repo() ++
        [
          CashLensWeb.Telemetry,
          CashLens.Repo,
          CashLensWeb.Plugs.RateLimit.Store,
          {DNSCluster, query: Application.get_env(:cash_lens, :dns_cluster_query) || :ignore},
          {Phoenix.PubSub, name: CashLens.PubSub},
          {Oban, Application.fetch_env!(:cash_lens, Oban)},
          # Assistant requests run here, off the LiveView (CL-72); the Registry
          # tells a reloaded panel whether a reply is still on its way.
          {Task.Supervisor, name: CashLens.Assistant.TaskSupervisor},
          {Registry, keys: :unique, name: CashLens.Assistant.Registry},
          # Mercado Livre refreshes started from /imports (CL-92): one run per
          # user, registered under the user id.
          {Task.Supervisor, name: CashLens.MercadoLivre.TaskSupervisor},
          {Registry, keys: :unique, name: CashLens.MercadoLivre.Registry},
          # Start a worker by calling: CashLens.Worker.start_link(arg)
          # {CashLens.Worker, arg},
          # Start to serve requests, typically the last entry
          CashLensWeb.Endpoint
        ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: CashLens.Supervisor]

    with {:ok, _pid} = started <- Supervisor.start_link(children, opts) do
      enqueue_boot_jobs()
      started
    end
  end

  @doc """
  Jobs queued once the tree is up: an exchange-rate refresh (CL-112) when
  `:refresh_exchange_rates_on_boot` is true (false in test).
  """
  def enqueue_boot_jobs do
    if Application.get_env(:cash_lens, :refresh_exchange_rates_on_boot, false) do
      RefreshExchangeRatesWorker.enqueue()
    end

    :ok
  end

  # The owner repo is only needed at runtime by the schema tests.
  defp migration_repo do
    if Application.get_env(:cash_lens, :start_migration_repo, false),
      do: [CashLens.MigrationRepo],
      else: []
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CashLensWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
