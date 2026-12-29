defmodule Wardrik.Notify.Target do
  @moduledoc false

  @enforce_keys [:owner, :name, :sender]
  defstruct @enforce_keys

  @typedoc """
  A notify target that `owner` keeps: its `name`, and what sends its notices, as
  `t:Wardrik.Resolved.notify_target/0` gives it to an agent.
  """
  @type t :: %__MODULE__{
          owner: String.t(),
          name: String.t(),
          sender: Wardrik.Resolved.notify_target()
        }
end
