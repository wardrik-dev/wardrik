defmodule WardrikDaemon.CLI.APIs do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "APIs"
  @owner [org: :string, user: :string]

  @doc "Returns the commands on the HTTP APIs that owners save for their agents."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "api ls",
        group: @group,
        switches: @owner,
        summary: "the HTTP APIs an owner's agents call",
        run: &list/3
      },
      %Command{
        name: "api save",
        group: @group,
        arguments: "NAME",
        switches:
          [
            openapi: :string,
            discovery: :string,
            base_url: :string,
            only: :keep,
            read_only: :keep,
            scheme: :keep,
            key: :keep,
            credential: :keep
          ] ++ @owner,
        count: 1,
        summary:
          "save an API from the URL of its --openapi or --discovery description, or replace it",
        details: [
          "--base-url is where calls go. Wardrik sends secrets only there.",
          "Each --only is an operation to offer, by name or glob, such as issues_*. Without one, it",
          "offers every operation it can sign in to. Each --read-only is an operation that changes",
          "nothing, beyond GETs.",
          "Each --scheme NAME=bearer, NAME=header:HEADER or NAME=query:PARAMETER adds a scheme that",
          "the description doesn't name.",
          "Each --key SCHEME=SECRET and --credential SCHEME=APP says where a scheme's token comes",
          "from. SECRET is the owner's secret in the vault, sealed for api_key. APP is an OAuth app,",
          "and gives a token of the person the agent works for.",
          "To give an agent the API, add NAME to its tools. The HTTP API takes the other options."
        ],
        run: &save/3
      },
      %Command{
        name: "api rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove an API an owner saved",
        run: &remove/3
      }
    ]
  end

  defp list([], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org)}

    with {:ok, %{"apis" => apis} = answer} <- Context.call(cx, "apis.list", input) do
      Table.show(cx, answer,
        header: ["API", "BASE URL", "AGENTS"],
        rows: Enum.map(apis, &build_row/1),
        empty: "No APIs saved."
      )
    end
  end

  defp build_row(%{"name" => name, "base_url" => base_url, "agents" => agents}),
    do: [name, base_url, Enum.map_join(agents, ", ", & &1["name"])]

  defp save([name], flags, cx) do
    with :ok <- check_description(flags),
         {:ok, schemes} <- read_pairs(flags, :scheme),
         {:ok, schemes} <- read_schemes(schemes),
         {:ok, keys} <- read_pairs(flags, :key),
         {:ok, credentials} <- read_pairs(flags, :credential) do
      auth =
        for({scheme, secret} <- keys, do: %{"scheme" => scheme, "key" => secret}) ++
          for {scheme, app} <- credentials, do: %{"scheme" => scheme, "credential" => app}

      input =
        %{"owner" => Context.owner(cx, flags, cx.org), "name" => name}
        |> Context.put("openapi", flags[:openapi])
        |> Context.put("discovery", flags[:discovery])
        |> Context.put("base_url", flags[:base_url])
        |> Context.put("only", flags[:only])
        |> Context.put("read_only", flags[:read_only])
        |> Map.put("schemes", schemes)
        |> Map.put("auth", auth)

      put(name, input, cx)
    end
  end

  defp check_description(%{openapi: _url}), do: :ok
  defp check_description(%{discovery: _url}), do: :ok

  defp check_description(_flags),
    do: {:error, "Give the URL of the API's --openapi or --discovery description."}

  defp read_pairs(flags, switch) do
    pairs =
      flags
      |> Map.get(switch, [])
      |> Enum.map(&String.split(&1, "=", parts: 2))

    if Enum.all?(pairs, &match?([_name, _value], &1)),
      do: {:ok, Enum.map(pairs, &List.to_tuple/1)},
      else: {:error, "Give --#{switch} as NAME=VALUE."}
  end

  defp read_schemes(pairs) do
    schemes = Enum.map(pairs, &read_scheme/1)

    if :error in schemes,
      do: {:error, "Give --scheme as NAME=bearer, NAME=header:HEADER or NAME=query:PARAMETER."},
      else: {:ok, schemes}
  end

  defp read_scheme({name, "bearer"}), do: %{"name" => name, "in" => "bearer"}

  defp read_scheme({name, "header:" <> header}),
    do: %{"name" => name, "in" => "header", "parameter" => header}

  defp read_scheme({name, "query:" <> parameter}),
    do: %{"name" => name, "in" => "query", "parameter" => parameter}

  defp read_scheme(_pair), do: :error

  defp put(name, input, cx) do
    with {:ok, answer} <- Context.call(cx, "apis.put", input),
         do:
           Context.report_done(cx, answer, "Saved #{name}. Agents use it with tools: [#{name}].")
  end

  defp remove([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org), "name" => name}

    with {:ok, answer} <- Context.call(cx, "apis.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end
end
