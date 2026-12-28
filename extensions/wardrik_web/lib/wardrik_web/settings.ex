defmodule WardrikWeb.Settings do
  @moduledoc """
  Gives a settings page its data: MCP servers, secrets, notify targets, OAuth apps,
  computers, APIs, channels or model prices.

  Your app keeps these settings. Wardrik reads them through your `Wardrik.Resolver`. Implement
  this behaviour to list, save and remove them from the dashboard, then turn the page on in the
  router:

      wardrik_dashboard "/wardrik",
        resolver: {MyAppWeb.WardrikResolver, []},
        settings: [servers: {MyApp.WardrikServers, []}]

  A page you don't turn on still shows in the navigation, with a note on how to turn it on.

  ## Example

      defmodule MyApp.WardrikServers do
        @behaviour WardrikWeb.Settings

        @impl true
        def owners(scope, _opts), do: MyApp.Teams.names_for(scope.principal.id)

        @impl true
        def list(_scope, owner, _opts),
          do: {:ok, Enum.map(MyApp.Servers.list(owner), &%{"name" => &1.name, "url" => &1.url})}

        @impl true
        def columns(_opts), do: [{"URL", "url"}]

        @impl true
        def schema(_opts) do
          %{
            "type" => "object",
            "required" => ["name", "url"],
            "properties" => %{
              "name" => %{"type" => "string"},
              "url" => %{"type" => "string", "format" => "uri"}
            }
          }
        end

        @impl true
        def put(_scope, owner, input, _opts), do: MyApp.Servers.put(owner, input)

        @impl true
        def remove(_scope, owner, name, _opts), do: MyApp.Servers.remove(owner, name)
      end

  ## Items

  `c:list/3` returns maps with string keys. The page reads these keys:

    * `"name"` - required. The page shows it first, and saves and removes items by it.
    * `"owner"` - the owner the item belongs to, when it isn't the chosen owner. The page shows
      it, and opens the item read-only.
    * `"source"` - `"config"` for an item that your configuration sets. The page opens it
      read-only, and offers to save a copy under a new name.
    * `"input"` - the values the form opens with, in the shape that `c:schema/1` describes.
      Defaults to the item's own keys that the schema names.

  `c:columns/1` names the other keys to show.

  When the schema has `"examples"`, the form offers each one that has a `"name"` as a starting
  point, under that name. Choosing one fills in the form.

  On the model prices page, `"name"` is the model, and `c:owners/2` can return `[]`: the owner is
  then `nil`.

  The page opens an item in the same form that adds one. Saving it calls `c:put/4` with the
  same name, so `c:put/4` replaces the item.

  ## Errors

  Return `{:error, %Wardrik.Error{}}` or `{:error, message}`. The page shows the message. Check
  that the person may act on the owner in each callback.
  """

  @typedoc "Your options, given in the router."
  @type opts() :: term()

  @typedoc "An item: a map with string keys. See the module docs."
  @type item() :: %{required(String.t()) => term()}

  @typedoc "An error the page shows."
  @type error() :: {:error, Wardrik.Error.t() | String.t()}

  @doc "Returns the owners the person can pick from. The page shows the first one first."
  @callback owners(Wardrik.Scope.t(), opts()) :: [String.t()]

  @doc "Returns the owner's items."
  @callback list(Wardrik.Scope.t(), owner :: String.t() | nil, opts()) ::
              {:ok, [item()]} | error()

  @doc "Returns a `{label, key}` tuple for each column to show after the name."
  @callback columns(opts()) :: [{String.t(), String.t()}]

  @doc """
  Returns the JSON Schema of the form that adds or changes an item. It names the item's
  `"name"`. Fields marked `"writeOnly": true` are password fields.
  """
  @callback schema(opts()) :: map()

  @doc "Adds an item to the owner, or replaces the item with the same name."
  @callback put(Wardrik.Scope.t(), owner :: String.t() | nil, input :: map(), opts()) ::
              {:ok, item()} | error()

  @doc "Removes the owner's item `name`."
  @callback remove(Wardrik.Scope.t(), owner :: String.t() | nil, name :: String.t(), opts()) ::
              :ok | error()

  @doc """
  Returns the fields to show before "More settings". Defaults to the schema's required fields.
  """
  @callback common(opts()) :: [String.t()]

  @doc """
  Returns the name of the tool that the dashboard's assistant uses to save an item, such as
  `"server_save"`, or `nil`. The tool takes the form's fields and `"owner"` as arguments. When the
  assistant calls the tool from the chat beside the page, the page's form shows the call. The form
  fills in from the call's arguments, waits for the person to press Save when the call needs
  approval, and then shows the error or the saved item. Without this callback, the chat still
  works, but the form doesn't follow the assistant's calls.
  """
  @callback save_tool(opts()) :: String.t() | nil

  @doc """
  Returns the label of the button that tests an item, such as `"Test"`, or `nil` for none. Each
  item gets the button, and saving an item also tests it. The button calls `c:test/4`.
  """
  @callback test_label(opts()) :: String.t() | nil

  @doc """
  Tests the owner's item `name`, such as by preparing a computer, and returns a message that says
  what worked. The page runs the test in its own process and shows the message or the error.
  """
  @callback test(Wardrik.Scope.t(), owner :: String.t() | nil, name :: String.t(), opts()) ::
              {:ok, String.t()} | error()

  @optional_callbacks common: 1, save_tool: 1, test_label: 1, test: 4
end
