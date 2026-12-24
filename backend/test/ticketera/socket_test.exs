defmodule Ticketera.SocketTest do
  use ExUnit.Case, async: true

  setup context do
    start_supervised!({Ticketera.WebServer, name: context.test, port: 0, ping_ms: 50})
    connect(context.test)
  end

  defp connect(server) do
    opts = %{ws_opts: %{silence_pings: false}}
    {:ok, conn} = :gun.open(~c"localhost", :ranch.get_port(server), opts)
    on_exit(fn -> :gun.close(conn) end)
    {:ok, :http} = :gun.await_up(conn)
    stream = :gun.ws_upgrade(conn, "/ws")
    assert_receive {:gun_upgrade, ^conn, ^stream, _, _}, 1000
    %{conn: conn, stream: stream}
  end

  defp ask(%{conn: conn, stream: stream}, frame) do
    :gun.ws_send(conn, stream, frame)
    assert_receive {:gun_ws, ^conn, ^stream, {:text, text}}, 1000
    JSON.decode!(text)
  end

  test "un error no cierra la conexión", ctx do
    assert %{"error" => "invalid_json", "ref" => nil} = ask(ctx, {:text, "{hola"})
    assert %{"error" => "invalid_json"} = ask(ctx, {:binary, <<1, 2>>})

    assert %{"error" => "unknown_type", "ref" => "1"} =
             ask(ctx, {:text, ~s({"type":"x","ref":"1"})})

    assert %{"error" => "not_logged_in", "ref" => "2"} =
             ask(ctx, {:text, ~s({"type":"reserve","ref":"2"})})
  end

  test "un pedido sin data se acepta", ctx do
    assert %{"error" => "not_logged_in"} = ask(ctx, {:text, ~s({"type":"list_events","ref":"1"})})
  end

  test "un mensaje de más de 64 KB cierra solo esa conexión", ctx do
    %{conn: conn, stream: stream} = ctx
    other = connect(ctx.test)

    :gun.ws_send(conn, stream, {:text, String.duplicate("a", 64 * 1024 + 1)})
    assert_receive {:gun_ws, ^conn, ^stream, {:close, 1009, _}}, 1000

    assert %{"error" => "invalid_json"} = ask(other, {:text, "{hola"})
    assert %{"error" => "invalid_json"} = ask(connect(ctx.test), {:text, "{hola"})
  end

  test "manda pings periódicos", %{conn: conn, stream: stream} do
    assert_receive {:gun_ws, ^conn, ^stream, :ping}, 1000
    assert_receive {:gun_ws, ^conn, ^stream, :ping}, 1000
  end
end
