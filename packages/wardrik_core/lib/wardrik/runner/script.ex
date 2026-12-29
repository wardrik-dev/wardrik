defmodule Wardrik.Runner.Script do
  @moduledoc """
  Builds the shell script that runs a `Wardrik.Runner.Step`, and reads the outputs it writes.

  Use it when you write a `Wardrik.Runner`. [Run
  workflows](https://hexdocs.pm/wardrik/workflows.html) introduces workflows and their steps.

  The script that `build/2` returns:

    1. Creates `directory`, and sets `WARDRIK_OUTPUT` and `WARDRIK_SUMMARY` to the files
       `output` and `summary` in it.
    2. Changes to the step's `directory`, if it has one.
    3. Runs the step's script with `bash -e -o pipefail`, or with `sh -e` where there's no
       `bash`, so the first command that fails stops it.
    4. Exits with the step's exit status.

  The step's script is written to a file in `directory` first, so it can hold any text.
  """

  alias Wardrik.Runner.Step

  @doc """
  Returns a script that runs `step` and keeps its outputs in `directory`, which is unique to the
  step's `key`.
  """
  @spec build(Step.t(), String.t()) :: String.t()
  def build(%Step{} = step, directory) do
    delimiter = "WARDRIK_SCRIPT_" <> digest(step.key)
    enter = enter_directory(step.directory)

    """
    mkdir -p #{quote_text(directory)}
    export WARDRIK_OUTPUT=#{quote_text(directory <> "/output")}
    export WARDRIK_SUMMARY=#{quote_text(directory <> "/summary")}
    : > "$WARDRIK_OUTPUT"
    : > "$WARDRIK_SUMMARY"
    cat > #{quote_text(directory <> "/script")} <<'#{delimiter}'
    #{step.script}
    #{delimiter}
    #{enter}if command -v bash >/dev/null 2>&1; then
      bash -e -o pipefail #{quote_text(directory <> "/script")}
    else
      sh -e #{quote_text(directory <> "/script")}
    fi
    """
  end

  @doc """
  Reads the outputs that a script writes to `$WARDRIK_OUTPUT`: `name=value` lines, and values on
  several lines between `name<<DELIMITER` and a line that holds only `DELIMITER`.

      Wardrik.Runner.Script.read_outputs("verdict=pass\\nnotes<<EOF\\nTwo lines\\nof notes\\nEOF\\n")
      #=> %{"verdict" => "pass", "notes" => "Two lines\\nof notes"}

  Lines that are neither are skipped. A later value replaces an earlier one with the same name.
  """
  @spec read_outputs(String.t()) :: %{String.t() => String.t()}
  def read_outputs(text) do
    text
    |> String.split(["\r\n", "\n"])
    |> read_lines(%{})
  end

  defp read_lines([], outputs), do: outputs

  defp read_lines([line | rest], outputs) do
    case Regex.run(~r/\A([A-Za-z_][A-Za-z0-9_-]*)(<<|=)(.*)\z/s, line, capture: :all_but_first) do
      [name, "=", value] -> read_lines(rest, Map.put(outputs, name, value))
      [name, "<<", delimiter] -> read_block(rest, name, delimiter, outputs)
      nil -> read_lines(rest, outputs)
    end
  end

  defp read_block(lines, name, delimiter, outputs) do
    {value, rest} = Enum.split_while(lines, &(&1 != delimiter))
    text = Enum.join(value, "\n")
    after_block = Enum.drop(rest, 1)
    read_lines(after_block, Map.put(outputs, name, text))
  end

  defp enter_directory(nil), do: ""
  defp enter_directory(directory), do: "cd #{quote_text(directory)}\n"

  defp digest(key) do
    :sha256
    |> :crypto.hash(key)
    |> binary_part(0, 8)
    |> Base.encode16()
  end

  defp quote_text(text), do: "'" <> String.replace(text, "'", ~S('"'"')) <> "'"
end
