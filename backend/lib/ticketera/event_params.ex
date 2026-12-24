defmodule Ticketera.EventParams do
  @moduledoc """
  Valida el `data` de los pedidos del organizador y lo pasa a lo que espera
  `Ticketera.Events`.

  Acá se controla la forma: que estén los campos, que sean del tipo correcto y
  que no sobre ninguno. Las reglas del evento (nombre vacío, precio negativo)
  las sigue controlando `Event`.
  """

  @text_fields %{"name" => :name, "description" => :description, "location" => :location}

  @settings %{
    "max_buyers" => :max_buyers,
    "buy_window_ms" => :buy_window_ms,
    "reservation_ms" => :reservation_ms,
    "max_per_reservation" => :max_per_reservation
  }

  @doc "`create_event`: devuelve los datos del evento y las opciones de venta."
  def create(data, now) do
    data = Map.put_new(data, "description", "")
    {settings, fields} = Map.pop(data, "settings", %{})

    with :ok <- require_fields(fields, ~w(name location date)),
         {:ok, attrs} <- parse_fields(fields, now),
         {:ok, opts} <- parse_settings(settings) do
      {:ok, attrs, opts}
    end
  end

  @doc "`update_event`: devuelve el id y solo los campos que cambian."
  def update(data, now) do
    {event_id, fields} = Map.pop(data, "event_id")

    with {:ok, changes} <- parse_fields(fields, now) do
      if is_binary(event_id), do: {:ok, event_id, changes}, else: {:error, :invalid_data}
    end
  end

  @doc "`put_category`: devuelve el id y los datos de la categoría."
  def category(
        %{"event_id" => event_id, "category" => name, "price" => price, "capacity" => capacity} =
          data
      )
      when map_size(data) == 4 and is_binary(event_id) and is_binary(name) and
             is_integer(price) and is_integer(capacity) do
    {:ok, event_id, %{name: name, price: price, capacity: capacity}}
  end

  def category(_data), do: {:error, :invalid_data}

  defp require_fields(data, names) do
    if Enum.all?(names, &Map.has_key?(data, &1)), do: :ok, else: {:error, :invalid_data}
  end

  defp parse_fields(fields, now) do
    Enum.reduce_while(fields, {:ok, %{}}, fn {name, value}, {:ok, attrs} ->
      case parse_field(name, value, now) do
        {:ok, key, parsed} -> {:cont, {:ok, Map.put(attrs, key, parsed)}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp parse_field("date", value, now) when is_binary(value) do
    with {:ok, date, _offset} <- DateTime.from_iso8601(value),
         :gt <- DateTime.compare(date, now) do
      {:ok, :date, date}
    else
      _invalid_or_past -> {:error, :invalid_date}
    end
  end

  defp parse_field(name, value, _now) when is_map_key(@text_fields, name) and is_binary(value),
    do: {:ok, @text_fields[name], value}

  defp parse_field(_name, _value, _now), do: {:error, :invalid_data}

  # Los valores los valida Events.create, que tiene un error para cada uno.
  defp parse_settings(settings) when is_map(settings) do
    if Enum.all?(Map.keys(settings), &is_map_key(@settings, &1)) do
      {:ok, Enum.map(settings, fn {name, value} -> {@settings[name], value} end)}
    else
      {:error, :invalid_data}
    end
  end

  defp parse_settings(_settings), do: {:error, :invalid_data}
end
