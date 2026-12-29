defmodule Wardrik.Triggers.Webhook do
  @moduledoc """
  Verifies webhook requests against a trigger's secret.

  [Triggers](triggers.md) introduces webhooks.

      :ok =
        Wardrik.Triggers.Webhook.verify(request,
          verify: :shared,
          secret: "s3cret",
          now: DateTime.utc_now()
        )

    * `:shared` - the request sends `Authorization: Bearer SECRET`, or `:path_secret`.
    * `:standard` - the request carries a [Standard Webhooks](https://www.standardwebhooks.com/)
      signature. A signature over five minutes old fails.
    * a `Wardrik.Triggers.Webhook.Hmac` - the request carries the HMAC-SHA256 of its body, in
      hexadecimal, in the header that the `Hmac` names.

  ## Repeated requests

  Each request has an ID, which `id/1` returns. The ID is the request's `Idempotency-Key` header,
  or else its `webhook-id` header, or else a SHA-256 of its body. `Wardrik.Triggers.deliver/2`
  asks the agent once for each ID among the last 500 requests that the trigger delivered. A
  service that sends the same request again therefore asks the agent only once.
  """

  alias Wardrik.Triggers.Webhook.Hmac

  @tolerance 300
  @body 32_768

  @typedoc "A request: its raw `body`, its `headers` with lowercase names, and an optional `path_secret`."
  @type request() :: %{
          required(:body) => String.t(),
          required(:headers) => %{String.t() => String.t()},
          optional(:path_secret) => String.t() | nil
        }

  @doc "Returns `:ok` if `request` verifies against `:secret`, or `{:error, reason}`."
  @spec verify(request(),
          verify: :shared | :standard | Hmac.t(),
          secret: String.t(),
          now: DateTime.t()
        ) :: :ok | {:error, String.t()}
  def verify(request, args) do
    handle_verify(
      Keyword.fetch!(args, :verify),
      Keyword.fetch!(args, :secret),
      request,
      Keyword.fetch!(args, :now)
    )
  end

  defp handle_verify(:shared, secret, request, _now) do
    presented = bearer(request.headers["authorization"]) || Map.get(request, :path_secret)

    if same?(presented, secret),
      do: :ok,
      else: {:error, "it doesn't present the secret"}
  end

  defp handle_verify(:standard, secret, %{headers: headers, body: body}, now) do
    with {:ok, id} <- header(headers, "webhook-id"),
         {:ok, timestamp} <- header(headers, "webhook-timestamp"),
         {:ok, signatures} <- header(headers, "webhook-signature"),
         :ok <- recent(timestamp, now) do
      expected = signature(secret, "#{id}.#{timestamp}.#{body}")

      sent = String.split(signatures, " ")

      if Enum.any?(sent, &same?(&1, "v1," <> expected)),
        do: :ok,
        else: {:error, "its signature doesn't match"}
    end
  end

  defp handle_verify(%Hmac{header: name, prefix: prefix}, secret, request, _now) do
    header_name = String.downcase(name)

    with {:ok, presented} <- header(request.headers, header_name) do
      expected = prefix <> hex_signature(secret, request.body)

      if same?(presented, expected),
        do: :ok,
        else: {:error, "its signature doesn't match"}
    end
  end

  @doc """
  Returns the Standard Webhooks headers that sign `body` with `secret`, for
  `verify/2` with `verify: :standard` to check.

      Wardrik.Triggers.Webhook.sign("whsec_...", body)
      #=> [{"webhook-id", "msg_..."}, {"webhook-timestamp", "1731715200"}, {"webhook-signature", "v1,..."}]
  """
  @spec sign(String.t(), String.t()) :: [{String.t(), String.t()}]
  def sign(secret, body), do: sign([secret], body, [])

  @doc """
  Returns the Standard Webhooks headers that sign `body` with each of `secrets`. The
  `webhook-signature` header lists one signature for each secret, separated by spaces, so a
  receiver that holds any one of the secrets verifies the request. Sign with the new and the old
  secret while you rotate.

      Wardrik.Triggers.Webhook.sign(["whsec_new...", "whsec_old..."], body, [])
      #=> [{"webhook-id", "msg_..."}, {"webhook-timestamp", "1731715200"}, {"webhook-signature", "v1,... v1,..."}]

  ## Options

    * `:now` - the `DateTime` to sign at. The current time unless set.
  """
  @spec sign([String.t(), ...], String.t(), now: DateTime.t()) :: [{String.t(), String.t()}]
  def sign([_first | _rest] = secrets, body, opts) do
    opts = Keyword.validate!(opts, [:now])
    random = :crypto.strong_rand_bytes(16)
    id = "msg_" <> Base.url_encode64(random, padding: false)
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    timestamp =
      now
      |> DateTime.to_unix()
      |> Integer.to_string()

    content = "#{id}.#{timestamp}.#{body}"
    signatures = Enum.map_join(secrets, " ", &("v1," <> signature(&1, content)))

    [
      {"webhook-id", id},
      {"webhook-timestamp", timestamp},
      {"webhook-signature", signatures}
    ]
  end

  @doc """
  Returns `true` if the trigger's `when` expression is true for `request`. The expression reads
  the request's JSON body as `event`.

      {:ok, expression} = Wardrik.Expression.parse("event.action == 'completed'", ["event"])
      Wardrik.Triggers.Webhook.matches?(request, expression)

  A body that isn't JSON is read as `null`.
  """
  @spec matches?(request(), Wardrik.Expression.t()) :: boolean()
  def matches?(%{body: body}, expression) do
    event = decode_body(body)
    Wardrik.Expression.true?(expression, %{"event" => event})
  end

  defp decode_body(body) do
    case JSON.decode(body) do
      {:ok, event} -> event
      {:error, _reason} -> nil
    end
  end

  @doc "Returns the request's id: its `Idempotency-Key`, its `webhook-id`, or a SHA-256 of its body."
  @spec id(request()) :: String.t()
  def id(%{headers: headers, body: body}) do
    headers["idempotency-key"] || headers["webhook-id"] || body_digest(body)
  end

  defp body_digest(body) do
    digest = :crypto.hash(:sha256, body)
    Base.encode16(digest, case: :lower)
  end

  @doc "Appends the first #{@body} characters of the request's body to `prompt`."
  @spec prompt(String.t(), request()) :: String.t()
  def prompt(prompt, request), do: prompt <> "\n\n" <> outside(request)

  @doc "The first #{@body} characters of the request's body."
  @spec outside(request()) :: String.t()
  def outside(%{body: body}), do: String.slice(body, 0, @body)

  defp bearer("Bearer " <> token), do: token
  defp bearer(_header), do: nil

  defp header(headers, name) do
    case Map.fetch(headers, name) do
      {:ok, value} -> {:ok, value}
      :error -> {:error, "it has no #{name} header"}
    end
  end

  defp recent(timestamp, now) do
    case Integer.parse(timestamp) do
      {seconds, ""} ->
        if abs(DateTime.to_unix(now) - seconds) <= @tolerance,
          do: :ok,
          else: {:error, "it was signed too long ago"}

      _not_a_time ->
        {:error, "its webhook-timestamp isn't a time"}
    end
  end

  defp signature("whsec_" <> key, content), do: signature(Base.decode64!(key), content)

  defp signature(key, content) do
    mac = :crypto.mac(:hmac, :sha256, key, content)
    Base.encode64(mac)
  end

  defp hex_signature(secret, body) do
    mac = :crypto.mac(:hmac, :sha256, secret, body)
    Base.encode16(mac, case: :lower)
  end

  defp same?(presented, expected)
       when is_binary(presented) and byte_size(presented) == byte_size(expected),
       do: :crypto.hash_equals(presented, expected)

  defp same?(_presented, _expected), do: false
end
