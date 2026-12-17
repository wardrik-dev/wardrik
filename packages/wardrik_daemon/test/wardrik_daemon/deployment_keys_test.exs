defmodule WardrikDaemon.DeploymentKeysTest do
  use ExUnit.Case, async: true

  alias Wardrik.Keys.Request
  alias Wardrik.Principal
  alias WardrikDaemon.DeploymentKeys

  test "gives the deployment's keys to the deployment, and to no one else" do
    vault = fn name -> if name == "MEDIA_TOKEN", do: {:ok, "s3cret"}, else: :error end
    [keys: {DeploymentKeys, opts}, principal: deployment] = DeploymentKeys.build_options(vault)

    request = %Request{name: "MEDIA_TOKEN", principal: deployment}
    assert DeploymentKeys.fetch(request, opts) == {:ok, "s3cret"}
    assert DeploymentKeys.fetch(%{request | name: "OTHER"}, opts) == {:error, :not_found}

    for principal <- [nil, %Principal{id: "acme"}] do
      assert DeploymentKeys.fetch(%{request | principal: principal}, opts) == {:error, :not_found}
    end
  end
end
