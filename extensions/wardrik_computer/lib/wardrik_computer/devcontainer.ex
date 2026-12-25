defmodule WardrikComputer.Devcontainer do
  @moduledoc """
  Reads a `devcontainer.json` into a template's options, so a repository's own development
  container becomes a computer.

      {:ok, opts} = WardrikComputer.Devcontainer.read(File.read!(".devcontainer/devcontainer.json"))
      template = WardrikComputer.Template.new!(:app, opts)

  It reads two keys:

    * `image` becomes the template's `:image`.
    * `postCreateCommand` becomes its `:setup`. A string is one command. A list is one command and
      its arguments. An object's values are commands, in the order the file lists them.

  Comments and trailing commas are allowed, as in the files that editors write. Other keys, such as
  `features` and `forwardPorts`, are left out. A template's setup runs before any repository is in
  the computer, so a `postCreateCommand` that needs the repository's files fails there.
  """

  @doc """
  Returns the template options that `text`, a `devcontainer.json`, describes. If the file builds
  its image from a Dockerfile or a Compose file, the error says to name a pushed image instead.
  """
  @spec read(String.t()) :: {:ok, keyword()} | {:error, String.t()}
  def read(text) do
    with {:ok, fields} <- decode(text), do: build(fields)
  end

  defp decode(text) do
    decoders = [object_finish: &finish_object/2]

    decoded =
      text
      |> strip("")
      |> JSON.decode(nil, decoders)

    case decoded do
      {:error, _reason} -> invalid()
      {decoded, nil, rest} -> check_rest(decoded, String.trim(rest))
    end
  end

  defp finish_object(pairs, outer), do: {{:ordered, Enum.reverse(pairs)}, outer}

  defp check_rest({:ordered, pairs}, ""), do: {:ok, Map.new(pairs)}
  defp check_rest(_decoded, ""), do: {:error, "devcontainer.json must hold one object."}
  defp check_rest(_decoded, _rest), do: invalid()

  defp invalid, do: {:error, "devcontainer.json isn't valid JSON."}

  defp build(%{"image" => image} = fields) when is_binary(image) and image != "" do
    with {:ok, setup} <- read_commands(fields["postCreateCommand"]),
         do: {:ok, [image: image, setup: setup]}
  end

  defp build(_fields) do
    {:error,
     "devcontainer.json names no image. A computer can't build one from a Dockerfile or a " <>
       "Compose file: push the image to a registry, and name it in devcontainer.json's image."}
  end

  defp read_commands(nil), do: {:ok, []}
  defp read_commands(command) when is_binary(command), do: {:ok, [command]}

  defp read_commands([_first | _rest] = argv) do
    if Enum.all?(argv, &is_binary/1),
      do: {:ok, [Enum.map_join(argv, " ", &quote_argument/1)]},
      else: refuse_commands()
  end

  defp read_commands({:ordered, named}) do
    read = Enum.map(named, fn {_name, command} -> read_commands(command) end)

    case Enum.find(read, &match?({:error, _message}, &1)) do
      nil -> {:ok, Enum.flat_map(read, fn {:ok, commands} -> commands end)}
      error -> error
    end
  end

  defp read_commands(_command), do: refuse_commands()

  defp refuse_commands,
    do: {:error, "devcontainer.json's postCreateCommand must be a string, a list or an object."}

  defp quote_argument(argument), do: "'" <> String.replace(argument, "'", "'\\''") <> "'"

  defp strip("", kept), do: kept

  defp strip("//" <> rest, kept) do
    rest
    |> skip_line()
    |> strip(kept)
  end

  defp strip("/*" <> rest, kept) do
    rest
    |> skip_block()
    |> strip(kept)
  end

  defp strip("\"" <> rest, kept), do: copy_string(rest, kept <> "\"")

  defp strip("," <> rest, kept) do
    case String.trim_leading(rest) do
      "}" <> _after -> strip(rest, kept)
      "]" <> _after -> strip(rest, kept)
      _other -> strip(rest, kept <> ",")
    end
  end

  defp strip(<<char::utf8, rest::binary>>, kept), do: strip(rest, kept <> <<char::utf8>>)

  defp copy_string("", kept), do: kept

  defp copy_string("\\" <> <<char::utf8, rest::binary>>, kept),
    do: copy_string(rest, kept <> "\\" <> <<char::utf8>>)

  defp copy_string("\"" <> rest, kept), do: strip(rest, kept <> "\"")

  defp copy_string(<<char::utf8, rest::binary>>, kept),
    do: copy_string(rest, kept <> <<char::utf8>>)

  defp skip_line(text) do
    case String.split(text, "\n", parts: 2) do
      [_comment, rest] -> "\n" <> rest
      [_comment] -> ""
    end
  end

  defp skip_block(text) do
    case String.split(text, "*/", parts: 2) do
      [_comment, rest] -> rest
      [_comment] -> ""
    end
  end
end
