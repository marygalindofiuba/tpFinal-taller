defmodule Ticketera.EventViewTest do
  use ExUnit.Case, async: true
  alias Ticketera.{Event, EventView}

  defp event do
    {:ok, event} =
      Event.new("e1", %{
        name: "Recital",
        description: "",
        location: "Obras",
        date: ~U[2027-03-20 21:00:00Z],
        organizer: "u1",
        organizer_name: "Productora Sur"
      })

    event
  end

  defp with_categories(categories) do
    event =
      Enum.reduce(categories, event(), fn {name, price, capacity}, event ->
        {:ok, event} = Event.put_category(event, name, price, capacity)
        event
      end)

    {:ok, event} = Event.open_sale(event)
    event
  end

  test "arma el objeto del protocolo y se puede pasar a JSON" do
    event = with_categories([{"General", 25_000, 500}])
    {:ok, event} = Event.reserve(event, "General", 2)

    assert event |> EventView.render() |> JSON.encode!() |> JSON.decode!() == %{
             "event_id" => "e1",
             "name" => "Recital",
             "description" => "",
             "location" => "Obras",
             "date" => "2027-03-20T21:00:00Z",
             "organizer" => "Productora Sur",
             "status" => "on_sale",
             "sold_out" => false,
             "categories" => [
               %{
                 "category" => "General",
                 "price" => 25_000,
                 "capacity" => 500,
                 "available" => 498
               }
             ]
           }
  end

  test "ordena por precio de mayor a menor y desempata por nombre" do
    event =
      with_categories([
        {"General", 10, 5},
        {"Platea B", 20, 5},
        {"VIP", 50, 5},
        {"Platea A", 20, 5}
      ])

    assert Enum.map(EventView.render(event).categories, & &1.category) ==
             ["VIP", "Platea A", "Platea B", "General"]
  end

  test "está agotado solo cuando se vendió todo" do
    refute EventView.render(event()).sold_out

    {:ok, event} = Event.reserve(with_categories([{"VIP", 50, 2}]), "VIP", 2)
    refute EventView.render(event).sold_out

    {:ok, event} = Event.sell(event, "VIP", 2)
    assert EventView.render(event).sold_out
  end
end
