defmodule Ticketera.EventTest do
  use ExUnit.Case, async: true

  alias Ticketera.Event
  alias Ticketera.Inventory

  @attrs %{
    name: "Recital",
    description: "Show de prueba",
    location: "Estadio",
    date: "2027-03-10",
    organizer: "mary"
  }

  defp draft_event do
    {:ok, event} = Event.new("ev-1", @attrs)
    event
  end

  defp on_sale_event do
    {:ok, event} = Event.put_category(draft_event(), "VIP", 45000, 10)
    {:ok, event} = Event.open_sale(event)
    event
  end

  defp available(event, category) do
    Inventory.available(event.categories[category].inventory)
  end

  describe "new/2" do
    test "crea el evento en borrador y sin categorías" do
      event = draft_event()

      assert event.status == :draft
      assert event.categories == %{}
      assert event.name == "Recital"
    end

    test "rechaza nombre, ubicación u organizador vacíos" do
      assert Event.new("ev-1", %{@attrs | name: ""}) == {:error, :invalid_name}
      assert Event.new("ev-1", Map.delete(@attrs, :location)) == {:error, :invalid_location}
      assert Event.new("ev-1", %{@attrs | organizer: "  "}) == {:error, :invalid_organizer}
    end
  end

  describe "update/2" do
    test "actualiza los datos editables en borrador" do
      {:ok, event} =
        Event.update(draft_event(), %{
          name: "Recital Renovado",
          description: "Nueva descripción",
          location: "Arena",
          date: "2027-04-15"
        })

      assert event.name == "Recital Renovado"
      assert event.description == "Nueva descripción"
      assert event.location == "Arena"
      assert event.date == "2027-04-15"
      assert event.organizer == "mary"
      assert event.status == :draft
    end

    test "permite actualización parcial sin pisar campos no enviados" do
      {:ok, event} = Event.update(draft_event(), %{date: "2027-05-01"})

      assert event.name == "Recital"
      assert event.description == "Show de prueba"
      assert event.location == "Estadio"
      assert event.date == "2027-05-01"
    end

    test "rechaza nombre o ubicación vacíos o nulos" do
      assert Event.update(draft_event(), %{name: "  "}) == {:error, :invalid_name}
      assert Event.update(draft_event(), %{name: nil}) == {:error, :invalid_name}
      assert Event.update(draft_event(), %{location: ""}) == {:error, :invalid_location}
      assert Event.update(draft_event(), %{location: nil}) == {:error, :invalid_location}
    end

    test "rechaza si el evento no está en borrador" do
      assert Event.update(on_sale_event(), %{name: "Otro"}) == {:error, :not_draft}

      {:ok, ended} = Event.end_sale(on_sale_event())
      assert Event.update(ended, %{name: "Otro"}) == {:error, :not_draft}

      {:ok, cancelled} = Event.cancel(draft_event())
      assert Event.update(cancelled, %{name: "Otro"}) == {:error, :not_draft}
    end
  end

  describe "put_category/4" do
    test "agrega una categoría con su inventario" do
      {:ok, event} = Event.put_category(draft_event(), "VIP", 45000, 100)

      assert event.categories["VIP"].price == 45000
      assert available(event, "VIP") == 100
    end

    test "reemplaza una categoría que ya existe" do
      {:ok, event} = Event.put_category(draft_event(), "VIP", 45000, 100)
      {:ok, event} = Event.put_category(event, "VIP", 50000, 20)

      assert map_size(event.categories) == 1
      assert event.categories["VIP"].price == 50000
      assert available(event, "VIP") == 20
    end

    test "acepta precio 0" do
      assert {:ok, _event} = Event.put_category(draft_event(), "Gratis", 0, 50)
    end

    test "rechaza nombre vacío o precio negativo" do
      assert Event.put_category(draft_event(), "", 100, 10) == {:error, :invalid_category}
      assert Event.put_category(draft_event(), "VIP", -1, 10) == {:error, :invalid_price}
    end

    test "rechaza capacidad inválida" do
      assert Event.put_category(draft_event(), "VIP", 100, 0) == {:error, :invalid_capacity}
    end

    test "rechaza si el evento no está en borrador" do
      assert Event.put_category(on_sale_event(), "General", 25000, 500) == {:error, :not_draft}
    end
  end

  describe "remove_category/2" do
    test "saca la categoría" do
      {:ok, event} = Event.put_category(draft_event(), "VIP", 45000, 100)
      {:ok, event} = Event.remove_category(event, "VIP")

      assert event.categories == %{}
    end

    test "rechaza una categoría que no existe" do
      assert Event.remove_category(draft_event(), "VIP") == {:error, :unknown_category}
    end

    test "rechaza si el evento no está en borrador" do
      assert Event.remove_category(on_sale_event(), "VIP") == {:error, :not_draft}
    end
  end

  describe "ciclo de vida" do
    test "abre la venta si hay categorías" do
      assert on_sale_event().status == :on_sale
    end

    test "no abre la venta sin categorías" do
      assert Event.open_sale(draft_event()) == {:error, :no_categories}
    end

    test "no abre la venta dos veces" do
      assert Event.open_sale(on_sale_event()) == {:error, :invalid_status}
    end

    test "finaliza la venta solo si está en venta" do
      {:ok, event} = Event.end_sale(on_sale_event())

      assert event.status == :ended
      assert Event.end_sale(draft_event()) == {:error, :invalid_status}
    end

    test "cancela desde borrador y desde en venta" do
      assert {:ok, %Event{status: :cancelled}} = Event.cancel(draft_event())
      assert {:ok, %Event{status: :cancelled}} = Event.cancel(on_sale_event())
    end

    test "no cancela un evento finalizado" do
      {:ok, event} = Event.end_sale(on_sale_event())

      assert Event.cancel(event) == {:error, :invalid_status}
    end
  end

  describe "reserve/3" do
    test "reserva y descuenta de la categoría" do
      {:ok, event} = Event.reserve(on_sale_event(), "VIP", 3)

      assert available(event, "VIP") == 7
    end

    test "rechaza si la venta no está abierta" do
      {:ok, event} = Event.put_category(draft_event(), "VIP", 45000, 10)

      assert Event.reserve(event, "VIP", 1) == {:error, :not_on_sale}
    end

    test "rechaza una categoría que no existe" do
      assert Event.reserve(on_sale_event(), "Campo", 1) == {:error, :unknown_category}
    end

    test "devuelve el error del inventario si no alcanzan" do
      assert Event.reserve(on_sale_event(), "VIP", 11) == {:error, :insufficient_stock}
    end
  end

  describe "release/3" do
    test "libera entradas aunque el evento esté cancelado" do
      {:ok, event} = Event.reserve(on_sale_event(), "VIP", 4)
      {:ok, event} = Event.cancel(event)
      event = Event.release(event, "VIP", 4)

      assert available(event, "VIP") == 10
    end
  end

  describe "sell/3" do
    test "pasa reservadas a vendidas" do
      {:ok, event} = Event.reserve(on_sale_event(), "VIP", 4)
      {:ok, event} = Event.sell(event, "VIP", 4)

      assert event.categories["VIP"].inventory.sold == 4
      assert available(event, "VIP") == 6
    end

    test "rechaza la venta si el evento se canceló mientras pagaban" do
      {:ok, event} = Event.reserve(on_sale_event(), "VIP", 2)
      {:ok, event} = Event.cancel(event)

      assert Event.sell(event, "VIP", 2) == {:error, :not_on_sale}
    end

    test "crashea con una categoría que no existe" do
      assert_raise KeyError, fn -> Event.sell(on_sale_event(), "Campo", 1) end
    end
  end
end
