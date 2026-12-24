defmodule Ticketera.EventParamsTest do
  use ExUnit.Case, async: true
  alias Ticketera.{EventParams, Events}

  @now ~U[2026-12-24 12:00:00Z]
  @valid %{"name" => "Recital", "location" => "Obras", "date" => "2027-03-20T21:00:00Z"}

  describe "create/2" do
    test "sin descripción ni settings usa texto vacío y ninguna opción" do
      assert EventParams.create(@valid, @now) ==
               {:ok,
                %{
                  name: "Recital",
                  location: "Obras",
                  description: "",
                  date: ~U[2027-03-20 21:00:00Z]
                }, []}
    end

    test "pasa la fecha a UTC" do
      data = %{@valid | "date" => "2027-03-20T21:00:00-03:00"}
      assert {:ok, %{date: ~U[2027-03-21 00:00:00Z]}, []} = EventParams.create(data, @now)
    end

    test "rechaza campos que faltan, sobran o son de otro tipo" do
      for field <- ~w(name location date) do
        assert {:error, :invalid_data} = EventParams.create(Map.delete(@valid, field), @now)
        assert {:error, :invalid_data} = EventParams.create(Map.put(@valid, field, 1), @now)
      end

      for {field, value} <- [
            {"nmae", "x"},
            {"description", nil},
            {"settings", []},
            {"settings", %{"max" => 1}}
          ] do
        assert {:error, :invalid_data} = EventParams.create(Map.put(@valid, field, value), @now)
      end
    end

    test "la fecha tiene que ser válida y futura" do
      for date <- ["mañana", "2027-03-20", "2026-12-24T12:00:00Z", "2020-01-01T00:00:00Z"] do
        assert {:error, :invalid_date} = EventParams.create(%{@valid | "date" => date}, @now)
      end
    end

    test "cada setting inválido llega a Events con su propio error" do
      for {field, reason} <- [
            {"max_buyers", :invalid_max_buyers},
            {"buy_window_ms", :invalid_buy_window},
            {"reservation_ms", :invalid_reservation_ms},
            {"max_per_reservation", :invalid_max_per_reservation}
          ] do
        {:ok, attrs, opts} = EventParams.create(Map.put(@valid, "settings", %{field => 0}), @now)

        assert {:error, ^reason} =
                 Events.create("e-#{field}", Map.put(attrs, :organizer, "u1"), opts)
      end
    end
  end

  describe "update/2" do
    test "devuelve solo lo que cambia" do
      assert {:ok, "e1", %{name: "Otro"}} ==
               EventParams.update(%{"event_id" => "e1", "name" => "Otro"}, @now)

      assert {:ok, "e1", %{}} == EventParams.update(%{"event_id" => "e1"}, @now)
    end

    test "rechaza lo inválido" do
      assert {:error, :invalid_data} = EventParams.update(%{"name" => "Otro"}, @now)

      assert {:error, :invalid_data} =
               EventParams.update(%{"event_id" => "e1", "nmae" => "x"}, @now)

      assert {:error, :invalid_data} =
               EventParams.update(%{"event_id" => "e1", "settings" => %{}}, @now)

      assert {:error, :invalid_date} =
               EventParams.update(%{"event_id" => "e1", "date" => "x"}, @now)
    end
  end

  test "category/1 exige los cuatro campos con su tipo" do
    data = %{"event_id" => "e1", "category" => "VIP", "price" => 0, "capacity" => 10}
    assert {:ok, "e1", %{name: "VIP", price: 0, capacity: 10}} = EventParams.category(data)

    for bad <- [Map.delete(data, "price"), %{data | "price" => "10"}, Map.put(data, "extra", 1)] do
      assert {:error, :invalid_data} = EventParams.category(bad)
    end
  end
end
