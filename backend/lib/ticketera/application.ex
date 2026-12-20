defmodule Ticketera.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      Ticketera.AuthServer,
      {Registry, keys: :unique, name: Ticketera.EventRegistry},
      {Task.Supervisor, name: Ticketera.TaskSupervisor},
      {DynamicSupervisor, strategy: :one_for_one, name: Ticketera.EventSupervisor}
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Ticketera.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
