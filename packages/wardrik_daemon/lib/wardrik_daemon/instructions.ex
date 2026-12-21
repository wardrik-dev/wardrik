defmodule WardrikDaemon.Instructions do
  @moduledoc """
  Instructions that belong to the release. An agent file names them with `base`, and its own body
  follows them:

      ---
      base: assistant
      tools: [assistant]
      ---
      The people here sell bikes. Offer them one idea at a time.

    * `assistant` - the instructions of the assistant that `wardrik init` writes: how it turns what
      people ask for into workers, and a playbook of the shapes of work that run well.

  Each release keeps them up to date, so an upgrade gives the agent the new instructions without an
  edit to its file. To change them, remove `base` and write the whole instructions in the body.
  """

  @assistant_path Application.app_dir(:wardrik_daemon, "priv/front_door.md")
  @external_resource @assistant_path
  @bases %{"assistant" => File.read!(@assistant_path)}

  @doc "Returns the instructions that `name` stands for."
  @spec fetch(String.t()) :: {:ok, String.t()} | :error
  def fetch(name), do: Map.fetch(@bases, name)

  @doc "Returns the names that `base` takes."
  @spec list_names() :: [String.t()]
  def list_names, do: Map.keys(@bases)

  @doc """
  Returns the instructions of the agent file whose `base` is `name` and whose body is `body`: the
  release's instructions, then the body.
  """
  @spec join(String.t(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def join(name, body) do
    case fetch(name) do
      {:ok, base} -> {:ok, join_text(base, body)}
      :error -> {:error, refuse(name)}
    end
  end

  defp join_text(base, body) do
    [base, body]
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("\n\n")
  end

  defp refuse(name) do
    names = Enum.join(list_names(), ", ")
    "sets base to #{inspect(name)}, which isn't built in. The built-in bases are: #{names}"
  end
end
