defmodule Ticketera.EventServerTest do
  use ExUnit.Case, async: false

  alias Ticketera.Events

  test "limita compradores habilitados y mantiene su lugar al reconectar" do
    event_id = create_event(max_buyers: 1)

    assert {:ok, %{status: :admitted, expires_at: expires_at}} =
             Events.join_waiting_room(event_id, "ana")

    assert {:ok, %{status: :waiting, position: 1}} =
             Events.join_waiting_room(event_id, "beto")

    assert {:ok, %{status: :waiting, position: 2}} =
             Events.join_waiting_room(event_id, "cami")

    assert {:ok, %{status: :admitted, expires_at: ^expires_at}} =
             Events.join_waiting_room(event_id, "ana")

    assert {:ok, %{admitted: 1, admitted_limit: 1, waiting: 2}} =
             Events.waiting_room_stats(event_id)
  end

  test "al salir un comprador se habilita al primero de la cola" do
    event_id = create_event(max_buyers: 1)
    assert {:ok, %{status: :admitted}} = Events.join_waiting_room(event_id, "ana")
    assert {:ok, %{status: :waiting, position: 1}} = Events.join_waiting_room(event_id, "beto")

    assert :ok = Events.leave_waiting_room(event_id, "ana")
    assert {:ok, %{status: :admitted}} = Events.waiting_room_status(event_id, "beto")
  end

  test "al vencer una habilitación se libera el lugar para el siguiente" do
    event_id = create_event(max_buyers: 1, buy_window_ms: 40)
    assert {:ok, %{status: :admitted}} = Events.join_waiting_room(event_id, "ana")
    assert {:ok, %{status: :waiting}} = Events.join_waiting_room(event_id, "beto")

    assert %{status: :admitted} = await_enabled(event_id, "beto", 1_000)
  end

  test "finalizar la venta cierra la sala y quita sus lugares" do
    event_id = create_event(max_buyers: 1)
    assert {:ok, %{status: :admitted}} = Events.join_waiting_room(event_id, "ana")
    assert {:ok, %{status: :waiting}} = Events.join_waiting_room(event_id, "beto")

    assert {:ok, %{status: :ended}} = Events.end_sale(event_id)
    assert {:ok, %{admitted: 0, waiting: 0}} = Events.waiting_room_stats(event_id)
    assert {:error, :not_on_sale} = Events.join_waiting_room(event_id, "cami")
  end

  test "edita los datos del evento solo mientras está en borrador" do
    event_id = "event-server-test-#{System.unique_integer([:positive])}"
    attrs = %{name: "Prueba", description: "Desc", location: "FIUBA", organizer: "organizador"}

    assert {:ok, _event} = Events.create(event_id, attrs)
    on_exit(fn -> Events.stop(event_id) end)

    assert {:ok, updated} =
             Events.update(event_id, %{name: "Prueba Editada", location: "Paseo Colón"})

    assert updated.name == "Prueba Editada"
    assert updated.location == "Paseo Colón"
    assert updated.description == "Desc"

    assert {:ok, fetched} = Events.fetch(event_id)
    assert fetched.name == "Prueba Editada"

    assert {:ok, _event} = Events.put_category(event_id, "general", 100, 10)
    assert {:ok, _event} = Events.open_sale(event_id)
    assert {:error, :not_draft} = Events.update(event_id, %{name: "Tarde"})
  end

  test "guarda reservation_ms y max_per_reservation en la configuración del evento" do
    event_id = create_event(reservation_ms: 45_000, max_per_reservation: 2)
    [{pid, _}] = Registry.lookup(Ticketera.EventRegistry, event_id)
    state = :sys.get_state(pid)

    assert state.reservation_ms == 45_000
    assert state.max_per_reservation == 2
  end

  test "rechaza reservation_ms o max_per_reservation inválidos al crear" do
    attrs = %{name: "Prueba", location: "FIUBA", organizer: "organizador"}

    assert {:error, :invalid_reservation_ms} =
             Events.create("bad-res-#{System.unique_integer([:positive])}", attrs,
               reservation_ms: 0
             )

    assert {:error, :invalid_max_per_reservation} =
             Events.create("bad-max-#{System.unique_integer([:positive])}", attrs,
               max_per_reservation: -1
             )
  end

  defp create_event(opts) do
    event_id = "event-server-test-#{System.unique_integer([:positive])}"
    attrs = %{name: "Prueba", location: "FIUBA", organizer: "organizador"}

    assert {:ok, _event} = Events.create(event_id, attrs, opts)
    assert {:ok, _event} = Events.put_category(event_id, "general", 100, 10)
    assert {:ok, _event} = Events.open_sale(event_id)

    on_exit(fn -> Events.stop(event_id) end)
    event_id
  end

  defp await_enabled(event_id, user_id, timeout_ms) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await_enabled(event_id, user_id, deadline)
  end

  defp do_await_enabled(event_id, user_id, deadline) do
    case Events.waiting_room_status(event_id, user_id) do
      {:ok, %{status: :admitted} = status} ->
        status

      _other ->
        if System.monotonic_time(:millisecond) < deadline do
          Process.sleep(10)
          do_await_enabled(event_id, user_id, deadline)
        else
          flunk("expected #{user_id} to be enabled before timeout")
        end
    end
  end
end
