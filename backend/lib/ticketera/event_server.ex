defmodule Ticketera.EventServer do
  @moduledoc """
  Proceso dueño del estado en memoria de un evento, su sala de espera y sus
  reservas.

  Cada habilitación y cada reserva tiene un timer con un token: si el timer
  que llega no trae el token vigente, es viejo y se ignora.

  El pago de una compra corre en un `Task` supervisado (`async_nolink`, así un crash no tumba al evento) para no frenar al evento: la
  respuesta al comprador sale cuando llega el resultado.

  Cada evento tiene un proceso independiente. El reinicio automático queda
  pendiente hasta incorporar persistencia desde la cual recuperar el estado.
  """

  use GenServer

  alias Ticketera.{Event, Inventory, Payment, Reservation, Reservations, WaitingRoom}

  def start_link({%Event{id: event_id} = event, config}) do
    GenServer.start_link(__MODULE__, {event, config},
      name: {:via, Registry, {Ticketera.EventRegistry, event_id}}
    )
  end

  def child_spec({%Event{id: event_id} = event, config}) do
    %{
      id: {__MODULE__, event_id},
      start: {__MODULE__, :start_link, [{event, config}]},
      restart: :temporary,
      shutdown: 5_000,
      type: :worker
    }
  end

  @impl true
  def init({event, config}) do
    {:ok, waiting_room} = WaitingRoom.new(config.max_buyers)

    {:ok,
     %{
       event: event,
       waiting_room: waiting_room,
       max_buyers: config.max_buyers,
       buy_window_ms: config.buy_window_ms,
       reservation_ms: Map.get(config, :reservation_ms, 300_000),
       max_per_reservation: Map.get(config, :max_per_reservation, 4),
       enabled: %{},
       reservations: Reservations.new(),
       reservation_timers: %{},
       payments: %{},
       tickets: %{}
     }}
  end

  @impl true
  def handle_call(:fetch, _from, state), do: {:reply, {:ok, state.event}, state}

  def handle_call({:update, attrs}, _from, state) do
    update_event(state, Event.update(state.event, attrs))
  end

  def handle_call({:put_category, name, price, capacity}, _from, state) do
    update_event(state, Event.put_category(state.event, name, price, capacity))
  end

  def handle_call({:remove_category, name}, _from, state) do
    update_event(state, Event.remove_category(state.event, name))
  end

  def handle_call(:open_sale, _from, state), do: update_event(state, Event.open_sale(state.event))

  def handle_call(:end_sale, _from, state) do
    case Event.end_sale(state.event) do
      {:ok, event} ->
        state = close_sale(%{state | event: event})
        {:reply, {:ok, state.event}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:cancel, _from, state) do
    case Event.cancel(state.event) do
      {:ok, event} ->
        state = close_sale(%{state | event: event})
        {:reply, {:ok, state.event}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:join_waiting_room, user_id}, _from, state) do
    state = refresh_user_admission(state, user_id)

    cond do
      state.event.status != :on_sale ->
        {:reply, {:error, :not_on_sale}, state}

      not has_unsold_tickets?(state.event) ->
        {:reply, {:error, :sold_out}, state}

      Map.has_key?(state.enabled, user_id) ->
        {:reply, status_for(state, user_id), state}

      true ->
        state = join_and_admit(state, user_id)
        {:reply, status_for(state, user_id), state}
    end
  end

  def handle_call({:waiting_room_status, user_id}, _from, state) do
    state = refresh_user_admission(state, user_id)
    {:reply, status_for(state, user_id), state}
  end

  def handle_call({:leave_waiting_room, user_id}, _from, state) do
    state = refresh_user_admission(state, user_id)

    case WaitingRoom.leave(state.waiting_room, user_id) do
      {:ok, waiting_room} ->
        state = %{state | waiting_room: waiting_room}
        {:reply, :ok, admit_waiters(state)}

      {:error, :not_in_queue} ->
        if Map.has_key?(state.enabled, user_id) do
          state = state |> cancel_user_reservation(user_id) |> release_slot(user_id)
          {:reply, :ok, admit_waiters(state)}
        else
          {:reply, {:error, :not_in_queue}, state}
        end
    end
  end

  def handle_call(:waiting_room_stats, _from, state) do
    stats = %{
      waiting: WaitingRoom.size(state.waiting_room),
      admitted: map_size(state.enabled),
      admitted_limit: state.max_buyers
    }

    {:reply, {:ok, stats}, state}
  end

  def handle_call({:reserve, user_id, category, quantity}, _from, state) do
    state = refresh_user_admission(state, user_id)

    case reserve(state, user_id, category, quantity) do
      {:ok, reservation, state} -> {:reply, {:ok, reservation}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:cancel_reservation, user_id, reservation_id}, _from, state) do
    with {:ok, reservation} <- Reservations.find(state.reservations, reservation_id),
         :ok <- ensure_owner(reservation, user_id),
         :ok <- ensure_not_paying(state, reservation_id) do
      case Reservations.cancel(state.reservations, user_id, now()) do
        {:ok, cancelled, reservations} ->
          state = release_reservation(%{state | reservations: reservations}, cancelled)
          {:reply, :ok, state}

        {:error, :expired} ->
          {:reply, {:error, :expired}, expire_reservation(state, reservation)}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:confirm_purchase, user_id, reservation_id, payment_method}, from, state) do
    with :ok <- ensure_on_sale(state.event),
         {:ok, reservation} <- Reservations.find(state.reservations, reservation_id),
         {:ok, _confirmed} <- Reservation.confirm(reservation, user_id, now()),
         :ok <- ensure_not_paying(state, reservation_id) do
      amount = state.event.categories[reservation.category].price * reservation.quantity
      payment = %{from: from, user_id: user_id, reservation_id: reservation_id}

      if amount == 0 do
        # Las entradas gratis no pasan por el pago.
        {reply, state} = finish_purchase(state, payment, {:ok, nil})
        {:reply, reply, state}
      else
        task =
          Task.Supervisor.async_nolink(Ticketera.TaskSupervisor, fn ->
            Payment.charge(payment_method, amount)
          end)

        {:noreply, %{state | payments: Map.put(state.payments, task.ref, payment)}}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_info({:admission_expired, user_id, token}, state) do
    case Map.get(state.enabled, user_id) do
      %{token: ^token} ->
        state =
          state |> cancel_user_reservation(user_id) |> release_slot(user_id) |> admit_waiters()

        {:noreply, state}

      _stale_timer ->
        {:noreply, state}
    end
  end

  def handle_info({ref, result}, %{payments: payments} = state)
      when is_map_key(payments, ref) do
    Process.demonitor(ref, [:flush])
    {payment, payments} = Map.pop!(payments, ref)
    {reply, state} = finish_purchase(%{state | payments: payments}, payment, result)
    GenServer.reply(payment.from, reply)
    {:noreply, state}
  end

  # El pago crasheó: el evento sigue vivo y la reserva queda activa.
  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{payments: payments} = state)
      when is_map_key(payments, ref) do
    {payment, payments} = Map.pop!(payments, ref)
    GenServer.reply(payment.from, {:error, :payment_error})
    {:noreply, %{state | payments: payments}}
  end

  def handle_info({:reservation_expired, reservation_id, token}, state) do
    case Map.get(state.reservation_timers, reservation_id) do
      %{token: ^token} ->
        {:ok, reservation} = Reservations.find(state.reservations, reservation_id)
        {:noreply, expire_reservation(state, reservation)}

      _stale_timer ->
        {:noreply, state}
    end
  end

  # Cualquier otro mensaje (por ejemplo, un timer o una respuesta que llegó
  # tarde) se ignora.
  def handle_info(_msg, state), do: {:noreply, state}

  defp update_event(state, {:ok, event}), do: {:reply, {:ok, event}, %{state | event: event}}
  defp update_event(state, {:error, reason}), do: {:reply, {:error, reason}, state}

  defp join_and_admit(state, user_id) do
    case WaitingRoom.join(state.waiting_room, user_id) do
      {:ok, waiting_room, _position} ->
        state |> Map.put(:waiting_room, waiting_room) |> admit_waiters()

      {:error, :already_in_queue} ->
        admit_waiters(state)
    end
  end

  defp admit_waiters(state) do
    free_slots = max(state.max_buyers - map_size(state.enabled), 0)
    {admitted, waiting_room} = WaitingRoom.admit(state.waiting_room, free_slots)
    now = System.monotonic_time(:millisecond)

    enabled =
      Enum.reduce(admitted, state.enabled, fn user_id, enabled ->
        token = make_ref()
        expires_at = now + state.buy_window_ms

        timer_ref =
          Process.send_after(
            self(),
            {:admission_expired, user_id, token},
            state.buy_window_ms
          )

        Map.put(enabled, user_id, %{expires_at: expires_at, token: token, timer_ref: timer_ref})
      end)

    %{state | waiting_room: waiting_room, enabled: enabled}
  end

  defp status_for(state, user_id) do
    case Map.fetch(state.enabled, user_id) do
      {:ok, %{expires_at: expires_at}} ->
        {:ok, %{status: :admitted, expires_at: expires_at}}

      :error ->
        case WaitingRoom.position(state.waiting_room, user_id) do
          {:ok, position} -> {:ok, %{status: :waiting, position: position}}
          {:error, :not_in_queue} -> {:error, :not_in_queue}
        end
    end
  end

  defp release_slot(state, user_id) do
    case Map.pop(state.enabled, user_id) do
      {nil, _enabled} ->
        state

      {%{timer_ref: timer_ref}, enabled} ->
        Process.cancel_timer(timer_ref)
        %{state | enabled: enabled}
    end
  end

  defp refresh_user_admission(state, user_id) do
    now = System.monotonic_time(:millisecond)

    case Map.get(state.enabled, user_id) do
      %{expires_at: expires_at} when expires_at <= now ->
        state |> release_slot(user_id) |> admit_waiters()

      _active_or_missing ->
        state
    end
  end

  defp reserve(state, user_id, category, quantity) do
    now = now()

    with :ok <- ensure_on_sale(state.event),
         {:ok, admission} <- fetch_admission(state, user_id),
         :ok <- validate_quantity(quantity, state.max_per_reservation),
         {:ok, event} <- Event.reserve(state.event, category, quantity),
         reservation = new_reservation(state, user_id, category, quantity, admission, now),
         {:ok, reservations} <- Reservations.add(state.reservations, reservation) do
      token = make_ref()

      timer_ref =
        Process.send_after(
          self(),
          {:reservation_expired, reservation.id, token},
          reservation.expires_at - now
        )

      timers =
        Map.put(state.reservation_timers, reservation.id, %{token: token, timer_ref: timer_ref})

      {:ok, reservation,
       %{state | event: event, reservations: reservations, reservation_timers: timers}}
    end
  end

  defp new_reservation(state, user_id, category, quantity, admission, now) do
    attrs = %{
      user_id: user_id,
      event_id: state.event.id,
      category: category,
      quantity: quantity,
      ttl: state.reservation_ms,
      deadline: admission.expires_at
    }

    Reservation.new(unique_id("res"), attrs, now)
  end

  defp ensure_on_sale(%Event{status: :on_sale}), do: :ok
  defp ensure_on_sale(_event), do: {:error, :not_on_sale}

  defp fetch_admission(state, user_id) do
    case Map.fetch(state.enabled, user_id) do
      {:ok, admission} -> {:ok, admission}
      :error -> {:error, :not_admitted}
    end
  end

  defp validate_quantity(quantity, max) do
    cond do
      not (is_integer(quantity) and quantity > 0) -> {:error, :invalid_quantity}
      quantity > max -> {:error, :quantity_too_high}
      true -> :ok
    end
  end

  defp ensure_owner(%Reservation{user_id: user_id}, user_id), do: :ok
  defp ensure_owner(_reservation, _user_id), do: {:error, :no_reservation}

  # Al abandonar la compra se cancela la reserva. Si ya se está cobrando, se
  # deja: el pago termina y la compra se completa.
  defp cancel_user_reservation(state, user_id) do
    with {:ok, reservation} <- Reservations.fetch(state.reservations, user_id),
         :ok <- ensure_not_paying(state, reservation.id),
         {:ok, cancelled, reservations} <- Reservations.cancel(state.reservations, user_id, now()) do
      release_reservation(%{state | reservations: reservations}, cancelled)
    else
      {:error, :expired} ->
        {:ok, reservation} = Reservations.fetch(state.reservations, user_id)
        expire_reservation(state, reservation)

      {:error, _reason} ->
        state
    end
  end

  defp ensure_not_paying(state, reservation_id) do
    if Enum.any?(state.payments, fn {_ref, payment} ->
         payment.reservation_id == reservation_id
       end) do
      {:error, :payment_in_progress}
    else
      :ok
    end
  end

  defp finish_purchase(state, _payment, {:error, reason}), do: {{:error, reason}, state}

  # Pago aprobado. Mientras se cobraba, la reserva pudo vencer o la venta
  # cerrarse: en ese caso no se vende.
  defp finish_purchase(state, payment, {:ok, receipt}) do
    with {:ok, reservation} <- fetch_paid_reservation(state, payment.reservation_id) do
      case Reservations.confirm(state.reservations, reservation.user_id, now()) do
        {:ok, confirmed, reservations} ->
          state = sell_reservation(%{state | reservations: reservations}, confirmed)
          tickets = new_tickets(confirmed)
          state = %{state | tickets: Enum.into(tickets, state.tickets, &{&1.id, &1})}
          {{:ok, %{reservation: confirmed, tickets: tickets, payment: receipt}}, state}

        {:error, :expired} ->
          {{:error, :expired}, expire_reservation(state, reservation)}
      end
    else
      {:error, reason} -> {{:error, reason}, state}
    end
  end

  defp fetch_paid_reservation(state, reservation_id) do
    case {Reservations.find(state.reservations, reservation_id), state.event.status} do
      {{:ok, reservation}, _status} -> {:ok, reservation}
      {{:error, :no_reservation}, :on_sale} -> {:error, :expired}
      {{:error, :no_reservation}, _closed} -> {:error, :not_on_sale}
    end
  end

  # La reserva ya salió de la colección: pasa su stock a vendido, cancela su
  # timer y libera el turno del comprador en la sala.
  defp sell_reservation(state, reservation) do
    {:ok, event} = Event.sell(state.event, reservation.category, reservation.quantity)

    state =
      %{state | event: event}
      |> forget_reservation_timer(reservation.id)
      |> release_slot(reservation.user_id)

    # Sin entradas disponibles ni reservadas la sala se cierra: ya nadie puede
    # comprar. Si no, se le da el turno al siguiente.
    if has_unsold_tickets?(event), do: admit_waiters(state), else: clear_waiting_room(state)
  end

  defp new_tickets(%Reservation{} = reservation) do
    for _n <- 1..reservation.quantity do
      %{
        id: unique_id("ticket"),
        event_id: reservation.event_id,
        category: reservation.category,
        user_id: reservation.user_id
      }
    end
  end

  # Saca la reserva de la colección como vencida y devuelve su stock.
  defp expire_reservation(state, reservation) do
    {:ok, expired, reservations} =
      Reservations.expire(state.reservations, reservation.user_id, reservation.id)

    release_reservation(%{state | reservations: reservations}, expired)
  end

  # La reserva ya salió de la colección: devuelve el stock y cancela el timer.
  defp release_reservation(state, reservation) do
    event = Event.release(state.event, reservation.category, reservation.quantity)
    forget_reservation_timer(%{state | event: event}, reservation.id)
  end

  defp forget_reservation_timer(state, reservation_id) do
    {%{timer_ref: timer_ref}, timers} = Map.pop!(state.reservation_timers, reservation_id)
    Process.cancel_timer(timer_ref)
    %{state | reservation_timers: timers}
  end

  # Al finalizar o cancelar: se vacía la sala y se devuelve el stock reservado.
  defp close_sale(state), do: state |> clear_waiting_room() |> clear_reservations()

  defp clear_reservations(state) do
    state =
      Enum.reduce(Reservations.to_list(state.reservations), state, fn reservation, state ->
        release_reservation(state, reservation)
      end)

    %{state | reservations: Reservations.new()}
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp unique_id(prefix), do: "#{prefix}-#{System.unique_integer([:positive, :monotonic])}"

  defp clear_waiting_room(state) do
    Enum.each(state.enabled, fn {_user_id, %{timer_ref: timer_ref}} ->
      Process.cancel_timer(timer_ref)
    end)

    {:ok, waiting_room} = WaitingRoom.new(state.max_buyers)
    %{state | waiting_room: waiting_room, enabled: %{}}
  end

  defp has_unsold_tickets?(event) do
    Enum.any?(event.categories, fn {_name, category} ->
      %Inventory{capacity: capacity, sold: sold} = category.inventory
      sold < capacity
    end)
  end
end
