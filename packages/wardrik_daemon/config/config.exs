import Config

config :logger, level: if(config_env() == :test, do: :warning, else: :info)

# Outgoing connections try IPv6 first, then IPv4, so the daemon reaches hosts that have only an
# IPv6 address, such as the private addresses on Fly.io. The BEAM uses IPv4 alone by default.
config :req, :default_options, inet6: true

# Connections for agents' model calls: 64 per provider host, where ReqLLM keeps 8 by default.
config :req_llm, :finch,
  pools: %{
    default: [protocols: [:http1], size: 64, count: 1, conn_opts: [transport_opts: [inet6: true]]]
  }

# Local, fine-tuned and endpoint models are often missing from ReqLLM's catalog, which would
# otherwise print a warning with a stack trace on every call to one.
config :req_llm, warn_unverified_models: false
