defmodule WardrikDaemon.CLI.ContextTest do
  use ExUnit.Case, async: true

  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.Client

  @moduletag :tmp_dir

  defp client(env, tmp_dir) do
    env
    |> Map.merge(%{"WARDRIK_CONFIG_DIR" => tmp_dir, "WARDRIK_DATA_HOME" => tmp_dir})
    |> Context.new()
    |> Context.client()
  end

  test "reads the token from WARDRIK_URL", %{tmp_dir: tmp_dir} do
    assert {:ok, %Client{url: "https://agents.example.com", secret: "wdk_abc"}} =
             client(%{"WARDRIK_URL" => "https://wdk_abc@agents.example.com"}, tmp_dir)

    assert {:ok, %Client{url: "http://127.0.0.1:4747/", secret: "wdk_a/b"}} =
             client(%{"WARDRIK_URL" => "http://wdk_a%2Fb@127.0.0.1:4747/"}, tmp_dir)
  end

  test "sends WARDRIK_TOKEN to WARDRIK_URL", %{tmp_dir: tmp_dir} do
    assert {:ok, %Client{url: "https://agents.example.com", secret: "wdk_abc"}} =
             client(
               %{"WARDRIK_URL" => "https://agents.example.com", "WARDRIK_TOKEN" => "wdk_abc"},
               tmp_dir
             )
  end

  test "refuses a token in both places", %{tmp_dir: tmp_dir} do
    assert {:error, "WARDRIK_URL and WARDRIK_TOKEN both carry a token." <> _how} =
             client(
               %{
                 "WARDRIK_URL" => "https://wdk_abc@agents.example.com",
                 "WARDRIK_TOKEN" => "wdk_abc"
               },
               tmp_dir
             )
  end

  test "reads the token as the password, with any name, or as the name", %{tmp_dir: tmp_dir} do
    for url <- [
          "https://:wdk_abc@agents.example.com",
          "https://me:wdk_abc@agents.example.com",
          "https://wdk_abc:@agents.example.com"
        ] do
      assert {:ok, %Client{url: "https://agents.example.com", secret: "wdk_abc"}} =
               client(%{"WARDRIK_URL" => url}, tmp_dir)
    end
  end

  test "uses cli_token for a URL without a token", %{tmp_dir: tmp_dir} do
    assert {:error, "The daemon hasn't started here yet" <> _how} =
             client(%{"WARDRIK_URL" => "https://agents.example.com"}, tmp_dir)
  end
end
