defmodule Ticketera.Reservation do
  @moduledoc """
  Una reserva temporal de entradas.

  Estados: :active -> :confirmed, :cancelled o :expired.
  El tiempo va en milisegundos y llega como argumento (`now`).
  """

  defstruct [:id, :user_id, :event_id, :category, :quantity, :expires_at, status: :active]

  @doc """
  Crea una reserva activa. Vence a los `ttl` ms, o en `deadline` si llega antes
  (el fin de la habilitación del usuario).
  """
  def new(id, attrs, now) when is_integer(attrs.ttl) and attrs.ttl > 0 do
    %Ticketera.Reservation{
      id: id,
      user_id: attrs.user_id,
      event_id: attrs.event_id,
      category: attrs.category,
      quantity: attrs.quantity,
      expires_at: min(now + attrs.ttl, attrs.deadline)
    }
  end

  @doc "Una reserva está vencida si ya pasó su vencimiento, figure o no como :expired."
  def expired?(%Ticketera.Reservation{expires_at: expires_at}, now), do: now >= expires_at

  @doc "Confirma la compra. Solo el dueño, y solo si está activa y no venció."
  def confirm(reservation, user_id, now) do
    with :ok <- ensure_owner(reservation, user_id),
         :ok <- ensure_usable(reservation, now) do
      {:ok, %{reservation | status: :confirmed}}
    end
  end

  @doc "Cancela la reserva. Mismas condiciones que confirmar."
  def cancel(reservation, user_id, now) do
    with :ok <- ensure_owner(reservation, user_id),
         :ok <- ensure_usable(reservation, now) do
      {:ok, %{reservation | status: :cancelled}}
    end
  end

  @doc "La marca vencida. La llama el proceso del evento cuando dispara el timer."
  def expire(%Ticketera.Reservation{status: :active} = reservation) do
    {:ok, %{reservation | status: :expired}}
  end

  def expire(_reservation), do: {:error, :not_active}

  defp ensure_owner(%Ticketera.Reservation{user_id: user_id}, user_id), do: :ok
  defp ensure_owner(_reservation, _user_id), do: {:error, :no_reservation}

  defp ensure_usable(%Ticketera.Reservation{status: :active} = reservation, now) do
    if expired?(reservation, now), do: {:error, :expired}, else: :ok
  end

  defp ensure_usable(%Ticketera.Reservation{status: :confirmed}, _now),
    do: {:error, :already_confirmed}

  defp ensure_usable(%Ticketera.Reservation{status: :cancelled}, _now), do: {:error, :cancelled}
  defp ensure_usable(%Ticketera.Reservation{status: :expired}, _now), do: {:error, :expired}
end
