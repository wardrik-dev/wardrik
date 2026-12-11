defmodule WardrikDaemon.RequiredSecrets.Secret do
  @moduledoc """
  A secret the deployment needs. See `WardrikDaemon.RequiredSecrets`.

    * `:name` - the secret's name, as `BRAVE_API_KEY`.
    * `:purpose` - what it's sealed for: `api_key`, `client_secret`, `header` or `signing_secret`.
    * `:uses` - what needs it, each as a person reads it, as `the model anthropic:claude-sonnet-5`.
    * `:ask` - what to ask for, as `A Brave Search API key, for web_search.`
    * `:link` - where to get one, or `nil`.
  """

  @enforce_keys [:name, :purpose, :uses, :ask]
  defstruct [:name, :purpose, :uses, :ask, :link]

  @type t() :: %__MODULE__{
          name: String.t(),
          purpose: String.t(),
          uses: [String.t()],
          ask: String.t(),
          link: String.t() | nil
        }
end
