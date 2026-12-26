defmodule WardrikDaemon.BrokerLink do
  @moduledoc """
  Links the deployment to a credential broker, so that the broker gives the deployment's agents
  credentials. `wardrik broker connect` uses it.

  A person approves the link in their browser, signed in to the broker. Any broker can serve the
  link at one URL, in these steps:

    1. `start/2` posts `{"name": NAME}` to the URL. The broker answers `200` with a
       `device_code`, a `user_code`, a `verification_uri`, the seconds until the link expires as
       `expires_in`, and the seconds to wait between polls as `interval`. The answer may also give
       a `verification_uri_complete`, a link that carries the user code.
    2. The person opens the link, checks that the page shows the same user code, and approves the
       deployment.
    3. `poll/1` posts `{"device_code": CODE}` to the same URL. Until the person approves, the
       broker answers `400` with an `error`:
       * `authorization_pending` means that the person hasn't approved yet.
       * `slow_down` asks for 5 more seconds between polls.
       * `access_denied` means that the person refused the link.
       * `expired_token` means that the link expired.
    4. Once the person approves, the broker answers `200` with
       `{"broker": {"url": URL, "secret": SECRET, "credentials": [NAME, ...]}}`. These are the
       settings that `config.yaml`'s `broker` takes. See `WardrikDaemon.BrokerLink.Settings`.
  """

  alias WardrikDaemon.BrokerLink.Settings

  @enforce_keys [:url, :device_code, :user_code, :link, :interval, :expires_at]
  defstruct @enforce_keys

  @typedoc """
  A link that waits for a person to approve it. `:link` is the page where the person approves it,
  and `:expires_at` is when it expires, in monotonic seconds.
  """
  @type t() :: %__MODULE__{
          url: String.t(),
          device_code: String.t(),
          user_code: String.t(),
          link: String.t(),
          interval: non_neg_integer(),
          expires_at: integer()
        }

  @slow_down 5
  @default_interval 5

  @doc "Asks the broker at `url` for a link that names the deployment `name`."
  @spec start(String.t(), String.t()) :: {:ok, t()} | {:error, String.t()}
  def start(url, name) do
    with {:ok, answer} <- post(url, %{name: name}) do
      read_link(url, answer)
    end
  end

  @doc """
  Asks the broker once whether the person approved `link`. Returns the broker's settings, or
  `{:wait, link}` with the interval to wait before the next poll, or why the link ended.
  """
  @spec poll(t()) :: {:ok, Settings.t()} | {:wait, t()} | {:error, String.t()}
  def poll(%__MODULE__{} = link) do
    with {:ok, answer} <- post(link.url, %{device_code: link.device_code}) do
      read_poll(link, answer)
    end
  end

  @doc "Polls the broker every interval until the person approves `link`, refuses it, or it expires."
  @spec await(t()) :: {:ok, Settings.t()} | {:error, String.t()}
  def await(%__MODULE__{} = link) do
    if System.monotonic_time(:second) >= link.expires_at,
      do: {:error, "The link expired before anyone approved it. Run the command again."},
      else: wait_and_poll(link)
  end

  defp wait_and_poll(link) do
    Process.sleep(link.interval * 1_000)

    case poll(link) do
      {:wait, link} -> await(link)
      ended -> ended
    end
  end

  defp post(url, body) do
    case Req.post(url, json: body, retry: false, receive_timeout: 15_000) do
      {:ok, %Req.Response{status: 200, body: %{} = answer}} ->
        {:ok, {:approved, answer}}

      {:ok, %Req.Response{body: %{"error" => error}}} when is_binary(error) ->
        {:ok, {:error, error}}

      {:ok, %Req.Response{status: status}} ->
        {:error, "The broker answered #{status}."}

      {:error, exception} ->
        {:error, "The broker can't be reached: #{Exception.message(exception)}"}
    end
  end

  defp read_link(url, {:approved, answer}) do
    case answer do
      %{"device_code" => code, "user_code" => user_code, "verification_uri" => page} = answer
      when is_binary(code) and is_binary(user_code) and is_binary(page) ->
        {:ok,
         %__MODULE__{
           url: url,
           device_code: code,
           user_code: user_code,
           link: read_page(answer, page),
           interval: read_interval(answer),
           expires_at: System.monotonic_time(:second) + read_expiry(answer)
         }}

      _other ->
        {:error, "The broker's answer has no device_code, user_code or verification_uri."}
    end
  end

  defp read_link(_url, {:error, error}), do: {:error, "The broker refused the link: #{error}."}

  defp read_page(%{"verification_uri_complete" => page}, _page) when is_binary(page), do: page
  defp read_page(_answer, page), do: page

  defp read_interval(%{"interval" => seconds}) when is_integer(seconds) and seconds >= 0,
    do: seconds

  defp read_interval(_answer), do: @default_interval

  defp read_expiry(%{"expires_in" => seconds}) when is_integer(seconds) and seconds > 0,
    do: seconds

  defp read_expiry(_answer), do: 600

  defp read_poll(_link, {:approved, answer}), do: Settings.read(answer)
  defp read_poll(link, {:error, "authorization_pending"}), do: {:wait, link}

  defp read_poll(link, {:error, "slow_down"}),
    do: {:wait, %{link | interval: link.interval + @slow_down}}

  defp read_poll(_link, {:error, "access_denied"}),
    do: {:error, "The link was refused in the browser, so nothing changed."}

  defp read_poll(_link, {:error, "expired_token"}),
    do: {:error, "The link expired before anyone approved it. Run the command again."}

  defp read_poll(_link, {:error, error}), do: {:error, "The broker refused the link: #{error}."}
end
