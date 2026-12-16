defmodule WardrikComputer.Storage do
  @moduledoc """
  Where the images and videos agents share are kept. `WardrikComputer.Bucket` keeps them in an S3
  bucket. `WardrikComputer.MediaService` asks an HTTP service where to put them. Implement this to keep
  them elsewhere.

  A computer uploads the file itself, so the file doesn't pass through Wardrik, and the computer
  never holds the storage's keys.
  """

  alias WardrikComputer.Media
  alias WardrikComputer.Upload

  @doc "Returns where to put `media`, and the link that opens it."
  @callback create_upload(media :: Media.t(), opts :: keyword()) ::
              {:ok, Upload.t()} | {:error, String.t()}

  @doc "Deletes the files that were kept long enough. Returns how many. Each sweep calls it."
  @callback delete_expired(opts :: keyword()) :: {:ok, non_neg_integer()} | {:error, String.t()}

  @doc "Checks that the storage answers and accepts its key. Returns what it found, for a person to read."
  @callback check(opts :: keyword()) :: {:ok, String.t()} | {:error, String.t()}
end
