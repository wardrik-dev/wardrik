defmodule WardrikDaemon.ModelCatalog do
  @moduledoc """
  Lists the model providers that the daemon can call, and their models.
  """

  @doc "Returns each provider that has models, with the name of the secret that holds its API key."
  @spec list_providers() :: [{atom(), String.t()}]
  def list_providers do
    for provider <- ReqLLM.Providers.list(),
        list_models(provider) != [],
        do: {provider, ReqLLM.Keys.env_var_name(provider)}
  end

  @doc "Returns the provider's models, with the newest first. Leaves out the models it has retired."
  @spec list_models(atom()) :: [LLMDB.Model.t()]
  def list_models(provider) do
    provider
    |> LLMDB.models()
    |> Enum.reject(&(&1.deprecated or &1.retired or (&1.capabilities || %{})[:chat] == false))
    |> Enum.sort_by(&(&1.release_date || ""), :desc)
  end

  @doc """
  Returns the names and IDs of the models that an agent can use with the secrets named in `held`.

      [{"Anthropic: Claude Haiku 4.5", "anthropic:claude-haiku-4-5"}]

  Leaves out the models that can't call tools, and the `:batch` versions, which answer later and not
  in a conversation.
  """
  @spec list_choices([String.t()]) :: [{String.t(), String.t()}]
  def list_choices(held) do
    for {provider, secret} <- list_providers(),
        secret in held,
        model <- list_models(provider),
        converses?(model),
        do: {"#{name_provider(provider)}: #{model.name || model.id}", "#{provider}:#{model.id}"}
  end

  defp converses?(model) do
    tools? = get_in(model.capabilities || %{}, [:tools, :enabled])
    tools? == true and not String.ends_with?(model.id, ":batch")
  end

  defp name_provider(provider) do
    case LLMDB.provider(provider) do
      {:ok, %{name: name}} when is_binary(name) -> name
      _unnamed -> Atom.to_string(provider)
    end
  end
end
