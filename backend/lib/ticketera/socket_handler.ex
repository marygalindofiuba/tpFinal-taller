defmodule Ticketera.SocketHandler do
  @moduledoc """
  Una conexión WebSocket. Cowboy crea un proceso por conexión y llama a estas
  funciones: si uno se cae, las demás conexiones siguen.
  """

  @behaviour :cowboy_websocket

  alias Ticketera.Protocol

  @ping_ms 30_000
  @max_frame_bytes 64 * 1024

  # Pedidos que existen en el protocolo y necesitan un usuario identificado.
  @private_types ~w(logout list_events watch_event unwatch_event join_queue leave reserve
                    cancel_reservation confirm_purchase get_activity list_purchases
                    create_event update_event list_my_events put_category remove_category
                    open_sale end_sale cancel_event watch_panel unwatch_panel)

  @impl true
  def init(req, opts) do
    state = %{user: nil, ping_ms: Keyword.get(opts, :ping_ms, @ping_ms)}
    {:cowboy_websocket, req, state, %{max_frame_size: @max_frame_bytes}}
  end

  @impl true
  def websocket_init(state) do
    schedule_ping(state)
    {[], state}
  end

  @impl true
  def websocket_handle({:text, text}, state) do
    case Protocol.decode(text) do
      {:ok, request} -> handle_request(request, state)
      {:error, ref, reason} -> {[{:text, Protocol.error(ref, reason)}], state}
    end
  end

  def websocket_handle({:binary, _data}, state),
    do: {[{:text, Protocol.error(nil, :invalid_json)}], state}

  def websocket_handle(_ping_or_pong, state), do: {[], state}

  @impl true
  def websocket_info(:send_ping, state) do
    schedule_ping(state)
    {[:ping], state}
  end

  def websocket_info(_message, state), do: {[], state}

  defp handle_request(%{type: type, ref: ref}, %{user: nil} = state)
       when type in @private_types,
       do: {[{:text, Protocol.error(ref, :not_logged_in)}], state}

  defp handle_request(%{ref: ref}, state),
    do: {[{:text, Protocol.error(ref, :unknown_type)}], state}

  defp schedule_ping(state), do: Process.send_after(self(), :send_ping, state.ping_ms)
end
