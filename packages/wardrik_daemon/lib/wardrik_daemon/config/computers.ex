defmodule WardrikDaemon.Config.Computers do
  @moduledoc """
  Reads `config.yaml`'s `computers`: the computers agents work in, and what each starts as.

      sprites: {token: "${SPRITES_TOKEN}", prefix: acme}
      computers:
        app:
          image: mcr.microsoft.com/playwright:v1.66.0-noble
          setup: ["apt-get update && apt-get install -y postgresql"]
          cpus: 4
          memory_gb: 8
          network: [github.com, registry.npmjs.org]
          secrets: {GH_TOKEN: {credential: github}}

    * Each is a tool group of the same name: an agent file lists `tools: [app]` and gets
      `app__run`, `app__write`, `app__view`, `app__serve` and `app__delete`. Each piece of the agent's work gets a computer of its own.
    * It takes `WardrikComputer.Template`'s options.
    * `secrets` gives each command environment variables: `{credential: NAME}`, a token of the
      person the agent acts for, or `{key: NAME}`, a key sealed `--for api_key`. See
      `WardrikDaemon.Keys`.
    * They run on `sprites`. See `WardrikComputer.Sprites`.
    * A computer no entry in `orgs` lists is the deployment's org's.
  """

  alias WardrikComputer.Template
  alias WardrikDaemon.Config.Options
  alias WardrikDaemon.Config.Sources

  @enforce_keys [:adapter, :templates]
  defstruct [:adapter, :templates]

  @typedoc "Where computers run, if anywhere, and what each starts as, as `WardrikComputer` takes them."
  @type t() :: %__MODULE__{
          adapter: {module(), keyword()} | nil,
          templates: [{String.t(), keyword()}]
        }

  @doc "Returns no computers."
  @spec none() :: t()
  def none, do: %__MODULE__{adapter: nil, templates: []}

  @doc "Returns the computers `section` names and the `sprites` they run on, or the key that doesn't read."
  @spec read(map(), keyword() | nil) :: {:ok, t()} | {:error, String.t()}
  def read(section, nil) when map_size(section) == 0, do: {:ok, none()}
  def read(_section, nil), do: {:error, "computers: need sprites, with a token, to run on"}

  def read(section, sprites) do
    with {:ok, templates} <- Options.each(section, &read_computer/2),
         do: {:ok, %__MODULE__{adapter: {WardrikComputer.Sprites, sprites}, templates: templates}}
  end

  @doc "Replaces each credential a computer's `secrets` names with its reference in `references`."
  @spec refer(t(), %{String.t() => String.t()}) :: t()
  def refer(%__MODULE__{templates: templates} = computers, references) do
    templates =
      for {name, opts} <- templates,
          do: {name, Keyword.update!(opts, :secrets, &Sources.refer(&1, references))}

    %{computers | templates: templates}
  end

  defp read_computer(name, computer) when is_map(computer) do
    path = "computers.#{name}"
    schema = Template.schema()

    with {:ok, opts} <- Options.convert(computer, schema, path),
         {:ok, opts} <- Sources.put(opts, :secrets, path),
         do: Options.validate_schema(opts, schema, path)
  end

  defp read_computer(name, _computer),
    do: {:error, "computers.#{name}: is a computer's keys, with an image"}
end
