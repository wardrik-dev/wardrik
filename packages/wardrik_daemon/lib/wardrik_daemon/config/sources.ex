defmodule WardrikDaemon.Config.Sources do
  @moduledoc """
  Reads where secrets come from in `rest`'s `auth` and `computers`' `secrets`:
  `{credential: NAME}` or `{key: NAME}`.
  """

  alias WardrikDaemon.Config.Options

  @type source() :: {:credential, String.t()} | {:key, String.t()}

  @doc """
  Replaces the map under `opts`' `key` with the source of each name in it. `path` is where `key`
  sits in `config.yaml`, such as `rest.github`, and errors start with it. `read` reads one source,
  or returns `:error`.
  """
  @spec put(keyword(), atom(), String.t(), (term() -> {:ok, term()} | :error)) ::
          {:ok, keyword()} | {:error, String.t()}
  def put(opts, key, path, read \\ &parse/1) do
    map = Keyword.get(opts, key, %{})

    with {:ok, sources} <- read(map, "#{path}.#{key}", read),
         do: {:ok, Keyword.put(opts, key, sources)}
  end

  defp read(map, path, read) when is_map(map) do
    with {:ok, sources} <- Options.each(map, &name_error(&1, read.(&2), path)),
         do: {:ok, Map.new(sources)}
  end

  defp read(_other, path, _read), do: {:error, "#{path}: is a source for each name"}

  @doc "Reads one source."
  @spec parse(term()) :: {:ok, source()} | :error
  def parse(%{"credential" => name}) when is_binary(name), do: {:ok, {:credential, name}}
  def parse(%{"key" => name}) when is_binary(name), do: {:ok, {:key, name}}
  def parse(_other), do: :error

  @doc "Replaces each credential's name with its reference in `references`, if it has one."
  @spec refer(%{String.t() => term()}, %{String.t() => String.t()}) :: %{String.t() => term()}
  def refer(sources, references),
    do: Map.new(sources, fn {place, source} -> {place, refer_source(source, references)} end)

  defp refer_source({:credential, name}, references),
    do: {:credential, Map.get(references, name, name)}

  defp refer_source(source, _references), do: source

  defp name_error(_name, {:ok, source}, _path), do: {:ok, source}

  defp name_error(name, :error, path),
    do: {:error, "#{path}.#{name}: is {credential: NAME} or {key: NAME}"}
end
