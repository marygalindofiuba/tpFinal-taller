defmodule Ticketera.Reservations do
  @moduledoc """
  Las reservas activas de un evento.

  Se guardan por `user_id`: como un mapa no repite claves, cada usuario tiene
  como mucho una reserva activa (consigna, 3.3). Cuando una reserva se confirma,
  se cancela o vence, sale de la colección y se devuelve, para que el proceso
  del evento actualice el inventario.
  """

  alias Ticketera.Reservation

  defstruct by_user: %{}

  @doc "Crea la colección vacía."
  def new, do: %Ticketera.Reservations{}

  @doc "Agrega una reserva. Rechaza si el usuario ya tiene una activa."
  def add(%Ticketera.Reservations{by_user: by_user} = reservations, %Reservation{} = reservation) do
    if Map.has_key?(by_user, reservation.user_id) do
      {:error, :already_reserved}
    else
      {:ok, %{reservations | by_user: Map.put(by_user, reservation.user_id, reservation)}}
    end
  end

  @doc "La reserva activa del usuario."
  def fetch(%Ticketera.Reservations{by_user: by_user}, user_id) do
    case Map.fetch(by_user, user_id) do
      {:ok, reservation} -> {:ok, reservation}
      :error -> {:error, :no_reservation}
    end
  end

  @doc "Busca una reserva activa por su id, sea de quien sea."
  def find(%Ticketera.Reservations{by_user: by_user}, reservation_id) do
    case Enum.find(Map.values(by_user), fn reservation -> reservation.id == reservation_id end) do
      nil -> {:error, :no_reservation}
      reservation -> {:ok, reservation}
    end
  end

  @doc "Todas las reservas activas."
  def to_list(%Ticketera.Reservations{by_user: by_user}), do: Map.values(by_user)

  @doc "Confirma la reserva del usuario y la saca de la colección."
  def confirm(reservations, user_id, now) do
    with {:ok, reservation} <- fetch(reservations, user_id),
         {:ok, confirmed} <- Reservation.confirm(reservation, user_id, now) do
      {:ok, confirmed, remove(reservations, user_id)}
    end
  end

  @doc "Cancela la reserva del usuario y la saca de la colección."
  def cancel(reservations, user_id, now) do
    with {:ok, reservation} <- fetch(reservations, user_id),
         {:ok, cancelled} <- Reservation.cancel(reservation, user_id, now) do
      {:ok, cancelled, remove(reservations, user_id)}
    end
  end

  @doc """
  Vence la reserva `reservation_id` del usuario. La llama el proceso cuando
  dispara el timer. Si esa reserva ya no está, devuelve `{:error, :not_found}`.
  """
  def expire(reservations, user_id, reservation_id) do
    case fetch(reservations, user_id) do
      {:ok, %Reservation{id: ^reservation_id} = reservation} ->
        {:ok, expired} = Reservation.expire(reservation)
        {:ok, expired, remove(reservations, user_id)}

      _other ->
        {:error, :not_found}
    end
  end

  defp remove(%Ticketera.Reservations{by_user: by_user} = reservations, user_id) do
    %{reservations | by_user: Map.delete(by_user, user_id)}
  end
end
