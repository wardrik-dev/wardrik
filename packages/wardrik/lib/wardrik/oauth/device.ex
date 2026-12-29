defmodule Wardrik.OAuth.Device do
  @moduledoc """
  Device sign-in (RFC 8628): the user enters a code on any device.

  It's one of the two ways that a user signs in through `Wardrik.OAuth`. `Wardrik.OAuth.Browser`
  is the other. [Credentials](credentials.md) introduces sign-in.
  """

  alias Wardrik.OAuth.Metadata
  alias Wardrik.OAuth.Provider
  alias Wardrik.OAuth.Request
  alias Wardrik.OAuth.Token

  @grant "urn:ietf:params:oauth:grant-type:device_code"
  @longest_seconds 1800

  @enforce_keys [:device_code, :user_code, :verification_uri, :expires_in, :interval]
  defstruct [:device_code, :user_code, :verification_uri, :expires_in, :interval]

  @typedoc "The code the server gave and where to enter it."
  @type t() :: %__MODULE__{
          device_code: String.t(),
          user_code: String.t(),
          verification_uri: String.t(),
          expires_in: pos_integer(),
          interval: non_neg_integer()
        }

  @typedoc "The result of one poll."
  @type poll() :: {:ok, Token.t()} | :pending | :slow_down | {:retry, term()} | {:error, term()}

  @doc "Requests a code for the principal to enter."
  @spec request(Metadata.t(), Provider.t(), keyword()) :: {:ok, t()} | {:error, term()}
  def request(%Metadata{device_authorization_endpoint: nil, issuer: issuer}, _provider, _req),
    do: {:error, {:no_device_flow, issuer}}

  def request(%Metadata{} = metadata, %Provider{} = provider, req_options) do
    form =
      %{}
      |> Request.present("scope", Enum.join(provider.scopes, " "))
      |> Request.present("resource", provider.resource)

    case Request.post_as(
           metadata.device_authorization_endpoint,
           form,
           [as: provider] ++ req_options
         ) do
      {:ok, 200, body} -> read(body)
      {:ok, status, body} -> {:error, Request.refusal(status, body)}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Polls the token endpoint once to see if the principal has entered the `:device` code.

      Device.poll(metadata, provider, device: device, req_options: req_options)
  """
  @spec poll(Metadata.t(), Provider.t(), device: t(), req_options: keyword()) :: poll()
  def poll(%Metadata{} = metadata, %Provider{} = provider, args) do
    %__MODULE__{} = device = Keyword.fetch!(args, :device)

    form =
      %{}
      |> Map.merge(%{"grant_type" => @grant, "device_code" => device.device_code})
      |> Request.present("resource", provider.resource)

    metadata.token_endpoint
    |> Request.post_as(form, [as: provider] ++ Keyword.fetch!(args, :req_options))
    |> handle_poll(metadata.token_endpoint)
  end

  @doc "Returns milliseconds to wait before the next poll. Adds 5 seconds after `:slow_down`."
  @spec next_interval(poll(), non_neg_integer()) :: non_neg_integer()
  def next_interval(:slow_down, interval_ms), do: interval_ms + :timer.seconds(5)
  def next_interval(_poll, interval_ms), do: interval_ms

  defp handle_poll({:ok, _status, %{"error" => "authorization_pending"}}, _endpoint), do: :pending
  defp handle_poll({:ok, _status, %{"error" => "slow_down"}}, _endpoint), do: :slow_down

  defp handle_poll({:ok, _status, %{"error" => "access_denied"}}, _endpoint),
    do: {:error, :access_denied}

  defp handle_poll({:ok, _status, %{"error" => "expired_token"}}, _endpoint),
    do: {:error, :expired}

  defp handle_poll({:ok, status, _body}, _endpoint) when status >= 500,
    do: {:retry, {:http, status}}

  defp handle_poll({:ok, status, body}, endpoint), do: Token.from_response(status, body, endpoint)
  defp handle_poll({:error, {:unreachable, reason}}, _endpoint), do: {:retry, reason}
  defp handle_poll({:error, reason}, _endpoint), do: {:error, reason}

  defp read(%{"device_code" => device_code, "user_code" => user_code} = body) do
    case {body["verification_uri"] || body["verification_url"], body["expires_in"]} do
      {uri, expires_in} when is_binary(uri) and is_integer(expires_in) and expires_in > 0 ->
        {:ok,
         %__MODULE__{
           device_code: device_code,
           user_code: user_code,
           verification_uri: uri,
           expires_in: min(expires_in, @longest_seconds),
           interval: interval(body["interval"])
         }}

      _missing ->
        {:error, :device_unreadable}
    end
  end

  defp read(_body), do: {:error, :device_unreadable}

  defp interval(seconds) when is_integer(seconds) and seconds >= 0, do: seconds
  defp interval(_absent), do: 5
end
