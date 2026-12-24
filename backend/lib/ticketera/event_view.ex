defmodule Ticketera.EventView do
  @moduledoc "Arma el objeto `event` del protocolo a partir de un `Event`."

  alias Ticketera.{Event, Inventory}

  def render(%Event{} = event) do
    %{
      event_id: event.id,
      name: event.name,
      description: event.description,
      location: event.location,
      date: DateTime.to_iso8601(event.date),
      organizer: event.organizer_name,
      status: event.status,
      sold_out: sold_out?(event.categories),
      categories: render_categories(event.categories)
    }
  end

  # De la más cara a la más barata; si empatan, por nombre.
  defp render_categories(categories) do
    categories
    |> Enum.sort_by(fn {name, category} -> {-category.price, name} end)
    |> Enum.map(fn {name, %{price: price, inventory: inventory}} ->
      %{
        category: name,
        price: price,
        capacity: inventory.capacity,
        available: Inventory.available(inventory)
      }
    end)
  end

  # Una entrada reservada puede volver a estar disponible: solo cuentan las vendidas.
  defp sold_out?(categories) when map_size(categories) == 0, do: false

  defp sold_out?(categories) do
    Enum.all?(categories, fn {_name, %{inventory: inventory}} ->
      inventory.sold == inventory.capacity
    end)
  end
end
