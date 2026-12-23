defmodule Wardrik.Workflows.Triggered do
  @moduledoc false

  @behaviour Wardrik.Triggers.Target

  alias Wardrik.Error
  alias Wardrik.Operations.Workflows
  alias Wardrik.Principal
  alias Wardrik.Triggers.Target.Ask
  alias Wardrik.Triggers.Target.Fired
  alias Wardrik.Triggers.Target.Secret

  @impl Wardrik.Triggers.Target
  def ask(%Ask{agent: reference, trigger: trigger, body: body}, wardrik) do
    case Workflows.start_triggered(wardrik, reference, trigger, body) do
      {:ok, _run} -> :asked
      {:error, %Error{type: :not_found}} -> :no_agent
      {:error, %Error{message: message}} -> {:error, message}
    end
  end

  @impl Wardrik.Triggers.Target
  def handle_fired(%Fired{}, _wardrik), do: :ok

  @impl Wardrik.Triggers.Target
  def resolve_secret(%Secret{}, %Wardrik{vault_keys: []}), do: :error

  def resolve_secret(%Secret{agent: reference, name: name}, wardrik) do
    {owner, _name} = Wardrik.Owned.parse_reference(reference)
    vault = Wardrik.vault(wardrik)

    case Wardrik.Vault.fetch(vault, %Principal{id: owner}, name, kind: :signing_secret) do
      {:ok, secret} -> {:ok, secret}
      _none -> :error
    end
  end
end
