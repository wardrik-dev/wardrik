defmodule WardrikDaemon.CLI.Broker do
  @moduledoc false

  alias WardrikDaemon.BrokerLink
  alias WardrikDaemon.BrokerLink.Settings
  alias WardrikDaemon.CLI.Access
  alias WardrikDaemon.CLI.Browser
  alias WardrikDaemon.CLI.Command
  alias WardrikDaemon.CLI.Context
  alias WardrikDaemon.CLI.Restart
  alias WardrikDaemon.CLI.Terminal
  alias WardrikDaemon.Dirs
  alias WardrikDaemon.Setup

  @secret "BROKER_SECRET"

  @doc "Returns the commands on the credential broker."
  @spec commands() :: [Command.t()]
  def commands do
    [
      %Command{
        name: "broker connect",
        group: "Brokers",
        arguments: "URL",
        switches: [name: :string, yes: :boolean],
        count: 1,
        summary: "link the deployment to a credential broker, approved in your browser",
        details: [
          "URL is the broker's link URL. The command shows a link and a code. Open the link,",
          "sign in to the broker, check that the page shows the same code, and approve. Then the",
          "broker gives the deployment its settings: the command seals the broker's secret as",
          "#{@secret}, writes broker in config.yaml, and restarts the daemon.",
          "--name NAME is how the broker lists this deployment. It's the machine's name unless",
          "you give one. --yes replaces a broker that config.yaml already has without asking."
        ],
        run: &connect/3
      }
    ]
  end

  defp connect([url], flags, cx) do
    with :ok <- confirm_replace(cx, flags),
         name = read_name(flags),
         {:ok, link} <- BrokerLink.start(url, name),
         :ok <- show_link(cx, link),
         {:ok, settings} <- await(cx, link),
         :ok <- seal(cx, settings),
         {:ok, done} <- write_broker(cx, settings),
         wrote = list_written(done),
         :ok <- Restart.reload(cx, wrote),
         do: show_linked(cx, settings)
  end

  defp confirm_replace(cx, flags) do
    path = Dirs.config(cx.dirs, "config.yaml")

    case YamlElixir.read_from_file(path) do
      {:ok, %{"broker" => _broker}} -> ask_replace(cx, flags)
      _none -> :ok
    end
  end

  defp ask_replace(_cx, %{yes: true}), do: :ok

  defp ask_replace(%{terminal: %{input?: true}}, _flags) do
    if Owl.IO.confirm(message: "config.yaml already has a broker. Replace it?", default: false),
      do: :ok,
      else: {:error, "The broker in config.yaml is unchanged."}
  end

  defp ask_replace(cx, _flags),
    do:
      {:error,
       "config.yaml already has a broker. To replace it without a terminal, give --yes: #{cx.program} broker connect URL --yes"}

  defp read_name(%{name: name}), do: name

  defp read_name(_flags) do
    {:ok, host} = :inet.gethostname()
    to_string(host)
  end

  defp show_link(cx, link) do
    Context.puts(cx, "Open this link, sign in to the broker, and approve this deployment:")
    Context.puts(cx, Owl.Data.tag(link.link, :cyan))

    Context.puts(cx, [
      "Check that the page shows the code ",
      Owl.Data.tag(link.user_code, :bright),
      "."
    ])

    _opened = Browser.open(cx.env, link.link)
    :ok
  end

  defp await(cx, link) do
    Terminal.spinning(cx.terminal, "Waiting for you to approve the link", fn ->
      BrokerLink.await(link)
    end)
  end

  defp seal(cx, %Settings{secret: secret}),
    do:
      Access.seal(cx,
        owner: "deployment",
        name: @secret,
        value: secret,
        purpose: "signing_secret"
      )

  defp write_broker(cx, %Settings{url: url, credentials: credentials}) do
    broker = %{"url" => url, "secret" => "${#{@secret}}", "credentials" => credentials}
    text = Ymlr.Encode.to_s!(broker)
    Setup.apply([{:section, "config.yaml", "broker", text <> "\n"}], cx.dirs)
  end

  defp list_written(done), do: for({:wrote, path} <- done, do: path)

  defp show_linked(cx, settings) do
    answer = %{
      "url" => settings.url,
      "credentials" => settings.credentials,
      "secret" => @secret
    }

    Context.show(cx, answer, fn _answer ->
      names = Enum.join(settings.credentials, ", ")
      Context.puts(cx, "Linked to the broker at #{settings.url}. It answers #{names}.")
      Context.puts(cx, "#{cx.program} doctor checks that the daemon reaches the broker.")
    end)
  end
end
