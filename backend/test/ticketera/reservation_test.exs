defmodule Ticketera.ReservationTest do
  use ExUnit.Case, async: true

  alias Ticketera.Reservation

  @attrs %{
    user_id: "ana",
    event_id: "ev-1",
    category: "VIP",
    quantity: 2,
    ttl: 1_000,
    deadline: 5_000
  }

  # Reserva creada en el instante 0: vence en 1000 ms.
  defp active_reservation(attrs \\ %{}) do
    Reservation.new("res-1", Map.merge(@attrs, attrs), 0)
  end

  defp with_status(status), do: %{active_reservation() | status: status}

  describe "new/3" do
    test "crea la reserva activa con los datos del pedido" do
      reservation = active_reservation()

      assert reservation.status == :active
      assert reservation.user_id == "ana"
      assert reservation.category == "VIP"
      assert reservation.quantity == 2
    end

    test "vence a los ttl ms si la habilitación dura más" do
      assert active_reservation().expires_at == 1_000
    end

    test "no dura más que la habilitación del usuario" do
      assert active_reservation(%{deadline: 600}).expires_at == 600
    end

    test "un ttl inválido es un bug y hace caer al proceso" do
      assert_raise FunctionClauseError, fn -> active_reservation(%{ttl: 0}) end
      assert_raise FunctionClauseError, fn -> active_reservation(%{ttl: nil}) end
    end

    test "el deadline es obligatorio" do
      # Map.reject en vez de Map.delete: con Map.delete el compilador sabe que
      # falta :deadline y avisa que la llamada falla, que es justo lo que se prueba.
      attrs = Map.reject(@attrs, fn {key, _value} -> key == :deadline end)

      assert_raise KeyError, fn -> Reservation.new("res-1", attrs, 0) end
    end
  end

  describe "expired?/2" do
    test "no está vencida antes del vencimiento" do
      refute Reservation.expired?(active_reservation(), 999)
    end

    test "está vencida justo en el vencimiento y después" do
      assert Reservation.expired?(active_reservation(), 1_000)
      assert Reservation.expired?(active_reservation(), 2_000)
    end
  end

  describe "confirm/3" do
    test "el dueño la confirma a tiempo" do
      assert {:ok, reservation} = Reservation.confirm(active_reservation(), "ana", 500)
      assert reservation.status == :confirmed
    end

    test "otro usuario no la puede confirmar" do
      assert Reservation.confirm(active_reservation(), "beto", 500) == {:error, :no_reservation}
    end

    test "a otro usuario no le dice si la reserva venció" do
      assert Reservation.confirm(active_reservation(), "beto", 2_000) == {:error, :no_reservation}
    end

    test "rechaza una reserva vencida aunque el timer no la haya marcado" do
      assert Reservation.confirm(active_reservation(), "ana", 1_000) == {:error, :expired}
    end

    test "confirmar dos veces no genera una segunda compra" do
      {:ok, confirmed} = Reservation.confirm(active_reservation(), "ana", 500)

      assert Reservation.confirm(confirmed, "ana", 600) == {:error, :already_confirmed}
    end

    test "rechaza reservas canceladas o marcadas como vencidas" do
      assert Reservation.confirm(with_status(:cancelled), "ana", 500) == {:error, :cancelled}
      assert Reservation.confirm(with_status(:expired), "ana", 500) == {:error, :expired}
    end
  end

  describe "cancel/3" do
    test "el dueño la cancela a tiempo" do
      assert {:ok, reservation} = Reservation.cancel(active_reservation(), "ana", 500)
      assert reservation.status == :cancelled
    end

    test "otro usuario no la puede cancelar" do
      assert Reservation.cancel(active_reservation(), "beto", 500) == {:error, :no_reservation}
    end

    test "una reserva vencida no se cancela: queda como vencida" do
      assert Reservation.cancel(active_reservation(), "ana", 1_000) == {:error, :expired}
    end

    test "una compra confirmada no se puede cancelar" do
      assert Reservation.cancel(with_status(:confirmed), "ana", 500) ==
               {:error, :already_confirmed}
    end
  end

  describe "expire/1" do
    test "marca vencida una reserva activa" do
      assert {:ok, reservation} = Reservation.expire(active_reservation())
      assert reservation.status == :expired
    end

    test "un timer que llega tarde no pisa una reserva confirmada o cancelada" do
      assert Reservation.expire(with_status(:confirmed)) == {:error, :not_active}
      assert Reservation.expire(with_status(:cancelled)) == {:error, :not_active}
    end
  end
end
