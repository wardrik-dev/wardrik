import Config

config :logger, level: if(config_env() == :test, do: :warning, else: :info)

# The library that runs agents as processes logs each step of its own start and of each agent's.
# People who read the daemon's log need only its warnings.
config :logger,
  compile_time_purge_matching: [[application: :durable_server, level_lower_than: :warning]]

# The dashboard takes its settings when it starts. Without this entry, Phoenix warns about them.
config :wardrik_daemon, WardrikDaemon.Web.Endpoint, []

# Outgoing connections try IPv6 first, then IPv4, so the daemon reaches hosts that have only an
# IPv6 address. Connections use IPv4 alone by default.
config :req, :default_options, inet6: true

# The most connections to one provider host. They open as calls need them, and
# `models.gateway.max_per_provider` sets how many calls run at once.
config :req_llm, :finch,
  pools: %{
    default: [
      protocols: [:http1],
      size: 1024,
      count: 1,
      conn_opts: [transport_opts: [inet6: true]]
    ]
  }

# Local, fine-tuned and endpoint models are often missing from ReqLLM's catalog, which would
# otherwise print a warning with a stack trace on every call to one.
config :req_llm, warn_unverified_models: false

# Spans for agents' turns and steps take the IDs that the turn's traceparent publishes.
config :opentelemetry, id_generator: WardrikDaemon.OpenTelemetry.IDs

if config_env() == :test do
  config :opentelemetry, processors: [{:otel_simple_processor, %{}}]
end
