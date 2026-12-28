defmodule WardrikDaemon.Doctor.Workers do
  @moduledoc false

  alias WardrikDaemon.Client
  alias WardrikDaemon.CLIToken
  alias WardrikDaemon.Dirs

  @doc """
  Checks each worker in `config.yaml`'s `workers` by listing its tools, signed with its secrets.

    1. With `:vault`, the deployment's secrets, the check signs itself.
    2. Without it, the check asks the running daemon, which reads the vault. `wardrik doctor`
       runs the check this way. With no daemon running, it says why the tools aren't listed.
  """
  @spec check([{String.t(), keyword()}], Dirs.t(), keyword()) :: [WardrikDaemon.Doctor.check()]
  def check([], _dirs, _opts), do: []

  def check(workers, dirs, opts) do
    case Keyword.fetch(opts, :vault) do
      {:ok, vault} -> Enum.map(workers, &check_worker(&1, vault))
      :error -> ask_daemon(workers, dirs, Keyword.get(opts, :req_options, []))
    end
  end

  defp check_worker({name, opts}, vault) do
    label = "worker #{name}"
    read = Enum.map(opts[:secrets], &{&1, vault.(&1)})

    case for({secret, :error} <- read, do: secret) do
      [] -> list_tools(label, opts[:url], for({_secret, {:ok, value}} <- read, do: value))
      missing -> {:fail, label, describe_missing(missing)}
    end
  end

  defp list_tools(label, url, secrets) do
    %URI{host: host, port: port} = URI.parse(url)

    case Wardrik.Workers.Endpoint.list_tools(url, secrets) do
      {:ok, tools} -> {:ok, label, describe_tools(tools, "#{host}:#{port}")}
      {:error, why} -> {:fail, label, "doesn't list its tools at #{host}:#{port}: #{why}"}
    end
  end

  defp describe_tools([], at), do: "lists no tools at #{at}"

  defp describe_tools(tools, at) do
    names = Enum.map_join(tools, ", ", fn tool -> to_string(tool["name"]) end)
    "lists #{WardrikDaemon.Doctor.pluralize(length(tools), "tool")} at #{at}: #{names}"
  end

  defp describe_missing(missing) do
    commands = Enum.map_join(missing, " and ", &"`wardrik vault put #{&1} --for signing_secret`")
    "the vault doesn't hold its secret, so its requests aren't signed. Seal it with #{commands}"
  end

  defp ask_daemon(workers, dirs, req_options) do
    path = Dirs.data_home(dirs, "cli_token")

    with {:ok, %{url: url, secret: secret}} <- CLIToken.read(path),
         client = %Client{url: url, secret: secret, req_options: req_options},
         {:ok, %{"checks" => checks}} <- Client.run(client, "health.check", %{}) do
      for %{"name" => "worker " <> _name = name, "status" => status, "found" => found} <- checks,
          do: {String.to_existing_atom(status), name, found}
    else
      _unreached -> Enum.map(workers, &describe_unchecked/1)
    end
  end

  defp describe_unchecked({name, _opts}),
    do:
      {:warn, "worker #{name}",
       "isn't listed: its requests are signed with a secret in the vault, which only the running daemon reads"}
end
