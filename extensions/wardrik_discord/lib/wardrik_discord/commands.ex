defmodule WardrikDiscord.Commands do
  @moduledoc """
  Offers the deployment's operations as slash commands, and answers them.

    * Each operation's subject is a command, and its verb a subcommand: `agents.list` is
      `/agents list`, and `connections.connect` is `/connections connect`. A verb of two words
      moves its first word to the command: `agent.trigger_set` is `/agent-trigger set`.
    * A command's options are its operation's inputs. A list of plain values takes them separated
      by commas. Any other list, or an object, takes JSON. Text that isn't JSON is passed as it
      is, and the operation says what's wrong with it.
    * `/help` says what the bot does in the words of `WardrikDiscord.Onboarding`.
    * A command runs as the member who used it, so it does only what they may do. Its answer
      shows to them alone. An answer with a URL has a button that opens it, such as the sign-in
      that `/connections connect` starts.

  Operations that stream, and those that only other services call, aren't offered.

  The bot registers the commands with Discord when it connects, and again only when they change.
  A bot whose events come from a relay registers them in each server the relay sends it. Discord
  shows new commands within a few minutes.
  """

  alias Wardrik.Chat.Workspace
  alias WardrikDiscord.API
  alias WardrikDiscord.Interaction
  alias WardrikDiscord.Onboarding
  alias WardrikDiscord.Text

  @hidden_subjects ["hook", "channel"]
  @hidden ["workflows.deliver", "workflows.deliver_with_secret"]
  @max 25
  @name ~r/\A[a-z0-9_-]{1,32}\z/
  @types %{"string" => 3, "integer" => 4, "boolean" => 5, "number" => 10}
  @subcommand 1
  @command 2

  @doc "Returns the commands to register with Discord, each a map in the shape that Discord's API takes."
  @spec list() :: [map()]
  def list do
    operations =
      WardrikProtocol.operations()
      |> Enum.reject(&hidden?/1)
      |> Enum.group_by(&name_command/1)
      |> Enum.sort()
      |> Enum.map(&build_command/1)

    [%{name: "help", description: "Say what this bot does", type: 1} | operations]
  end

  @doc "Registers the commands of `list/0` for the bot's app `application`, if they changed."
  @spec register(Workspace.t(), String.t()) :: :ok | {:error, term()}
  def register(workspace, application),
    do: put_changed(workspace, "/applications/#{application}/commands", [application])

  @doc """
  Registers the commands of `list/0` in the server `guild` alone, for the bot's app
  `application`, if they changed. A bot whose events come from a relay registers them this way,
  because the relay's other deployments share the app.
  """
  @spec register_in(Workspace.t(), String.t(), String.t()) :: :ok | {:error, term()}
  def register_in(workspace, application, guild) do
    path = "/applications/#{application}/guilds/#{guild}/commands"
    put_changed(workspace, path, [application, guild])
  end

  defp put_changed(%Workspace{channel: channel} = workspace, path, names) do
    commands = list()
    key = build_key(workspace, names)

    hash =
      :sha256
      |> :crypto.hash(:erlang.term_to_binary(commands))
      |> Base.encode16()

    case Wardrik.Store.get(channel.store, key) do
      %{"hash" => ^hash} -> :ok
      _changed -> put_commands(workspace, {path, commands}, {key, hash})
    end
  end

  defp put_commands(workspace, {path, commands}, {key, hash}) do
    with {:ok, _registered} <- API.request_in(workspace, :put, path, body: commands) do
      {:ok, _vsn} = Wardrik.Store.put(workspace.channel.store, key, %{"hash" => hash})
      :ok
    end
  end

  defp build_key(%Workspace{channel: channel, installation: installation}, names),
    do: Enum.join(["commands", channel.name, installation.workspace | names], "/")

  defp hidden?(operation) do
    [subject | _verb] = String.split(operation.id, ".", parts: 2)
    operation.stream or subject in @hidden_subjects or operation.id in @hidden
  end

  defp name_command(%{id: id}) do
    {command, _verb} = split_id(id)
    command
  end

  defp split_id(id) do
    [subject, verb] = String.split(id, ".", parts: 2)

    case String.split(verb, "_", parts: 2) do
      [first, rest] -> {name(subject) <> "-" <> first, rest}
      [verb] -> {name(subject), verb}
    end
  end

  defp name(word), do: String.replace(word, "_", "-")

  defp build_command({command, operations}) do
    subcommands =
      operations
      |> Enum.sort_by(& &1.id)
      |> Enum.take(@max)
      |> Enum.map(&build_subcommand/1)

    %{
      name: command,
      description: Text.clip("Run " <> String.replace(command, "-", " ") <> " operations", 100),
      type: 1,
      options: subcommands
    }
  end

  defp build_subcommand(operation) do
    {_command, verb} = split_id(operation.id)

    %{
      type: @subcommand,
      name: verb,
      description: Text.clip(operation.summary || operation.id, 100),
      options: build_options(operation.input)
    }
  end

  defp build_options(input) do
    required = Map.get(input, "required", [])

    input
    |> Map.get("properties", %{})
    |> Enum.filter(fn {name, _schema} -> Regex.match?(@name, name) end)
    |> Enum.map(fn {name, schema} -> build_option(name, schema, name in required) end)
    |> Enum.sort_by(&{!&1.required, &1.name})
    |> Enum.take(@max)
  end

  defp build_option(name, schema, required) do
    %{
      type: Map.get(@types, schema["type"], 3),
      name: name,
      description: describe_option(name, schema),
      required: required
    }
    |> put_choices(schema)
    |> put_bounds(schema)
  end

  defp describe_option(name, schema) do
    described = schema["description"] || schema["title"] || name

    case schema["type"] do
      "array" -> describe_list(schema, described)
      type when is_map_key(@types, type) -> Text.clip(described, 100)
      _object -> Text.clip("JSON. " <> described, 100)
    end
  end

  defp describe_list(%{"items" => %{"type" => type}}, described)
       when type in ["string", "integer", "number"],
       do: Text.clip("Separated by commas. " <> described, 100)

  defp describe_list(_schema, described), do: Text.clip("JSON. " <> described, 100)

  defp put_choices(option, %{"enum" => values}) when length(values) <= @max,
    do:
      Map.put(option, :choices, for(value <- values, do: %{name: to_string(value), value: value}))

  defp put_choices(option, _schema), do: option

  defp put_bounds(%{type: type} = option, schema) when type in [4, 10] do
    option
    |> put_bound(:min_value, schema["minimum"])
    |> put_bound(:max_value, schema["maximum"])
  end

  defp put_bounds(option, _schema), do: option

  defp put_bound(option, _key, nil), do: option
  defp put_bound(option, key, value), do: Map.put(option, key, value)

  @doc """
  Answers a slash command: `/help` at once, and an operation once it has run. The
  operation acts as the member who used the command.
  """
  @spec answer(Workspace.t(), map()) :: :ok
  def answer(workspace, %{"data" => %{"name" => "help"}} = interaction),
    do: Interaction.show(workspace, interaction, %{content: Onboarding.describe()})

  def answer(workspace, %{"data" => %{"name" => command, "options" => [chosen]}} = interaction) do
    :ok = Interaction.defer(workspace, interaction)
    answered = run(workspace, interaction, {command, chosen})
    Interaction.follow(workspace, interaction, answered)
  end

  defp run(workspace, interaction, {command, %{"type" => @subcommand} = chosen}) do
    member = Interaction.member(interaction)

    with {:ok, operation} <- find_operation(command, chosen["name"]),
         {:ok, input} <- read_input(operation, Map.get(chosen, "options", [])),
         {:ok, scope} <- Workspace.member_scope(workspace, member),
         {:ok, result} <- Wardrik.run(scope, operation.id, input) do
      WardrikDiscord.Results.message(result)
    else
      {:error, %Wardrik.Error{message: message}} -> %{content: "⚠️ " <> message}
      {:error, why} -> %{content: "⚠️ " <> why}
    end
  end

  defp run(_workspace, _interaction, {_command, %{"type" => @command}}),
    do: %{content: "⚠️ That command isn't offered anymore."}

  defp find_operation(command, verb) do
    found =
      WardrikProtocol.operations()
      |> Enum.reject(&hidden?/1)
      |> Enum.find(&(split_id(&1.id) == {command, verb}))

    case found do
      nil -> {:error, "That command isn't offered anymore."}
      operation -> {:ok, operation}
    end
  end

  defp read_input(operation, options) do
    properties = Map.get(operation.input, "properties", %{})

    input =
      Map.new(options, fn %{"name" => name, "value" => value} ->
        {name, read_value(properties[name], value)}
      end)

    {:ok, input}
  end

  defp read_value(%{"type" => "array", "items" => %{"type" => type}}, value)
       when type in ["string", "integer", "number"] do
    value
    |> String.split(",", trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.map(&read_item(type, &1))
  end

  defp read_value(%{"type" => type}, value) when is_map_key(@types, type), do: value

  defp read_value(_schema, value) do
    case JSON.decode(value) do
      {:ok, decoded} -> decoded
      {:error, _why} -> value
    end
  end

  defp read_item("string", item), do: item

  defp read_item(_number, item) do
    case Float.parse(item) do
      {number, ""} -> if number == trunc(number), do: trunc(number), else: number
      _text -> item
    end
  end
end
