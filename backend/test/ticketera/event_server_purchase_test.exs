defmodule Ticketera.EventServerPurchaseTest do
  use ExUnit.Case, async: false

  alias Ticketera.{Events, Inventory, Payment}

  # Cada evento de prueba tiene una sola categoría "general": 10 entradas a $100.

  test "compra ok: vende las entradas, las genera y libera el turno" do
    event_id = create_event(max_buyers: 1)
    enable(event_id, "ana")
    assert {:ok, %{status: :waiting}} = Events.join_waiting_room(event_id, "beto")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 3)

    assert {:ok, %{reservation: confirmed, tickets: tickets, payment: payment}} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())

    assert confirmed.status == :confirmed
    assert payment.amount == 300
    assert length(tickets) == 3
    assert tickets |> Enum.map(& &1.id) |> Enum.uniq() |> length() == 3
    assert Enum.all?(tickets, &(&1.user_id == "ana" and &1.category == "general"))

    assert %Inventory{reserved: 0, sold: 3} = inventory(event_id)
    assert state(event_id).reservation_timers == %{}

    # El turno de ana pasa al siguiente de la cola.
    assert {:error, :not_in_room} = Events.waiting_room_status(event_id, "ana")
    assert {:ok, %{status: :enabled}} = Events.waiting_room_status(event_id, "beto")
  end

  test "las entradas tienen ids únicos entre compras" do
    event_id = create_event()
    enable(event_id, "ana")
    enable(event_id, "beto")
    {:ok, res_ana} = Events.reserve(event_id, "ana", "general", 2)
    {:ok, res_beto} = Events.reserve(event_id, "beto", "general", 2)

    {:ok, %{tickets: t1}} =
      Events.confirm_purchase(event_id, "ana", res_ana.id, Payment.approved_card())

    {:ok, %{tickets: t2}} =
      Events.confirm_purchase(event_id, "beto", res_beto.id, Payment.approved_card())

    assert map_size(state(event_id).tickets) == 4
    assert (t1 ++ t2) |> Enum.map(& &1.id) |> Enum.uniq() |> length() == 4
  end

  test "tarjeta rechazada: la reserva sigue activa" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

    assert {:error, :payment_rejected} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.rejected_card())

    assert %Inventory{reserved: 2, sold: 0} = inventory(event_id)

    # Puede reintentar con otra tarjeta.
    assert {:ok, _purchase} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
  end

  test "error del procesador: la reserva sigue activa" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

    assert {:error, :payment_error} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.failing_card())

    assert %Inventory{reserved: 2, sold: 0} = inventory(event_id)
  end

  test "un pago que crashea no tumba al evento y la reserva sigue activa" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
    pid = pid(event_id)

    # Una tarjeta que no es texto hace crashear a Payment.charge/2.
    log =
      ExUnit.CaptureLog.capture_log(fn ->
        assert {:error, :payment_error} =
                 Events.confirm_purchase(event_id, "ana", reservation.id, nil)
      end)

    assert log =~ "FunctionClauseError"
    assert Process.alive?(pid)
    assert state(event_id).payments == %{}
    assert %Inventory{reserved: 2, sold: 0} = inventory(event_id)

    # La reserva sigue activa: se puede comprar bien después.
    assert {:ok, _purchase} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
  end

  test "una reserva vencida no se puede comprar" do
    event_id = create_event(reservation_ms: 30)
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
    await(fn -> inventory(event_id).reserved == 0 end)

    assert {:error, :not_found} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())

    assert %Inventory{reserved: 0, sold: 0} = inventory(event_id)
  end

  test "no se puede comprar una reserva ajena" do
    event_id = create_event()
    enable(event_id, "ana")
    enable(event_id, "beto")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

    assert {:error, :not_owner} =
             Events.confirm_purchase(event_id, "beto", reservation.id, Payment.approved_card())

    assert %Inventory{reserved: 2, sold: 0} = inventory(event_id)
  end

  test "doble compra: la segunda no encuentra la reserva" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)

    assert {:ok, _purchase} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())

    assert {:error, :not_found} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())

    assert %Inventory{reserved: 0, sold: 2} = inventory(event_id)
  end

  test "doble compra simultánea: la segunda se rechaza mientras se cobra la primera" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
    pid = pid(event_id)

    # Con el proceso suspendido, los dos pedidos quedan en la cola antes de que
    # el primero empiece a cobrar.
    :sys.suspend(pid)

    first =
      Task.async(fn ->
        Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
      end)

    await(fn -> message_queue_len(pid) == 1 end)

    second =
      Task.async(fn ->
        Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
      end)

    await(fn -> message_queue_len(pid) == 2 end)
    :sys.resume(pid)

    assert {:ok, _purchase} = Task.await(first)
    assert {:error, :payment_in_progress} = Task.await(second)
    assert %Inventory{reserved: 0, sold: 2} = inventory(event_id)
  end

  test "no se puede cancelar una reserva mientras se cobra" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
    pid = pid(event_id)

    :sys.suspend(pid)

    purchase =
      Task.async(fn ->
        Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
      end)

    await(fn -> message_queue_len(pid) == 1 end)
    cancel = Task.async(fn -> Events.cancel_reservation(event_id, "ana", reservation.id) end)
    await(fn -> message_queue_len(pid) == 2 end)
    :sys.resume(pid)

    assert {:ok, _purchase} = Task.await(purchase)
    assert {:error, :payment_in_progress} = Task.await(cancel)
  end

  test "no se puede comprar con la venta cerrada" do
    event_id = create_event()
    enable(event_id, "ana")
    {:ok, reservation} = Events.reserve(event_id, "ana", "general", 2)
    {:ok, _event} = Events.end_sale(event_id)

    assert {:error, :not_on_sale} =
             Events.confirm_purchase(event_id, "ana", reservation.id, Payment.approved_card())
  end

  defp create_event(opts \\ []) do
    event_id = "purchase-test-#{System.unique_integer([:positive])}"
    attrs = %{name: "Prueba", location: "FIUBA", organizer: "organizador"}

    assert {:ok, _event} = Events.create(event_id, attrs, opts)
    assert {:ok, _event} = Events.put_category(event_id, "general", 100, 10)
    assert {:ok, _event} = Events.open_sale(event_id)

    on_exit(fn -> Events.stop(event_id) end)
    event_id
  end

  defp enable(event_id, user_id) do
    assert {:ok, %{status: :enabled}} = Events.join_waiting_room(event_id, user_id)
  end

  defp inventory(event_id) do
    {:ok, event} = Events.fetch(event_id)
    event.categories["general"].inventory
  end

  defp pid(event_id) do
    [{pid, _value}] = Registry.lookup(Ticketera.EventRegistry, event_id)
    pid
  end

  defp state(event_id), do: :sys.get_state(pid(event_id))

  defp message_queue_len(pid) do
    {:message_queue_len, len} = Process.info(pid, :message_queue_len)
    len
  end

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
