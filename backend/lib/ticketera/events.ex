defmodule Ticketera.Events do
  @moduledoc """
  API para crear y consultar eventos administrados por procesos OTP.

  Cada evento vive en su propio `Ticketera.EventServer`, registrado por id y
  supervisado de forma dinámica.
  """

  alias Ticketera.{Event, EventServer}

  @default_max_buyers 50
  @default_buy_window_ms 300_000
  @default_reservation_ms 300_000
  @default_max_per_reservation 4

  def create(event_id, attrs), do: create(event_id, attrs, [])

  def create(event_id, attrs, opts) when is_list(opts) do
    with :ok <- validate_options(opts),
         {:ok, event} <- Event.new(event_id, attrs),
         {:ok, config} <- validate_config(opts) do
      case DynamicSupervisor.start_child(
             Ticketera.EventSupervisor,
             {EventServer, {event, config}}
           ) do
        {:ok, _pid} -> {:ok, event}
        {:error, {:already_started, _pid}} -> {:error, :already_exists}
        {:error, {:already_present, _child_id}} -> {:error, :already_exists}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  def create(_event_id, _attrs, _opts), do: {:error, :invalid_options}

  def fetch(event_id), do: call(event_id, :fetch)
  def update(event_id, attrs), do: call(event_id, {:update, attrs})

  def put_category(event_id, name, price, capacity),
    do: call(event_id, {:put_category, name, price, capacity})

  def remove_category(event_id, name), do: call(event_id, {:remove_category, name})
  def open_sale(event_id), do: call(event_id, :open_sale)
  def end_sale(event_id), do: call(event_id, :end_sale)
  def cancel(event_id), do: call(event_id, :cancel)
  def join_waiting_room(event_id, user_id), do: call(event_id, {:join_waiting_room, user_id})
  def waiting_room_status(event_id, user_id), do: call(event_id, {:waiting_room_status, user_id})
  def leave_waiting_room(event_id, user_id), do: call(event_id, {:leave_waiting_room, user_id})
  def waiting_room_stats(event_id), do: call(event_id, :waiting_room_stats)

  def reserve(event_id, user_id, category, quantity),
    do: call(event_id, {:reserve, user_id, category, quantity})

  def cancel_reservation(event_id, user_id, reservation_id),
    do: call(event_id, {:cancel_reservation, user_id, reservation_id})

  def confirm_purchase(event_id, user_id, reservation_id, card),
    do: call(event_id, {:confirm_purchase, user_id, reservation_id, card})

  def stop(event_id) do
    case Registry.lookup(Ticketera.EventRegistry, event_id) do
      [{pid, _value}] -> DynamicSupervisor.terminate_child(Ticketera.EventSupervisor, pid)
      [] -> {:error, :unknown_event}
    end
  end

  defp call(event_id, message) do
    case Registry.lookup(Ticketera.EventRegistry, event_id) do
      [{pid, _value}] -> GenServer.call(pid, message)
      [] -> {:error, :unknown_event}
    end
  end

  defp validate_config(opts) do
    max_buyers = Keyword.get(opts, :max_buyers, @default_max_buyers)
    buy_window_ms = Keyword.get(opts, :buy_window_ms, @default_buy_window_ms)
    reservation_ms = Keyword.get(opts, :reservation_ms, @default_reservation_ms)
    max_per_reservation = Keyword.get(opts, :max_per_reservation, @default_max_per_reservation)

    cond do
      not positive_integer?(max_buyers) ->
        {:error, :invalid_max_buyers}

      not positive_integer?(buy_window_ms) ->
        {:error, :invalid_buy_window}

      not positive_integer?(reservation_ms) ->
        {:error, :invalid_reservation_ms}

      not positive_integer?(max_per_reservation) ->
        {:error, :invalid_max_per_reservation}

      true ->
        {:ok,
         %{
           max_buyers: max_buyers,
           buy_window_ms: buy_window_ms,
           reservation_ms: reservation_ms,
           max_per_reservation: max_per_reservation
         }}
    end
  end

  defp positive_integer?(value), do: is_integer(value) and value > 0

  defp validate_options(opts) do
    if Keyword.keyword?(opts), do: :ok, else: {:error, :invalid_options}
  end
end
