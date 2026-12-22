defmodule WardrikDaemon.Packs.Requirements do
  @moduledoc """
  Lists what a pack's computers, APIs and agents rely on that the owner doesn't have. The install
  checks this before it saves anything, so a pack doesn't stop halfway.

      %{"credentials" => ["github"], "channels" => ["slack"]} =
        WardrikDaemon.Packs.Requirements.list_missing(steps, agents, wardrik: wardrik, owner: "acme")

    * `credentials` - each credential that a computer's `secrets` or an API's `auth` names, when
      the owner may use no OAuth app with that name and the deployment's broker doesn't answer it.
    * `channels` - each channel that an agent's `notify` posts to, such as `slack` in
      `slack:#eng`, when no workspace in that channel is connected for the owner, for its org, or
      in `config.yaml`.

  It looks only at the computers and APIs that the install saves. A computer or API that the
  owner already has is kept as it is, so its credentials aren't checked.
  """

  alias WardrikDaemon.OwnerSources
  alias WardrikDaemon.Packs.Step
  alias WardrikDaemon.Resolver

  @credential_lists %{"computers.put" => "secrets", "apis.put" => "auth"}

  @doc """
  Returns the credentials and channels that `steps` and `agents` rely on and the owner lacks.

  ## Options

    * `:wardrik` - required. The running `Wardrik`, which holds the OAuth apps, the broker and the
      channels' workspaces.
    * `:owner` - required. Whom the pack is installed for.
  """
  @spec list_missing([Step.t()], [WardrikDaemon.Pack.agent()], keyword()) ::
          %{String.t() => [String.t()]}
  def list_missing(steps, agents, opts) do
    wardrik = Keyword.fetch!(opts, :wardrik)
    owner = Keyword.fetch!(opts, :owner)

    %{
      "credentials" => list_missing_credentials(steps, OwnerSources.new(wardrik, owner)),
      "channels" => list_missing_channels(agents, wardrik, owner)
    }
  end

  defp list_missing_credentials(steps, sources) do
    names =
      for %Step{operation: operation, input: input} <- steps,
          {:ok, field} <- [Map.fetch(@credential_lists, operation)],
          %{"credential" => name} <- Map.get(input, field, []),
          uniq: true,
          do: name

    Enum.reject(names, &held?(sources, &1))
  end

  defp held?(sources, name),
    do: match?({:ok, _references}, OwnerSources.check(sources, [{:credential, name}]))

  defp list_missing_channels(agents, wardrik, owner) do
    channels =
      for agent <- agents,
          route <- Wardrik.Notify.routes(agent.fields),
          destination <- route.to,
          [channel, _room] <- [String.split(destination, ":", parts: 2)],
          uniq: true,
          do: channel

    Enum.filter(channels, &(Resolver.find_workspace(wardrik.name, &1, owner) == nil))
  end
end
