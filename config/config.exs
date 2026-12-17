# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :cash_lens,
  ecto_repos: [CashLens.MigrationRepo],
  generators: [timestamp_type: :utc_datetime, binary_id: true],
  pdf_converter: CashLens.Parsers.PDFConverter.SystemConverter,
  assistant_client: CashLens.Assistant.AnthropicClient

# Anthropic Messages API client used by the assistant. The key stays nil (the
# client is disabled) unless ANTHROPIC_API_KEY is set; config/runtime.exs reads
# it and ANTHROPIC_MODEL in every environment. The wait between retries goes
# through `:sleep` (default Process.sleep/1), which tests replace. The base URL
# (`:base_url`) defaults to https://api.anthropic.com inside the module: a URL
# literal here would trip the no-secret-literal check on this file.
config :cash_lens, CashLens.Assistant.AnthropicClient,
  api_key: nil,
  model: "claude-opus-5-5",
  receive_timeout: 120_000,
  max_rate_limit_retries: 3,
  max_unavailable_retries: 2,
  backoff_base_ms: 1_000,
  retry_after_cap_ms: 30_000,
  req_options: []

# The assistant's conversation loop: at most `max_iterations` Messages API
# requests per question, each with `max_tokens` as the reply limit.
config :cash_lens, CashLens.Assistant,
  max_iterations: 8,
  max_tokens: 4096

# The monitored statement folder used by the import screen when the operator
# has never saved one. Displayed and scanned, but only persisted on save.
config :cash_lens, :default_import_root, "~/CashLens/extratos"

# Configure the endpoint
config :cash_lens, CashLensWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: CashLensWeb.ErrorHTML, json: CashLensWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: CashLens.PubSub,
  live_view: [signing_salt: "3YNE39mv"],
  # Read by the endpoint at compile time. Salts are not secrets (they only
  # namespace key derivation from secret_key_base) but live here so they can
  # change per environment. `secure: true` is added in config/prod.exs.
  session_options: [
    store: :cookie,
    key: "_cash_lens_key",
    signing_salt: "tTS/53s7",
    encryption_salt: "kq2Zr8vXw1Lc9bNd",
    http_only: true,
    same_site: "Lax"
  ]

# Rate limits for the credential endpoints (CashLensWeb.Plugs.RateLimit).
# `trust_proxy_headers` makes the client IP come from `x-forwarded-for`; only
# enable it behind a reverse proxy (see config/prod.exs).
config :cash_lens, CashLensWeb.Plugs.RateLimit,
  login: [limit: 5, window_seconds: 60],
  register: [limit: 5, window_seconds: 3600],
  trust_proxy_headers: false

# Error tracking. The DSN is nil everywhere (even when SENTRY_DSN is exported)
# and is only set for prod in config/runtime.exs, so dev and test send nothing.
config :sentry,
  dsn: nil,
  client: Sentry.HackneyClient,
  integrations: [oban: [capture_errors: true]]

# Configure the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :cash_lens, CashLens.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  cash_lens: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.1.12",
  cash_lens: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__)
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Configure MIME types
config :mime, :types, %{
  "application/x-ofx" => ["ofx"]
}

# Configure Oban. The exchange rates (CL-112) are refreshed daily at 12:00 UTC,
# after the ECB publishes its reference rates.
config :cash_lens, Oban,
  repo: CashLens.Repo,
  plugins: [
    Oban.Plugins.Pruner,
    {Oban.Plugins.Cron, crontab: [{"0 12 * * *", CashLens.Workers.RefreshExchangeRatesWorker}]}
  ],
  queues: [default: 10, accounting: 5]

# Exchange rates (CL-112): one refresh is enqueued at boot (off in test). The
# Frankfurter base URL defaults inside CashLens.ExchangeRates.Client.
config :cash_lens, :refresh_exchange_rates_on_boot, true

config :cash_lens, CashLens.ExchangeRates.Client,
  receive_timeout: 15_000,
  req_options: []

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
