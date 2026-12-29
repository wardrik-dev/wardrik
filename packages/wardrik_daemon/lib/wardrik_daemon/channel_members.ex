defmodule WardrikDaemon.ChannelMembers do
  @moduledoc """
  Maps chat members to daemon users. It's the daemon's `Wardrik.Chat.Identities`.

      channels:
        slack:
          type: slack
          token: ${SLACK_BOT_TOKEN}
          domains: {acme.com: acme}
          members: {U0G9QF9C6: user:acme/@jon}

    * `domains` maps an email domain to an org. A member whose email address is `ana@acme.com`
      acts as `user:acme/@ana`.
    * `members` maps a member ID to a user, and wins over `domains`. A user is a person in an org,
      such as `user:acme/@ana`, or `user:admin`.
    * A member acts as their user, with that user's bindings.
    * `member_groups` names the groups that every mapped member is in, such as `[team]`. A member then also
      gets the bindings of `group:team`. An org's saved channel can't have `member_groups`, because a binding
      on a group can hold in any org.
    * Anyone else is refused. `joining` is what they're told, such as where to link their account.
      Unless set, they're told to ask an admin.
  """

  @behaviour Wardrik.Chat.Identities

  alias Wardrik.Chat.Identities.Request
  alias Wardrik.Principal
  alias WardrikDaemon.Config.Access
  alias WardrikDaemon.Owners

  @impl Wardrik.Chat.Identities
  def identify(%Request{} = request, opts) do
    case map(request, Keyword.fetch!(opts, :members), Keyword.fetch!(opts, :domains)) do
      {:ok, user} ->
        attributes =
          request
          |> put_name()
          |> Map.put(:groups, Keyword.fetch!(opts, :member_groups))

        {:ok, %Principal{id: user, attributes: attributes}}

      :error ->
        {:error, Keyword.get_lazy(opts, :joining, fn -> describe_joining(request) end)}
    end
  end

  defp describe_joining(request),
    do:
      "You aren't mapped to a user here. Ask an admin to add you to channels.#{request.channel}.members."

  defp map(%Request{member: member, email: email}, members, domains) do
    with :error <- Map.fetch(members, member), do: by_email(email, domains)
  end

  defp by_email(nil, _domains), do: :error

  defp by_email(email, domains) do
    address = String.downcase(email)

    with [name, domain] <- String.split(address, "@"),
         {:ok, org} <- Map.fetch(domains, domain),
         user = Owners.person(org, name),
         true <- Owners.user?(user) do
      {:ok, user}
    else
      _unmapped -> :error
    end
  end

  defp put_name(%Request{name: nil}), do: %{}
  defp put_name(%Request{name: name}), do: %{name: name}

  @doc false
  @spec user(term()) :: {:ok, String.t()} | {:error, String.t()}
  def user("user:" <> id = user) do
    if id == Access.admin() or Owners.user?(id), do: {:ok, id}, else: not_user(user)
  end

  def user(other), do: not_user(other)

  defp not_user(other),
    do:
      {:error,
       "is user:admin or a person in an org, such as user:acme/@ana, not #{inspect(other)}"}

  @doc false
  @spec domain(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def domain(domain) do
    if Regex.match?(~r/\A[^@\s]+\.[^@\s]+\z/, domain),
      do: {:ok, String.downcase(domain)},
      else: {:error, "is an email domain, such as acme.com, not #{inspect(domain)}"}
  end

  @doc false
  @spec org(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def org(org) do
    if org != "deployment" and Owners.valid?(org) and Owners.person(org) == nil,
      do: {:ok, org},
      else: {:error, "is an org, such as acme, not #{inspect(org)}"}
  end
end
