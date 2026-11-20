import Config

# Two database roles (see docs/security.md): the runtime Repo connects as the
# unprivileged `cash_lens_app` role; migrations and role provisioning connect as
# the owner (DATABASE_USER). `mix cash_lens.db.provision` creates the app role.
db_host = System.get_env("DATABASE_HOST") || "localhost"
db_port = String.to_integer(System.get_env("DATABASE_PORT") || "5432")
db_name = System.get_env("DATABASE_NAME") || "cash_lens"

# Per-query SQL logging is opt-in: with it on, every query (RLS BEGIN/set_config/
# COMMIT included) is printed with its stacktrace, which floods the ./run terminal.
# CASH_LENS_SQL_LOG=1 (or true) restores it; request logs are unaffected.
sql_log? = System.get_env("CASH_LENS_SQL_LOG") in ["1", "true"]

config :cash_lens, CashLens.Repo,
  username: System.get_env("DATABASE_APP_USER") || "cash_lens_app",
  password: System.get_env("DATABASE_APP_PASSWORD") || "cash_lens_app",
  hostname: db_host,
  port: db_port,
  database: db_name,
  log: if(sql_log?, do: :debug, else: false),
  stacktrace: sql_log?,
  show_sensitive_data_on_connection_error: true,
  pool_size: 10

config :cash_lens, CashLens.MigrationRepo,
  username: System.get_env("DATABASE_USER") || "postgres",
  password: System.get_env("DATABASE_PASSWORD") || "postgres",
  hostname: db_host,
  port: db_port,
  database: db_name,
  priv: "priv/repo",
  pool_size: 2

# For development, we disable any cache and enable
# debugging and code reloading.
#
# The watchers configuration can be used to run external
# watchers to your application. For example, we can use it
# to bundle .js and .css sources.
config :cash_lens, CashLensWeb.Endpoint,
  # Binding to loopback ipv4 address prevents access from other machines.
  # Change to `ip: {0, 0, 0, 0}` to allow access from other machines.
  http: [ip: {0, 0, 0, 0}, port: String.to_integer(System.get_env("PORT") || "4444")],
  check_origin: false,
  code_reloader: true,
  debug_errors: true,
  secret_key_base:
    System.get_env("SECRET_KEY_BASE") ||
      "dev_change_me_secret_key_base_must_be_at_least_64_bytes_long_to_pass_plug_validation",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:cash_lens, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:cash_lens, ~w(--watch)]}
  ],
  # Watchman is not installed in the Docker container, use the polling watcher
  reloadable_compilers: [:phoenix, :elixir],
  live_reload: [
    patterns: [
      # Static assets, except user uploads
      ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
      # Gettext translations
      ~r"priv/gettext/.*\.po$",
      # Router, Controllers, LiveViews and LiveComponents
      ~r"lib/cash_lens_web/router\.ex$",
      ~r"lib/cash_lens_web/(controllers|live|components)/.*\.(ex|heex)$"
    ]
  ]

# Enable dev routes for dashboard and mailbox
config :cash_lens, dev_routes: true

# Skip the login page locally: with CASH_LENS_DEV_LOGIN_AS=<email> set, every
# visitor is signed in as that (enabled) user. Compiled in for dev only
# (CashLensWeb.Plugs.DevLoginAs).
config :cash_lens, dev_login_as: true

# Do not include metadata nor timestamps in development logs
config :logger, :default_formatter, format: "[$level] $message\n"

# Force the file system watcher to use the default instead of watchman
config :file_system, :backend, :fs_inotify

# Set a higher stacktrace during development. Avoid configuring such
# in production as building large stacktraces may be expensive.
config :phoenix, :stacktrace_depth, 20

# Initialize plugs at runtime for faster development compilation
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  # Include debug annotations and locations in rendered markup.
  # Changing this configuration will require mix clean and a full recompile.
  debug_heex_annotations: true,
  debug_attributes: true,
  # Enable helpful, but potentially expensive runtime checks
  enable_expensive_runtime_checks: true

# Disable swoosh api client as it is only required for production adapters.
config :swoosh, :api_client, false

# Disable Telemetry ConsoleReporter in development to avoid query spam
config :cash_lens, start_console_reporter: false
