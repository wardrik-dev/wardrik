defmodule Wardrik.Children.Group do
  @moduledoc false

  use Supervisor

  @doc "Starts `children` under a supervisor, with the `:name` and `:strategy` given."
  @spec start_link({[Supervisor.child_spec() | {module(), term()}], keyword()}) ::
          Supervisor.on_start()
  def start_link({_children, options} = group),
    do: Supervisor.start_link(__MODULE__, group, name: options[:name])

  @impl Supervisor
  def init({children, options}), do: Supervisor.init(children, strategy: options[:strategy])
end
