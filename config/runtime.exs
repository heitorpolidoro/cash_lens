import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/cash_lens start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :cash_lens, CashLensWeb.Endpoint, server: true
end

config :cash_lens, CashLensWeb.Endpoint,
  http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# ## Assistant (Anthropic Messages API)
#
# Read in every environment: the app runs locally from `.env`. A missing or
# blank key is not an error; it leaves the config.exs default (nil) in place and
# the client reports itself disabled.
anthropic_api_key = System.get_env("ANTHROPIC_API_KEY", "") |> String.trim()

anthropic_model =
  case System.get_env("ANTHROPIC_MODEL", "") |> String.trim() do
    "" -> "claude-opus-5-5"
    model -> model
  end

config :cash_lens, CashLens.Assistant.AnthropicClient, model: anthropic_model

if anthropic_api_key != "" do
  config :cash_lens, CashLens.Assistant.AnthropicClient, api_key: anthropic_api_key
end

if config_env() == :prod do
  # Two database roles (docs/security.md): the runtime Repo connects as the
  # unprivileged `cash_lens_app` role (DATABASE_URL); migrations, role
  # provisioning and backups use the owner (MIGRATION_DATABASE_URL).
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      It must connect as the unprivileged app role (cash_lens_app).
      For example: ecto://cash_lens_app:PASS@HOST/DATABASE
      """

  migration_database_url =
    System.get_env("MIGRATION_DATABASE_URL") ||
      raise """
      environment variable MIGRATION_DATABASE_URL is missing.
      It must connect as the owner role that runs migrations.
      For example: ecto://OWNER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  # TLS to the database is always on and always verified: the certificate chain
  # against DATABASE_CA_CERT_PATH (falling back to the system CA store) and the
  # host name against the DB host. There is deliberately no switch to turn it off.
  ssl_opts = fn url ->
    host = URI.parse(url).host || raise "database URL has no host: #{inspect(url)}"

    ca =
      case System.get_env("DATABASE_CA_CERT_PATH") do
        path when is_binary(path) and path != "" -> [cacertfile: path]
        _ -> [cacerts: :public_key.cacerts_get()]
      end

    [
      verify: :verify_peer,
      server_name_indication: String.to_charlist(host),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ] ++ ca
  end

  config :cash_lens, CashLens.Repo,
    ssl: true,
    ssl_opts: ssl_opts.(database_url),
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    # For machines with several cores, consider starting multiple pools of `pool_size`
    # pool_count: 4,
    socket_options: maybe_ipv6

  config :cash_lens, CashLens.MigrationRepo,
    ssl: true,
    ssl_opts: ssl_opts.(migration_database_url),
    url: migration_database_url,
    priv: "priv/repo",
    pool_size: 2,
    socket_options: maybe_ipv6

  # The secret key base is used to sign/encrypt cookies and other secrets.
  # A default value is used in config/dev.exs and config/test.exs but you
  # want to use a different value for prod and you most likely don't want
  # to check this value into version control, so we use an environment
  # variable instead.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  # The websocket accepts connections from the production host only.
  config :cash_lens, CashLensWeb.Endpoint, check_origin: ["https://#{host}"]

  config :cash_lens, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :cash_lens, CashLensWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      # Enable IPv6 and bind on all interfaces.
      # Set it to  {0, 0, 0, 0, 0, 0, 0, 1} for local network only access.
      # See the documentation on https://hexdocs.pm/bandit/Bandit.html#t:options/0
      # for details about using IPv6 vs IPv4 and loopback vs public addresses.
      ip: {0, 0, 0, 0, 0, 0, 0, 0}
    ],
    secret_key_base: secret_key_base

  # ## SSL Support
  #
  # To get SSL working, you will need to add the `https` key
  # to your endpoint configuration:
  #
  #     config :cash_lens, CashLensWeb.Endpoint,
  #       https: [
  #         ...,
  #         port: 443,
  #         cipher_suite: :strong,
  #         keyfile: System.get_env("SOME_APP_SSL_KEY_PATH"),
  #         certfile: System.get_env("SOME_APP_SSL_CERT_PATH")
  #       ]
  #
  # The `cipher_suite` is set to `:strong` to support only the
  # latest and more secure SSL ciphers. This means old browsers
  # and clients may not be supported. You can set it to
  # `:compatible` for wider support.
  #
  # `:keyfile` and `:certfile` expect an absolute path to the key
  # and cert in disk or a relative path inside priv, for example
  # "priv/ssl/server.key". For all supported SSL configuration
  # options, see https://hexdocs.pm/plug/Plug.SSL.html#configure/1
  #
  # We also recommend setting `force_ssl` in your config/prod.exs,
  # ensuring no data is ever sent via http, always redirecting to https:
  #
  #     config :cash_lens, CashLensWeb.Endpoint,
  #       force_ssl: [hsts: true]
  #
  # Check `Plug.SSL` for all available options in `force_ssl`.

  # ## Error tracking
  #
  # Unhandled errors are reported to Sentry only when SENTRY_DSN is set.
  if dsn = System.get_env("SENTRY_DSN") do
    config :sentry,
      dsn: dsn,
      environment_name: :prod,
      enable_source_code_context: false
  end

  # ## Mailer
  #
  # Production mail goes through Mailgun's API (Swoosh.ApiClient.Req is set in
  # config/prod.exs). The keys are required: without them confirmation and
  # password-reset emails could not be delivered.
  mail_from = System.get_env("MAIL_FROM") || "noreply@#{host}"
  config :cash_lens, :mail_from, {"CashLens", mail_from}

  config :cash_lens, CashLens.Mailer,
    adapter: Swoosh.Adapters.Mailgun,
    api_key:
      System.get_env("MAILGUN_API_KEY") ||
        raise("environment variable MAILGUN_API_KEY is missing."),
    domain:
      System.get_env("MAILGUN_DOMAIN") ||
        raise("environment variable MAILGUN_DOMAIN is missing.")
end
