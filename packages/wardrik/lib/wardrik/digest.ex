defmodule Wardrik.Digest do
  @moduledoc """
  Writes a short summary of a conversation when the conversation goes quiet, so that the agent can
  find it later. When a person asks "What did we decide about pricing in May?", the agent searches
  the summaries of the conversations that the person may read.

  An agent that has the `files` tool does this by itself. [Agent files](files.md) introduces the
  files, and [Define agents](definitions.md) introduces definitions.

  A definition turns it off with `digest: false`. It needs the `files` tool.

  ## Notes

    * A digest is as private as its conversation. The agent finds the digest of a person's private
      conversation only while it works in a conversation private to the same person. It finds the
      digest of a shared conversation in every conversation. `Wardrik.Operations.Privacy` says
      which conversations are private.
    * The agent's file tools show the digests of shared conversations under `digests/shared/`, and
      those of the person's private conversations under `digests/private/`. The tools read them, and
      can't change them. The digests aren't in the agent's workspace, so people and apps don't see
      them among its files, and an agent that shares the workspace doesn't either.
    * One file per conversation, rewritten each time: `<conversation>.md`, or `@main.md` for the
      agent's main conversation. Front matter gives `conversation`, `updated` and `through`, the ID
      of the last message it covers.
    * Clearing or forgetting a conversation deletes its digest.
    * The agent's own model writes it through its middleware, in a step named `digest`. Policy and
      budgets apply.
    * The model call sends the agent's instructions, tools and conversation unchanged, and asks for
      the digest last. Providers that cache prompts can then reuse the cached start of the
      conversation's last call. Without a new message from a person or trigger, nothing is written.
    * The file keeps the labels of what it summarizes, such as `"outside"`.
    * Recorded as `wardrik.file.written`, by the agent.
    * `move_files/1` moves the digests that earlier releases kept in agents' workspaces.
    * The agent runs it as its `WardrikCore.Sleep`, in a task, so it keeps answering meanwhile.
  """

  @behaviour WardrikCore.Sleep
  @behaviour Wardrik.Workspace.Mounts

  alias Wardrik.Context
  alias Wardrik.Operations.Changes
  alias Wardrik.Operations.Conversations
  alias Wardrik.Operations.Privacy
  alias Wardrik.Operations.Running
  alias Wardrik.Workspace.File
  alias Wardrik.Workspace.Files
  alias Wardrik.Workspace.Mount
  alias Wardrik.Workspace.Spec

  @main "@main.md"

  @instructions """
  Write a digest of this conversation, for a later conversation of yours to read. Keep who asked \
  for what, what was decided and done, the names, numbers and paths that matter, and what is left \
  open. If a digest so far is given, fold the newer messages into it. Don't call any tools. Write \
  only the digest, in Markdown, in under 300 words.\
  """

  @doc "Writes the digest of the conversation `key` before it sleeps. See `WardrikCore.Sleep`."
  @impl WardrikCore.Sleep
  def prepare(key, name) do
    wardrik = Wardrik.Instance.fetch!(name)

    with pid when is_pid(pid) <- Running.whereis(wardrik, key),
         {:error, reason} <- write(wardrik, key, pid) do
      {:error, reason}
    else
      _written -> :ok
    end
  end

  @doc "Writes the digest of the conversation `key` from its running process `pid`."
  @spec write(Wardrik.t(), Running.key(), pid()) :: :ok | :unchanged | {:error, term()}
  def write(wardrik, key, pid) do
    context = WardrikCore.context(pid)
    place = locate(wardrik, key)
    {prior, version} = prior(wardrik, place)

    newer = newer(context.messages, prior[:through])

    if through(newer),
      do: handle_write(wardrik, context, key, {place, version}, prior, newer),
      else: :unchanged
  end

  @doc """
  Returns the trees of digests that the agent `:agent` reads in the conversation of `context`: the
  digests of its shared conversations, and, when the conversation is private to one person, the
  digests of that person's private conversations. See `Wardrik.Workspace.Mounts`.
  """
  @impl Wardrik.Workspace.Mounts
  def list(%Context{conversation: conversation}, opts) do
    agent = Keyword.fetch!(opts, :agent)

    access =
      opts
      |> Keyword.fetch!(:wardrik)
      |> Wardrik.Instance.fetch!()
      |> Privacy.fetch({agent, conversation})

    for readable <- Enum.uniq([:shared, access]), do: mount(agent, readable)
  end

  @doc "Returns the text of the digest of the conversation `key`, or `nil` when it has none."
  @spec read(Wardrik.t(), Running.key()) :: String.t() | nil
  def read(wardrik, key) do
    place = locate(wardrik, key)

    case Files.read(wardrik.store, place) do
      {:ok, file, _version} -> file.content
      :none -> nil
    end
  end

  @doc "Deletes the digest of the conversation `key`. Returns `:ok` when it has none."
  @spec delete(Wardrik.t(), Running.key()) :: :ok | {:error, term()}
  def delete(wardrik, key) do
    place = locate(wardrik, key)

    case Files.read(wardrik.store, place) do
      {:ok, _file, version} -> Files.delete(wardrik.store, [version: version] ++ place)
      :none -> :ok
    end
  end

  @doc "Deletes the digests of all the conversations of the agent `agent`."
  @spec delete_agent(Wardrik.t(), String.t()) :: :ok | {:error, term()}
  def delete_agent(wardrik, agent), do: Files.delete_trees(wardrik.store, prefix(agent))

  @doc """
  Moves the digests that earlier releases wrote to `digests/` in agents' workspaces, where every
  conversation could read them, to where only the conversations that may read them do.

  It deletes the digest of a conversation that has no record, because the conversation was
  forgotten. It also deletes `digests/agent.md` when the agent has a conversation named `agent`,
  because that conversation and the main one shared the file. It leaves the other files in
  `digests/`, which people or agents wrote.

  Each node runs it when it starts, after each conversation has its record. When nodes upgrade one
  at a time, the last one moves what the earlier release wrote meanwhile.
  """
  @spec move_files(Wardrik.t()) :: :ok
  def move_files(wardrik) do
    wardrik.store
    |> Files.list_paths("agents/")
    |> Enum.filter(fn {_tree, path} -> String.starts_with?(path, "digests/") end)
    |> Enum.group_by(fn {tree, _path} -> tree end)
    |> Enum.each(fn {tree, files} -> move_agent(wardrik, tree, files) end)
  end

  defp move_agent(wardrik, "agents/" <> encoded, files) do
    agent = URI.decode_www_form(encoded)
    records = Conversations.list_saved(wardrik, agent)
    owners = Map.new(records, &{"digests/" <> name(&1.id), {:ok, {agent, &1.id}}})
    owners = Map.merge(owners, %{"digests/agent.md" => own_main(owners, agent)})

    for {tree, path} <- files,
        place = [tree: tree, path: path],
        {:ok, file, version} <- [Files.read(wardrik.store, place)],
        prior = parse(file),
        Map.has_key?(prior, :through) do
      owner = Map.get(owners, path, :none)
      move(wardrik, owner, file)
      delete_moved(wardrik, [version: version] ++ place)
    end

    :ok
  end

  defp own_main(owners, _agent) when is_map_key(owners, "digests/agent.md"), do: :none
  defp own_main(_owners, agent), do: {:ok, {agent, nil}}

  defp move(_wardrik, :none, _file), do: :ok

  defp move(wardrik, {:ok, key}, file) do
    place = locate(wardrik, key)

    case Files.read(wardrik.store, place) do
      :none -> put_moved(wardrik, place, file, nil)
      {:ok, held, version} -> put_later(wardrik, place, file, {held, version})
    end
  end

  defp put_later(wardrik, place, file, {held, version}) do
    case DateTime.compare(file.at, held.at) do
      :gt -> put_moved(wardrik, place, file, version)
      _earlier -> :ok
    end
  end

  defp put_moved(wardrik, place, file, version) do
    wardrik.store
    |> Files.write([file: file, version: version] ++ place)
    |> settle()
  end

  defp delete_moved(wardrik, place) do
    wardrik.store
    |> Files.delete(place)
    |> settle()
  end

  defp settle({:ok, _version}), do: :ok
  defp settle(:ok), do: :ok
  defp settle({:error, :conflict}), do: :ok

  defp locate(wardrik, {agent, conversation} = key) do
    access = Privacy.fetch(wardrik, key)
    %Mount{tree: tree} = mount(agent, access)
    [tree: tree, path: name(conversation)]
  end

  defp mount(agent, :shared),
    do: %Mount{folder: "digests", name: "shared", tree: prefix(agent) <> "shared", mode: :read}

  defp mount(agent, {:private, ids}) do
    people =
      ids
      |> Enum.sort()
      |> Enum.map_join(",", &URI.encode_www_form/1)

    tree = prefix(agent) <> "private/" <> people
    %Mount{folder: "digests", name: "private", tree: tree, mode: :read}
  end

  defp prefix(agent), do: "digests/" <> URI.encode_www_form(agent) <> "/"

  defp name(nil), do: @main
  defp name(conversation), do: URI.encode_www_form(conversation) <> ".md"

  defp handle_write(wardrik, context, key, {place, version}, prior, newer) do
    messages = context.messages ++ [build_request(prior)]
    summarizing = Context.load_tools(%{context | messages: messages})

    with {:ok, summarized} <-
           Context.run(summarizing, {:step, "digest"}, &WardrikCore.generate/1),
         :ok <- check_text(summarized),
         file = file(context, key, newer, messages, summarized),
         {:ok, version} <- Files.write(wardrik.store, [file: file, version: version] ++ place) do
      record(wardrik, context, key, version)
    end
  end

  defp file(context, {_agent, conversation}, newer, messages, summarized) do
    at = DateTime.utc_now()

    front = """
    ---
    conversation: #{conversation || "agent"}
    updated: #{DateTime.to_iso8601(at)}
    through: #{through(newer)}
    ---

    """

    text = ReqLLM.Response.text(summarized.response)

    %File{
      content: front <> String.trim(text) <> "\n",
      by: context.agent_id,
      at: at,
      labels: Context.labels(messages)
    }
  end

  defp record(wardrik, context, {agent, conversation} = key, version) do
    access = Privacy.fetch(wardrik, key)
    mount = mount(agent, access)
    path = Spec.format_path(mount, name(conversation))
    scope = Wardrik.as(wardrik, context.principal, actor: {:agent, context.agent_id})

    Changes.record(%{scope | wardrik: wardrik},
      type: "file.written",
      agent: key,
      data: %{"file" => %{"path" => path, "version" => version}}
    )
  end

  defp prior(wardrik, place) do
    case Files.read(wardrik.store, place) do
      {:ok, file, version} -> {parse(file), version}
      :none -> {%{}, nil}
    end
  end

  defp parse(%File{content: content} = file) do
    case String.split(content, "\n---\n", parts: 2) do
      ["---\n" <> front, body] ->
        %{through: through_line(front), body: String.trim(body), labels: File.labels(file)}

      _unparsed ->
        %{body: String.trim(content), labels: File.labels(file)}
    end
  end

  defp through_line(front) do
    front
    |> String.split("\n")
    |> Enum.find_value(fn
      "through: " <> id -> String.trim(id)
      _line -> nil
    end)
  end

  defp build_request(%{body: body, labels: labels}) do
    so_far = "Your digest of this conversation so far:\n\n" <> body
    ReqLLM.Context.user(@instructions <> "\n\n" <> so_far, %{labels: labels})
  end

  defp build_request(_none), do: ReqLLM.Context.user(@instructions)

  defp check_text(summarized) do
    if ReqLLM.Response.text(summarized.response) in [nil, ""],
      do: {:error, :no_digest},
      else: :ok
  end

  # From the first message with an ID after `through`, or all of them if it isn't in the
  # history. The replies to `through` came before the last digest.
  defp newer(messages, nil), do: messages

  defp newer(messages, through) do
    case Enum.split_while(messages, &(id(&1) != through)) do
      {_all, []} -> messages
      {_before, [_through | after_it]} -> Enum.drop_while(after_it, &is_nil(id(&1)))
    end
  end

  defp through(messages) do
    messages
    |> Enum.map(&id/1)
    |> Enum.reject(&is_nil/1)
    |> List.last()
  end

  defp id(%{metadata: %{id: id}}), do: id
  defp id(_message), do: nil
end
