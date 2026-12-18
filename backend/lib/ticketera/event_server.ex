defmodule Ticketera.EventServer do
  @moduledoc """
  Proceso dueño del estado en memoria de un evento y su sala de espera.

  Cada evento tiene un proceso independiente. El reinicio automático queda
  pendiente hasta incorporar persistencia desde la cual recuperar el estado.
  """

  use GenServer

  alias Ticketera.{Event, Inventory, WaitingRoom}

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
       enabled: %{}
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
        state = clear_waiting_room(%{state | event: event})
        {:reply, {:ok, event}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call(:cancel, _from, state) do
    case Event.cancel(state.event) do
      {:ok, event} ->
        state = clear_waiting_room(%{state | event: event})
        {:reply, {:ok, event}, state}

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
          state = release_slot(state, user_id)
          {:reply, :ok, admit_waiters(state)}
        else
          {:reply, {:error, :not_in_room}, state}
        end
    end
  end

  def handle_call(:waiting_room_stats, _from, state) do
    stats = %{
      waiting: WaitingRoom.size(state.waiting_room),
      enabled: map_size(state.enabled),
      enabled_limit: state.max_buyers
    }

    {:reply, {:ok, stats}, state}
  end

  @impl true
  def handle_info({:admission_expired, user_id, token}, state) do
    case Map.get(state.enabled, user_id) do
      %{token: ^token} ->
        state = state |> release_slot(user_id) |> admit_waiters()
        {:noreply, state}

      _stale_timer ->
        {:noreply, state}
    end
  end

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
        {:ok, %{status: :enabled, expires_at: expires_at}}

      :error ->
        case WaitingRoom.position(state.waiting_room, user_id) do
          {:ok, position} -> {:ok, %{status: :waiting, position: position}}
          {:error, :not_in_queue} -> {:error, :not_in_room}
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
