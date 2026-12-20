defmodule Ticketera.EventServerReservationsTest do
  use ExUnit.Case, async: false

  alias Ticketera.{Events, Inventory, Reservation}

  # Cada evento de prueba tiene una sola categoría "general" con 10 entradas.

  describe "reserve/4" do
    test "un usuario habilitado reserva y se descuenta el stock" do
      event_id = create_event()
      enable(event_id, "ana")

      assert {:ok, %Reservation{user_id: "ana", category: "general", quantity: 2} = reservation} =
               Events.reserve(event_id, "ana", "general", 2)

      assert reservation.status == :active
      assert available(event_id) == 8
    end

    test "un usuario no habilitado no puede reservar" do
      event_id = create_event(max_buyers: 1)
      enable(event_id, "ana")
      assert {:ok, %{status: :waiting}} = Events.join_waiting_room(event_id, "beto")

      assert {:error, :not_admitted} = Events.reserve(event_id, "beto", "general", 1)
      assert {:error, :not_admitted} = Events.reserve(event_id, "cami", "general", 1)
      assert available(event_id) == 10
    end

    test "no se puede pedir más que el máximo por reserva" do
      event_id = create_event(max_per_reservation: 2)
      enable(event_id, "ana")

      assert {:error, :quantity_too_high} =
               Events.reserve(event_id, "ana", "general", 3)

      assert {:error, :invalid_quantity} = Events.reserve(event_id, "ana", "general", 0)
      assert available(event_id) == 10
    end

    test "rechaza si no hay stock suficiente" do
      event_id = create_event(capacity: 3)
      enable(event_id, "ana")
      enable(event_id, "beto")

      assert {:ok, _reservation} = Events.reserve(event_id, "ana", "general", 2)
      assert {:error, :insufficient_stock} = Events.reserve(event_id, "beto", "general", 2)
      assert available(event_id) == 1
    end

    test "un usuario no puede tener dos reservas activas" do
      event_id = create_event()
      enable(event_id, "ana")

      assert {:ok, _reservation} = Events.reserve(event_id, "ana", "general", 1)
      assert {:error, :already_reserved} = Events.reserve(event_id, "ana", "general", 1)
      assert available(event_id) == 9
    end

    test "rechaza una categoría que no existe" do
      event_id = create_event()
      enable(event_id, "ana")

      assert {:error, :unknown_category} = Events.reserve(event_id, "ana", "vip", 1)
    end

    test "no se puede reservar con la venta cerrada" do
      event_id = create_event()
      enable(event_id, "ana")
      assert {:ok, _event} = Events.end_sale(event_id)

      assert {:error, :not_on_sale} = Events.reserve(event_id, "ana", "general", 1)
    end
  end

  describe "cancel_reservation/3" do
    test "el dueño cancela y se libera el stock" do
      event_id = create_event()
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 3)

      assert :ok = Events.cancel_reservation(event_id, "ana", reservation.id)
      assert available(event_id) == 10
      assert reservation_timers(event_id) == %{}

      # Ya puede volver a reservar.
      assert {:ok, _reservation} = Events.reserve(event_id, "ana", "general", 1)
    end

    test "otro usuario no puede cancelar una reserva ajena" do
      event_id = create_event()
      enable(event_id, "ana")
      enable(event_id, "beto")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
      {:ok, _reservation} = Events.reserve(event_id, "beto", "general", 1)

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "beto", reservation.id)

      assert available(event_id) == 7
    end

    test "una reserva que no existe" do
      event_id = create_event()

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "ana", "res-inexistente")
    end
  end

  describe "salir de la sala" do
    test "abandonar la compra cancela la reserva y libera el stock" do
      event_id = create_event()
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 3)
      assert available(event_id) == 7

      assert :ok = Events.leave_waiting_room(event_id, "ana")

      assert available(event_id) == 10
      assert reservation_timers(event_id) == %{}

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "ana", reservation.id)
    end

    test "salir sin reserva no toca el stock de los demás" do
      event_id = create_event()
      enable(event_id, "ana")
      enable(event_id, "beto")
      {:ok, _reservation} = Events.reserve(event_id, "beto", "general", 2)

      assert :ok = Events.leave_waiting_room(event_id, "ana")
      assert available(event_id) == 8
    end
  end

  describe "habilitación vencida" do
    test "al vencer la habilitación se cancela la reserva y vuelve el stock" do
      event_id = create_event(buy_window_ms: 40, reservation_ms: 60_000)
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 3)
      assert available(event_id) == 7

      await(fn -> available(event_id) == 10 end)

      assert reservation_timers(event_id) == %{}

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "ana", reservation.id)
    end

    test "al vencer la habilitación de otro no se toca la reserva de los demás" do
      event_id = create_event(max_buyers: 2, buy_window_ms: 60_000)
      enable(event_id, "ana")
      enable(event_id, "beto")
      {:ok, _reservation} = Events.reserve(event_id, "beto", "general", 2)

      [{pid, _value}] = Registry.lookup(Ticketera.EventRegistry, event_id)
      %{token: token} = :sys.get_state(pid).enabled["ana"]
      send(pid, {:admission_expired, "ana", token})

      assert {:error, :not_admitted} = Events.reserve(event_id, "ana", "general", 1)
      assert available(event_id) == 8
    end
  end

  describe "mensajes desconocidos" do
    test "el evento ignora un mensaje que no entiende" do
      event_id = create_event()
      [{pid, _value}] = Registry.lookup(Ticketera.EventRegistry, event_id)

      send(pid, :mensaje_cualquiera)

      assert Process.alive?(pid)
      assert {:ok, _event} = Events.fetch(event_id)
    end
  end

  describe "evento inexistente" do
    test "devuelve :unknown_event" do
      assert {:error, :unknown_event} = Events.fetch("no-existe")
      assert {:error, :unknown_event} = Events.reserve("no-existe", "ana", "general", 1)
      assert {:error, :unknown_event} = Events.stop("no-existe")
    end
  end

  describe "vencimiento" do
    test "al vencer la reserva se libera el stock" do
      event_id = create_event(reservation_ms: 30)
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 4)
      assert available(event_id) == 6

      await(fn -> available(event_id) == 10 end)

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "ana", reservation.id)
    end

    test "un timer viejo se ignora" do
      event_id = create_event()
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

      send(pid(event_id), {:reservation_expired, reservation.id, make_ref()})

      assert available(event_id) == 8
      assert :ok = Events.cancel_reservation(event_id, "ana", reservation.id)
    end

    test "un timer de una reserva que ya no existe se ignora" do
      event_id = create_event()
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
      %{token: token} = Map.fetch!(reservation_timers(event_id), reservation.id)
      :ok = Events.cancel_reservation(event_id, "ana", reservation.id)

      send(pid(event_id), {:reservation_expired, reservation.id, token})

      assert available(event_id) == 10
    end
  end

  describe "cierre de la venta" do
    test "finalizar la venta libera el stock reservado y cancela los timers" do
      event_id = create_event()
      enable(event_id, "ana")
      enable(event_id, "beto")
      {:ok, _reservation} = Events.reserve(event_id, "ana", "general", 2)
      {:ok, _reservation} = Events.reserve(event_id, "beto", "general", 3)

      assert {:ok, event} = Events.end_sale(event_id)
      assert Inventory.available(event.categories["general"].inventory) == 10
      assert reservation_timers(event_id) == %{}
    end

    test "cancelar el evento libera el stock reservado" do
      event_id = create_event()
      enable(event_id, "ana")
      {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

      assert {:ok, %{status: :cancelled}} = Events.cancel(event_id)
      assert available(event_id) == 10

      assert {:error, :no_reservation} =
               Events.cancel_reservation(event_id, "ana", reservation.id)
    end
  end

  defp create_event(opts \\ []) do
    {capacity, opts} = Keyword.pop(opts, :capacity, 10)
    event_id = "reservations-test-#{System.unique_integer([:positive])}"
    attrs = %{name: "Prueba", location: "FIUBA", organizer: "organizador"}

    assert {:ok, _event} = Events.create(event_id, attrs, opts)
    assert {:ok, _event} = Events.put_category(event_id, "general", 100, capacity)
    assert {:ok, _event} = Events.open_sale(event_id)

    on_exit(fn -> Events.stop(event_id) end)
    event_id
  end

  defp enable(event_id, user_id) do
    assert {:ok, %{status: :admitted}} = Events.join_waiting_room(event_id, user_id)
  end

  defp available(event_id) do
    {:ok, event} = Events.fetch(event_id)
    Inventory.available(event.categories["general"].inventory)
  end

  defp pid(event_id) do
    [{pid, _value}] = Registry.lookup(Ticketera.EventRegistry, event_id)
    pid
  end

  defp reservation_timers(event_id), do: :sys.get_state(pid(event_id)).reservation_timers

  defp await(condition, timeout_ms \\ 1_000) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_await(condition, deadline)
  end

  defp do_await(condition, deadline) do
    cond do
      condition.() ->
        :ok

      System.monotonic_time(:millisecond) < deadline ->
        Process.sleep(10)
        do_await(condition, deadline)

      true ->
        flunk("la condición no se cumplió a tiempo")
    end
  end
end
