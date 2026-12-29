defmodule Wardrik.Store.S3.Error do
  @moduledoc """
  An answer from a bucket that `Wardrik.Store.S3` can't use. It holds a status and the service's
  error code, or why no answer arrived.

  [Storage](storage.md) introduces stores.
  """

  defexception [:message, :status, :code]

  @type t() :: %__MODULE__{
          message: String.t(),
          status: pos_integer() | nil,
          code: String.t() | nil
        }

  @impl Exception
  def exception(%Req.Response{status: status, body: body}) do
    code = code(body)

    %__MODULE__{
      message: "The bucket answered #{status}#{if code, do: " #{code}"}.",
      status: status,
      code: code
    }
  end

  def exception(reason),
    do: %__MODULE__{message: "Couldn't reach the bucket: #{Wardrik.Reason.message(reason)}"}

  defp code(body) when is_binary(body) do
    case Regex.run(~r{<Code>([^<]+)</Code>}, body) do
      [_match, code] -> code
      nil -> nil
    end
  end

  defp code(_body), do: nil
end
