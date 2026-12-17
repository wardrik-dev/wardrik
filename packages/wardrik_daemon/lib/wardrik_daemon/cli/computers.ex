defmodule WardrikDaemon.CLI.Computers do
  @moduledoc false

  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Table

  @group "Computers"
  @owner [org: :string, user: :string]

  @doc "Returns the commands on the computers that owners save for their agents."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "computer ls",
        group: @group,
        switches: @owner,
        summary: "the computers an owner's agents work in",
        run: &list/3
      },
      %Command{
        name: "computer save",
        group: @group,
        arguments: "NAME",
        switches:
          [
            image: :string,
            setup: :keep,
            directory: :string,
            cpus: :integer,
            memory_gb: :integer,
            network: :keep,
            key: :keep,
            credential: :keep
          ] ++ @owner,
        count: 1,
        summary: "save a computer that starts from --image, or replace it",
        details: [
          "Each --setup is a shell command that prepares the computer. They run in order.",
          "Each --network is a domain the computer can reach, such as github.com. Without one, it",
          "can reach every domain.",
          "Each command the agent runs gets an environment variable for each --key VAR=SECRET and",
          "--credential VAR=APP. SECRET is the owner's secret in the vault, sealed for api_key.",
          "APP is an OAuth app, and gives a token of the person the agent works for.",
          "To give an agent the computer, add NAME to its tools. Computers need a Sprites token:",
          "seal one with vault put SPRITES_TOKEN --for api_key."
        ],
        run: &save/3
      },
      %Command{
        name: "computer rm",
        group: @group,
        arguments: "NAME",
        switches: @owner,
        count: 1,
        summary: "remove a computer an owner saved",
        run: &remove/3
      }
    ]
  end

  defp list([], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org)}

    with {:ok, %{"computers" => computers} = answer} <- Context.call(cx, "computers.list", input) do
      Table.show(cx, answer,
        header: ["COMPUTER", "IMAGE", "AGENTS"],
        rows: Enum.map(computers, &build_row/1),
        empty: "No computers saved."
      )
    end
  end

  defp build_row(%{"name" => name, "image" => image, "agents" => agents}),
    do: [name, image, Enum.map_join(agents, ", ", & &1["name"])]

  defp save([name], %{image: image} = flags, cx) do
    with {:ok, keys} <- read_secrets(flags, :key),
         {:ok, credentials} <- read_secrets(flags, :credential) do
      input =
        %{"owner" => Context.owner(cx, flags, cx.org), "name" => name, "image" => image}
        |> Context.put("setup", flags[:setup])
        |> Context.put("directory", flags[:directory])
        |> Context.put("cpus", flags[:cpus])
        |> Context.put("memory_gb", flags[:memory_gb])
        |> Context.put("network", flags[:network])
        |> Map.put("secrets", keys ++ credentials)

      put(name, input, cx)
    end
  end

  defp save([_name], _flags, _cx), do: {:error, "Give the computer's --image."}

  defp put(name, input, cx) do
    with {:ok, answer} <- Context.call(cx, "computers.put", input),
         do:
           Context.report_done(cx, answer, "Saved #{name}. Agents use it with tools: [#{name}].")
  end

  defp read_secrets(flags, source) do
    pairs =
      flags
      |> Map.get(source, [])
      |> Enum.map(&String.split(&1, "=", parts: 2))

    if Enum.all?(pairs, &match?([_variable, _name], &1)),
      do:
        {:ok,
         for([variable, name] <- pairs, do: %{"name" => variable, to_string(source) => name})},
      else: {:error, "Give --#{source} as VARIABLE=NAME."}
  end

  defp remove([name], flags, cx) do
    input = %{"owner" => Context.owner(cx, flags, cx.org), "name" => name}

    with {:ok, answer} <- Context.call(cx, "computers.remove", input),
         do: Context.report_done(cx, answer, "Removed #{name}.")
  end
end
