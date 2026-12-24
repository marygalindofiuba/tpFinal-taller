defmodule Ticketera.WebServer do
  @moduledoc "Escucha en el puerto y manda las conexiones de `/ws` a `SocketHandler`."

  def child_spec(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    port = Keyword.fetch!(opts, :port)

    routes = [{:_, [{"/ws", Ticketera.SocketHandler, Keyword.take(opts, [:ping_ms])}]}]

    # Ranch acepta 1.024 conexiones por defecto y la carga alta es de 10.000.
    transport = %{
      socket_opts: [port: port],
      max_connections: :infinity,
      connection_type: :supervisor
    }

    protocol = %{
      env: %{dispatch: :cowboy_router.compile(routes)},
      connection_type: :supervisor
    }

    :ranch.child_spec(name, :ranch_tcp, transport, :cowboy_clear, protocol)
  end
end
