defmodule Wardrik.NotifyTargets do
  @moduledoc """
  Saves the places that agents' notices are sent to, so that people or another service hear when an
  agent finishes, fails or waits for a person.

  A target is a URL that gets a webhook, or a room in a chat app. Use this module for the page of
  your app where a team chooses where its notices go. `Wardrik.Notice` describes what is sent. An
  agent's definition names the targets that it uses in the key `notify`: see [Define
  agents](https://hexdocs.pm/wardrik/definitions.html). The owner in each call is a user, a team
  or anything else that your app names. [Who may do what](https://hexdocs.pm/wardrik/access.html)
  introduces owners.

      Wardrik.NotifyTargets.put(scope,
        owner: "acme",
        name: "ops",
        url: "https://hooks.acme.example/wardrik"
      )
      #=> {:ok, %Wardrik.NotifyTarget{owner: "acme", name: "ops", ...}}

  Give `:channel` and `:room` instead of `:url` to post in one of the deployment's channels. Replies
  to a notice there go to the agent that sent it.

      Wardrik.NotifyTargets.put(scope,
        owner: "acme",
        name: "updates",
        channel: "slack",
        room: "#updates"
      )

  Your resolver gives each agent the targets that it can send notices to. When an agent sends
  notices to another owner's target, your authorizer decides whether to allow it, with the action
  `notify_target.use` on `{:notify_target, owner}`.
  """

  use Wardrik.Operations.Functions, prefix: "notify_targets"
end
