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
    * With `media`, it also gets `app__share`, which gives an image or video a link for a pull
      request. Anyone with the link can open it. See `WardrikDaemon.Config.Media`.
    * It takes `WardrikComputer.Template`'s options.
    * `secrets` gives each command environment variables: `{credential: NAME}`, a token of the
      person the agent acts for, or `{key: NAME}`, a key sealed `--for api_key`. See
      `WardrikDaemon.Keys`.
    * They run on `sprites`. Without a `token` there, they use the deployment's secret
      `SPRITES_TOKEN`, sealed `--for api_key`. See `WardrikComputer.Sprites`.
    * With `kubernetes`, they run as pods in a Kubernetes cluster instead, such as
      `kubernetes: {namespace: computers}`. See `WardrikComputer.Kubernetes`. A deployment's
      computers all run in one place, so `sprites` is then passed over.
    * An image from a private registry needs the registry in `sprites.registries`, such as
      `{ghcr.io: GHCR_LOGIN}`, and the deployment's secret it names, `USER:TOKEN`, sealed
      `--for api_key`.
    * Owners can also save computers while the daemon runs. See `WardrikDaemon.OwnedComputers`.
    * A computer no entry in `orgs` lists is the deployment's org's.

  One computer is built in: `linux`, from the `base_template/0` of `WardrikComputer.Sprites` or
  `WardrikComputer.Kubernetes`, whichever computers run on. It can build most projects from
  scratch. An entry named `linux` in `computers` replaces it.
  """

  alias WardrikComputer.Template
  alias WardrikDaemon.Config.Options
  alias WardrikDaemon.Config.Sources

  @enforce_keys [:adapter, :templates]
  defstruct [:adapter, :templates, :storage, runners: []]

  @typedoc """
  Where computers run, what each starts as, and where what agents share is kept, in the shape
  that `WardrikComputer` takes. `runners` holds the workflow runners, which run steps on these
  computers or on this machine. See `WardrikDaemon.Config.Runners`.
  """
  @type t() :: %__MODULE__{
          adapter: {module(), keyword()},
          templates: [{String.t(), keyword()}],
          storage: {module(), keyword()} | nil,
          runners: WardrikDaemon.Config.Runners.t()
        }

  @doc "Returns no computers, on Sprites with its default options."
  @spec none() :: t()
  def none, do: %__MODULE__{adapter: {WardrikComputer.Sprites, []}, templates: []}

  @doc """
  Returns where computers run, from `config.yaml`'s `sprites` and `kubernetes`: Kubernetes when
  `kubernetes` is set, and Sprites otherwise.
  """
  @spec adapter(keyword(), keyword() | nil) :: {module(), keyword()}
  def adapter(sprites, nil), do: {WardrikComputer.Sprites, sprites}
  def adapter(_sprites, kubernetes), do: {WardrikComputer.Kubernetes, kubernetes}

  @doc """
  Returns the computers `section` names, the `adapter` they run on and the `storage` for what
  agents share, or the key that doesn't read.
  """
  @spec read(map(), {module(), keyword()}, {module(), keyword()} | nil) ::
          {:ok, t()} | {:error, String.t()}
  def read(section, {module, _opts} = adapter, storage) do
    with {:ok, declared} <- Options.each(section, &read_template/2) do
      {:ok,
       %__MODULE__{
         adapter: adapter,
         templates: add_built_in(declared, module),
         storage: storage
       }}
    end
  end

  defp add_built_in(declared, module) do
    if List.keymember?(declared, "linux", 0),
      do: declared,
      else: [build_linux(module) | declared]
  end

  @doc """
  Returns the built-in computer `linux` for the adapter `module`, by name, in the shape that
  `templates` holds.
  """
  @spec build_linux(module()) :: {String.t(), keyword()}
  def build_linux(module) do
    template = module.base_template()
    schema = Template.schema()
    {"linux", NimbleOptions.validate!(template, schema)}
  end

  @doc "Returns the name of each computer."
  @spec names(t()) :: [String.t()]
  def names(%__MODULE__{templates: templates}), do: Enum.map(templates, &elem(&1, 0))

  @doc "Replaces each credential a computer's `secrets` names with its reference in `references`."
  @spec refer(t(), %{String.t() => String.t()}) :: t()
  def refer(%__MODULE__{templates: templates} = computers, references) do
    templates =
      for {name, opts} <- templates,
          do: {name, Keyword.update!(opts, :secrets, &Sources.refer(&1, references))}

    %{computers | templates: templates}
  end

  @doc "Returns the `WardrikComputer.Template` options that `computer` gives, or what's wrong with them."
  @spec read_template(String.t(), term()) :: {:ok, keyword()} | {:error, String.t()}
  def read_template(name, computer) when is_map(computer) do
    path = "computers.#{name}"
    schema = Template.schema()

    with {:ok, opts} <- Options.convert(computer, schema, path),
         {:ok, opts} <- Sources.put(opts, :secrets, path),
         do: Options.validate_schema(opts, schema, path)
  end

  def read_template(name, _computer),
    do: {:error, "computers.#{name}: is a computer's keys, with an image"}
end
