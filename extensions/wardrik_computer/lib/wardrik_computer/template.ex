defmodule WardrikComputer.Template do
  @options NimbleOptions.new!(
             image: [
               type: :string,
               required: true,
               doc:
                 "The container image a computer starts from, with a tag, such as `\"node:24-bookworm\"`. It needs `sh`, `setsid` and `base64`. Commands run with `bash` when the image has it."
             ],
             setup: [
               type: {:list, :string},
               default: [],
               doc:
                 "Shell commands that prepare the computer, in order. They run once for the template, and each computer starts from the result."
             ],
             directory: [
               type: :string,
               default: "/workspace",
               doc:
                 "The absolute path commands run in. The image's user must be able to create it."
             ],
             cpus: [type: :pos_integer, default: 2, doc: "How many CPUs a computer has."],
             memory_gb: [
               type: :pos_integer,
               default: 4,
               doc: "How much memory a computer has, in GB."
             ],
             network: [
               type: {:or, [{:in, [:open]}, {:list, :string}]},
               default: :open,
               doc:
                 "The domains a computer reaches once it's prepared, such as `[\"github.com\", \"*.npmjs.org\"]`, or `:open` for all of them. `setup` always runs with an open network."
             ],
             secrets: [
               type:
                 {:map, :string,
                  {:or,
                   [
                     {:tuple, [{:in, [:credential]}, :string]},
                     {:tuple, [{:in, [:key]}, :string]},
                     {:tuple, [{:in, [:key]}, :string, {:tuple, [:atom, :any]}]}
                   ]}},
               default: %{},
               doc: """
               Environment variables that each `computer_run` command gets, by name, such as
               `%{"GH_TOKEN" => {:credential, "github"}}`. `{:credential, name}` is the token of
               whoever the turn acts for, from `Wardrik.Credentials`. `{:key, name}` is a key from
               the agent's `Wardrik.Keys`. `{:key, name, {module, opts}}` is a key from that
               `Wardrik.Keys` module, whichever keys the agent has. Each is fetched again for each
               command. `setup` and apps that `computer_serve` starts don't get them.
               """
             ]
           )

  # The moduledoc lists the options from the schema above.
  # credo:disable-for-next-line Credo.Check.Readability.StrictModuleLayout
  @moduledoc """
  What a computer starts as: its image, its setup and its size.

      app: [
        image: "mcr.microsoft.com/playwright:v1.66.0-noble",
        setup: ["apt-get update && apt-get install -y postgresql gh"],
        cpus: 4,
        memory_gb: 8
      ]

  ## Options

  #{NimbleOptions.docs(@options)}
  """

  alias WardrikComputer.Script

  @enforce_keys [:name, :image, :setup, :directory, :cpus, :memory_gb, :network, :secrets]
  defstruct @enforce_keys

  @typedoc "Where a secret comes from."
  @type source() ::
          {:credential, String.t()}
          | {:key, String.t()}
          | {:key, String.t(), {module(), opts :: term()}}

  @type t() :: %__MODULE__{
          name: String.t(),
          image: String.t(),
          setup: [String.t()],
          directory: String.t(),
          cpus: pos_integer(),
          memory_gb: pos_integer(),
          network: :open | [String.t()],
          secrets: %{String.t() => source()}
        }

  @doc false
  @spec schema() :: keyword()
  def schema, do: @options.schema

  @doc "Builds the template named `name`. Raises if an option is invalid."
  @spec new!(atom() | String.t(), keyword()) :: t()
  def new!(name, opts) do
    opts =
      opts
      |> NimbleOptions.validate!(@options)
      |> Keyword.update!(:setup, &[Script.install_commands() | &1])

    struct!(__MODULE__, [name: to_string(name)] ++ opts)
  end
end
