defmodule Ticketera.ReservationsTest do
  use ExUnit.Case, async: true

  alias Ticketera.Reservation
  alias Ticketera.Reservations

  # Reserva creada en el instante 0: vence en 1000 ms.
  defp reservation(id, user_id) do
    Reservation.new(
      id,
      %{
        user_id: user_id,
        event_id: "ev-1",
        category: "VIP",
        quantity: 2,
        ttl: 1_000,
        deadline: 5_000
      },
      0
    )
  end

  defp with_reservation(id, user_id) do
    {:ok, reservations} = Reservations.add(Reservations.new(), reservation(id, user_id))
    reservations
  end

  describe "new/0 y fetch/2" do
    test "la colección arranca vacía" do
      assert Reservations.fetch(Reservations.new(), "ana") == {:error, :no_reservation}
    end
  end

  describe "add/2" do
    test "agrega la reserva y se puede buscar por usuario" do
      reservations = with_reservation("res-1", "ana")

      assert {:ok, %Reservation{id: "res-1"}} = Reservations.fetch(reservations, "ana")
    end

    test "un usuario no puede tener dos reservas activas" do
      reservations = with_reservation("res-1", "ana")

      assert Reservations.add(reservations, reservation("res-2", "ana")) ==
               {:error, :already_reserved}
    end

    test "usuarios distintos reservan cada uno la suya" do
      reservations = with_reservation("res-1", "ana")

      assert {:ok, reservations} = Reservations.add(reservations, reservation("res-2", "beto"))
      assert {:ok, %Reservation{id: "res-2"}} = Reservations.fetch(reservations, "beto")
    end

    test "rechaza aunque la reserva anterior ya venció y el timer no llegó" do
      # La reserva de ana venció en 1000 pero nadie llamó a expire: sigue en la colección.
      reservations = with_reservation("res-1", "ana")

      assert Reservations.add(reservations, reservation("res-2", "ana")) ==
               {:error, :already_reserved}
    end
  end

  describe "find/2 y to_list/1" do
    test "busca una reserva por id sin importar el dueño" do
      {:ok, reservations} =
        Reservations.add(with_reservation("res-1", "ana"), reservation("res-2", "beto"))

      assert {:ok, %Reservation{user_id: "beto"}} = Reservations.find(reservations, "res-2")
      assert Reservations.find(reservations, "res-9") == {:error, :no_reservation}
    end

    test "lista todas las reservas activas" do
      {:ok, reservations} =
        Reservations.add(with_reservation("res-1", "ana"), reservation("res-2", "beto"))

      assert reservations |> Reservations.to_list() |> Enum.map(& &1.id) |> Enum.sort() ==
               ["res-1", "res-2"]

      assert Reservations.to_list(Reservations.new()) == []
    end
  end

  describe "confirm/3" do
    test "confirma, la saca de la colección y el usuario puede volver a reservar" do
      reservations = with_reservation("res-1", "ana")

      assert {:ok, confirmed, reservations} = Reservations.confirm(reservations, "ana", 500)
      assert confirmed.status == :confirmed
      assert Reservations.fetch(reservations, "ana") == {:error, :no_reservation}
      assert {:ok, _reservations} = Reservations.add(reservations, reservation("res-2", "ana"))
    end

    test "un usuario sin reserva no puede confirmar" do
      assert Reservations.confirm(Reservations.new(), "ana", 500) ==
               {:error, :no_reservation}
    end

    test "una reserva vencida no se confirma y queda hasta que llegue el timer" do
      reservations = with_reservation("res-1", "ana")

      assert Reservations.confirm(reservations, "ana", 1_000) == {:error, :expired}
      assert {:ok, %Reservation{id: "res-1"}} = Reservations.fetch(reservations, "ana")
    end
  end

  describe "cancel/3" do
    test "cancela y la saca de la colección" do
      reservations = with_reservation("res-1", "ana")

      assert {:ok, cancelled, reservations} = Reservations.cancel(reservations, "ana", 500)
      assert cancelled.status == :cancelled
      assert Reservations.fetch(reservations, "ana") == {:error, :no_reservation}
    end

    test "un usuario sin reserva no puede cancelar" do
      assert Reservations.cancel(Reservations.new(), "ana", 500) == {:error, :no_reservation}
    end
  end

  describe "expire/3" do
    test "vence la reserva y la saca de la colección" do
      reservations = with_reservation("res-1", "ana")

      assert {:ok, expired, reservations} = Reservations.expire(reservations, "ana", "res-1")
      assert expired.status == :expired
      assert Reservations.fetch(reservations, "ana") == {:error, :no_reservation}
    end

    test "un timer que llega después de confirmar no encuentra nada" do
      {:ok, _confirmed, reservations} =
        Reservations.confirm(with_reservation("res-1", "ana"), "ana", 500)

      assert Reservations.expire(reservations, "ana", "res-1") == {:error, :not_found}
    end

    test "el timer de una reserva vieja no vence la nueva del mismo usuario" do
      {:ok, _cancelled, reservations} =
        Reservations.cancel(with_reservation("res-1", "ana"), "ana", 500)

      {:ok, reservations} = Reservations.add(reservations, reservation("res-2", "ana"))

      assert Reservations.expire(reservations, "ana", "res-1") == {:error, :not_found}
      assert {:ok, %Reservation{id: "res-2"}} = Reservations.fetch(reservations, "ana")
    end
  end
end
