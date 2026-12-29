defmodule Wardrik.Chat.Identities do
  @moduledoc """
  Matches a member of a chat app, such as a Slack user, to a user of your app. Every channel needs
  one. It does the job that sign-in does on a website: a message arrives from a Slack ID, and your
  app returns the user who linked that ID.

  A channel is one chat app that Wardrik is connected to: see [Chat apps](chat.md). Wardrik uses
  the answer in the same way as the user that a web request signs in, so your `Wardrik.Authorizer`
  decides what the member may do.

      slack: {WardrikSlack, ..., identities: {MyApp.ChatMembers, []}}

      defmodule MyApp.ChatMembers do
        @behaviour Wardrik.Chat.Identities

        @impl true
        def identify(%Wardrik.Chat.Identities.Request{} = request, _opts) do
          case MyApp.Accounts.by_chat(request.channel, request.workspace, request.member) do
            %MyApp.User{} = user -> {:ok, Wardrik.principal(user.id)}
            nil -> {:error, "Link your Slack account in MyApp first."}
          end
        end
      end

  A member you return an error for can't ask or decide, and is told the error.
  """

  alias Wardrik.Chat.Identities.Request

  @doc "Returns who the request's member is, or what to tell them if they may not act."
  @callback identify(Request.t(), opts :: term()) ::
              {:ok, Wardrik.Principal.t()} | {:error, String.t()}
end
