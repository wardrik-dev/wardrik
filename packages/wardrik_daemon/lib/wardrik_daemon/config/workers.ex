defmodule WardrikDaemon.Config.Workers do
  @options [
    url: [
      type: {:custom, Wardrik.Workers.Endpoint, :check_url, []},
      required: true,
      doc:
        "Where the app serves its tools. `https`, or `http` at a host that `Wardrik.HTTPHosts` allows."
    ],
    secret: [
      type: {:or, [:string, {:list, :string}]},
      required: true,
      doc:
        "The name of the vault secret that signs each request, or a list of names while one rotates."
    ],
    subject: [
      type: {:custom, __MODULE__, :check_subject, []},
      doc: "Who the worker is, in a token's subject format: `app:ORG` or `user:ORG/@NAME`."
    ]
  ]

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  Reads `config.yaml`'s `workers`: tool workers that an app serves at a URL.

      workers:
        shop:
          url: https://shop.example.com/wardrik/tools
          secret: SHOP_WORKER_SECRET
          subject: app:acme

    * The daemon posts each `tools/list` and `tools/call` to `url`, signed with the vault secret
      that `secret` names. See `Wardrik.Workers.Endpoint`.
    * `secret` names a secret in the deployment's vault. `wardrik vault put SHOP_WORKER_SECRET
      --for signing_secret` seals it. The name isn't the secret's value. List two names, such as
      `[SHOP_NEW, SHOP_OLD]`, to sign with both while you rotate.
    * `subject` says who the worker is. A token with that subject would get the same scope. The
      subject is the app of the deployment's org, `app:ORG`, unless set. An app's worker serves
      the agents of the people in its org, and gets each person by the ID the app gives them.
      See `WardrikDaemon.Authenticator`.
    * `url` may use plain `http` at a private or loopback address, at a host that ends in `.svc`
      or `.cluster.local`, or at a host that the top-level `http_hosts` names. Any other `http`
      URL is refused, with a message that names `http_hosts`.
    * `wardrik reload` reads the section again, and has each worker list its tools again. A worker
      can't be added while the daemon runs any other way.

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  alias WardrikDaemon.Config.Options

  @typedoc "One worker: its `url`, the vault names of its `secrets`, and its `subject`."
  @type entry() :: [url: String.t(), secrets: [String.t(), ...], subject: String.t()]

  @doc """
  Returns the workers `section` names, each with its subject, `app:ORG` for `org` unless set, or
  the key that doesn't read. A `url` on plain `http` must be at a host that `http_hosts` allows.
  """
  @spec read(map(), String.t(), [String.t()]) ::
          {:ok, [{String.t(), entry()}]} | {:error, String.t()}
  def read(section, org, http_hosts),
    do: Options.each(section, &read_worker(&1, &2, org, http_hosts))

  defp read_worker(name, worker, org, http_hosts) when is_map(worker) do
    path = "workers.#{name}"

    with {:ok, opts} <- Options.validate(worker, @options, path),
         {:ok, _url} <- check_http_host(path, opts[:url], http_hosts) do
      secrets = List.wrap(opts[:secret])
      subject = Keyword.get(opts, :subject, "app:" <> org)
      {:ok, [url: opts[:url], secrets: secrets, subject: subject]}
    end
  end

  defp read_worker(name, _worker, _org, _http_hosts),
    do: {:error, "workers.#{name}: is a worker's keys, with a url and a secret"}

  defp check_http_host(path, url, http_hosts) do
    case Wardrik.HTTPHosts.check(url, http_hosts) do
      {:ok, url} -> {:ok, url}
      {:error, message} -> {:error, "#{path}.url: #{message}"}
    end
  end

  @doc false
  @spec check_subject(term()) :: {:ok, String.t()} | {:error, String.t()}
  def check_subject("app:" <> org = subject) when org != "", do: {:ok, subject}
  def check_subject("user:" <> user = subject) when user != "", do: {:ok, subject}

  def check_subject(subject),
    do: {:error, "is app:ORG or user:ORG/@NAME, not #{inspect(subject)}"}
end
