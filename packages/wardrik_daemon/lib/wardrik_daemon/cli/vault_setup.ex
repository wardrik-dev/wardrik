defmodule WardrikDaemon.CLI.VaultSetup do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.EnvFile
  alias WardrikDaemon.RequiredSecrets
  alias WardrikDaemon.RequiredSecrets.Secret

  @owner "deployment"
  @purposes ~w(api_key client_secret header signing_secret)

  @doc "Returns the commands that find and seal the secrets the deployment needs."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "vault setup",
        group: "Vault",
        switches: [check: :boolean],
        summary: "ask for each secret the deployment needs that nothing holds",
        details: [
          "It reads config.yaml, agents/ and policies/ to find the secrets the deployment needs:",
          "each ${NAME} in config.yaml, the API key of each model provider, and BRAVE_API_KEY for",
          "web_search. It skips a secret that the vault or the env file already holds.",
          "If a missing secret is set in this shell's environment, it seals that value without",
          "asking. At a terminal, it asks for each other secret and hides what you type.",
          "Press Enter to skip a secret. --check lists the missing secrets without asking.",
          "It seals each secret for the deployment."
        ],
        run: &set_up/3
      },
      %Command{
        name: "vault import",
        group: "Vault",
        arguments: "FILE",
        switches: [all: :boolean, for: :string],
        count: 1,
        summary: "seal the secrets an env file sets",
        details: [
          "It seals each variable in FILE that the deployment needs, for the purpose it's needed for.",
          "--all seals every variable in FILE. A variable the deployment doesn't need is sealed",
          "--for api_key unless you give another purpose. It seals each secret for the deployment.",
          "It doesn't change FILE. The daemon reads its environment and the env file before the",
          "vault, so remove each sealed variable from them."
        ],
        run: &import_file/3
      }
    ]
  end

  defp set_up([], flags, cx) do
    with {:ok, held} <- list_held(cx) do
      cx.dirs
      |> RequiredSecrets.list()
      |> Enum.reject(&(&1.name in held))
      |> seal_missing(flags, cx)
    end
  end

  defp list_held(cx) do
    saved =
      cx.dirs.env_file
      |> EnvFile.load(%{})
      |> Map.keys()

    with {:ok, %{"secrets" => secrets}} <- Context.call(cx, "secrets.list", %{"owner" => @owner}),
         do: {:ok, Enum.map(secrets, & &1["name"]) ++ saved}
  end

  defp seal_missing([], _flags, cx),
    do:
      Context.report_done(
        cx,
        %{"missing" => []},
        "The vault holds every secret the deployment needs."
      )

  defp seal_missing(missing, %{check: true}, cx) do
    answer = %{"missing" => Enum.map(missing, &encode/1)}

    Context.show(cx, answer, fn _answer ->
      Enum.each(missing, &describe(cx, &1))
      Context.puts(cx, "Seal them with #{cx.program} vault setup.")
    end)
  end

  defp seal_missing(missing, _flags, cx) do
    results = Enum.map(missing, &ask_secret(&1, cx))

    with :ok <- check_sealed(results) do
      sealed = for {:sealed, secret} <- results, do: secret
      skipped = for {:skipped, secret} <- results, do: secret

      answer = %{
        "sealed" => Enum.map(sealed, & &1.name),
        "skipped" => Enum.map(skipped, & &1.name)
      }

      Context.show(cx, answer, fn _answer -> say_next(cx, sealed, skipped) end)
    end
  end

  defp ask_secret(secret, cx) do
    describe(cx, secret)

    case read_value(secret, cx) do
      nil -> {:skipped, secret}
      value -> seal(cx, secret, value)
    end
  end

  defp read_value(%Secret{name: name}, cx) do
    cond do
      Map.has_key?(cx.env, name) ->
        Context.puts(cx, "#{name} is set here, so it's sealed in the vault for the daemon.")
        cx.env[name]

      cx.terminal.input? ->
        Terminal.secret(cx.terminal, "#{name}, not shown as you type, or Enter to skip: ")

      true ->
        nil
    end
  end

  defp seal(cx, secret, value) do
    input = %{
      "owner" => @owner,
      "name" => secret.name,
      "value" => value,
      "purpose" => secret.purpose
    }

    case Context.call(cx, "secrets.put", input) do
      {:ok, _answer} -> say_sealed(cx, secret)
      {:error, why} -> {:error, "#{secret.name} wasn't sealed: #{why}"}
    end
  end

  defp say_sealed(%{json?: true}, secret), do: {:sealed, secret}

  defp say_sealed(cx, secret) do
    Context.puts(cx, "Sealed #{secret.name}.\n")
    {:sealed, secret}
  end

  defp check_sealed(results) do
    case Enum.find(results, &match?({:error, _why}, &1)) do
      nil -> :ok
      error -> error
    end
  end

  defp say_next(cx, sealed, skipped) do
    if Enum.any?(sealed, &read_at_start?/1),
      do: Context.puts(cx, "The daemon reads config.yaml's secrets as it starts. Restart it.")

    unless skipped == [] do
      names = Enum.map_join(skipped, ", ", & &1.name)
      Context.puts(cx, "Skipped #{names}. Run #{cx.program} vault setup again to seal them.")
    end
  end

  defp read_at_start?(%Secret{uses: uses}),
    do: Enum.any?(uses, &String.starts_with?(&1, "config.yaml"))

  defp describe(%{json?: true}, _secret), do: :ok

  defp describe(cx, secret) do
    title = Owl.Data.tag("#{secret.name}, for #{secret.purpose}", :cyan)
    uses = Enum.join(secret.uses, "; ")

    Context.puts(cx, title)
    Context.puts(cx, "  " <> secret.ask)
    if secret.link, do: Context.puts(cx, "  Get one at #{secret.link}")
    Context.puts(cx, "  Needed by #{uses}.")
  end

  defp encode(%Secret{} = secret),
    do: %{
      "name" => secret.name,
      "purpose" => secret.purpose,
      "ask" => secret.ask,
      "link" => secret.link,
      "uses" => secret.uses
    }

  defp import_file([path], flags, cx) do
    if File.regular?(path),
      do: seal_file(path, flags, cx),
      else: {:error, "There's no file at #{path}."}
  end

  defp seal_file(path, flags, cx) do
    purposes =
      cx.dirs
      |> RequiredSecrets.list()
      |> Map.new(&{&1.name, &1.purpose})

    variables =
      path
      |> EnvFile.load(%{})
      |> choose_variables(purposes, flags)

    with {:ok, purpose} <- read_purpose(flags),
         :ok <- check_chosen(variables, path),
         :ok <- seal_variables(cx, variables, purposes, purpose) do
      names =
        variables
        |> Map.keys()
        |> Enum.sort()

      listed = Enum.join(names, ", ")

      Context.report_done(
        cx,
        %{"sealed" => names},
        "Sealed #{listed}. Remove them from #{path} so the daemon reads the vault's."
      )
    end
  end

  defp choose_variables(variables, _purposes, %{all: true}), do: variables
  defp choose_variables(variables, purposes, _flags), do: Map.take(variables, Map.keys(purposes))

  defp read_purpose(%{for: purpose}) when purpose in @purposes, do: {:ok, purpose}

  defp read_purpose(%{for: purpose}),
    do: {:error, "--for is api_key, client_secret, header or signing_secret, not #{purpose}."}

  defp read_purpose(_flags), do: {:ok, "api_key"}

  defp check_chosen(variables, path) when map_size(variables) == 0,
    do:
      {:error,
       "#{path} sets none of the secrets the deployment needs. --all seals every variable it sets."}

  defp check_chosen(_variables, _path), do: :ok

  defp seal_variables(cx, variables, purposes, purpose) do
    Enum.reduce_while(variables, :ok, fn {name, value}, :ok ->
      input = %{
        "owner" => @owner,
        "name" => name,
        "value" => value,
        "purpose" => Map.get(purposes, name, purpose)
      }

      case Context.call(cx, "secrets.put", input) do
        {:ok, _answer} -> {:cont, :ok}
        {:error, why} -> {:halt, {:error, "#{name} wasn't sealed: #{why}"}}
      end
    end)
  end
end
