defmodule Ticketera.Event do
  @moduledoc """
  Un evento con sus categorías de entradas y su ciclo de vida.

  Estados: :draft -> :on_sale -> :ended, y :cancelled desde :draft o :on_sale.
  Las categorías solo se pueden editar en :draft.
  """

  alias Ticketera.Inventory

  defstruct [
    :id,
    :name,
    :description,
    :location,
    :date,
    :organizer,
    :organizer_name,
    status: :draft,
    categories: %{}
  ]

  @doc "Crea el evento en borrador y sin categorías."
  def new(id, attrs) do
    cond do
      not non_empty_string?(attrs[:name]) ->
        {:error, :invalid_name}

      not non_empty_string?(attrs[:location]) ->
        {:error, :invalid_location}

      not non_empty_string?(attrs[:organizer]) ->
        {:error, :invalid_organizer}

      true ->
        {:ok,
         %Ticketera.Event{
           id: id,
           name: attrs[:name],
           description: attrs[:description],
           location: attrs[:location],
           date: attrs[:date],
           organizer: attrs[:organizer],
           organizer_name: attrs[:organizer_name]
         }}
    end
  end

  @doc "Edita los datos del evento. Solo en borrador."
  def update(event, attrs) do
    with :ok <- ensure_draft(event),
         {:ok, name} <- fetch_updated_required(attrs, :name, event.name, :invalid_name),
         {:ok, location} <- fetch_updated_required(attrs, :location, event.location, :invalid_location) do
      description = Map.get(attrs, :description, event.description)
      date = Map.get(attrs, :date, event.date)

      {:ok, %{event | name: name, description: description, location: location, date: date}}
    end
  end

  @doc "Agrega o reemplaza una categoría. Solo en borrador."
  def put_category(event, name, price, capacity) do
    with :ok <- ensure_draft(event),
         :ok <- validate_category(name, price),
         {:ok, inventory} <- Inventory.new(capacity) do
      categories = Map.put(event.categories, name, %{price: price, inventory: inventory})
      {:ok, %{event | categories: categories}}
    end
  end

  @doc "Saca una categoría. Solo en borrador."
  def remove_category(event, name) do
    with :ok <- ensure_draft(event),
         {:ok, _category} <- fetch_category(event, name) do
      {:ok, %{event | categories: Map.delete(event.categories, name)}}
    end
  end

  @doc "Abre la venta. Necesita al menos una categoría."
  def open_sale(%Ticketera.Event{status: :draft} = event) do
    if map_size(event.categories) > 0 do
      {:ok, %{event | status: :on_sale}}
    else
      {:error, :no_categories}
    end
  end

  def open_sale(_event), do: {:error, :invalid_status}

  @doc "Finaliza la venta."
  def end_sale(%Ticketera.Event{status: :on_sale} = event), do: {:ok, %{event | status: :ended}}
  def end_sale(_event), do: {:error, :invalid_status}

  @doc "Cancela el evento, desde borrador o en venta."
  def cancel(%Ticketera.Event{status: status} = event) when status in [:draft, :on_sale] do
    {:ok, %{event | status: :cancelled}}
  end

  def cancel(_event), do: {:error, :invalid_status}

  @doc "Reserva entradas de una categoría. Solo con la venta abierta."
  def reserve(event, category, quantity) do
    with :ok <- ensure_on_sale(event),
         {:ok, cat} <- fetch_category(event, category),
         {:ok, inventory} <- Inventory.reserve(cat.inventory, quantity) do
      {:ok, put_inventory(event, category, inventory)}
    end
  end

  @doc "Libera entradas reservadas. Funciona en cualquier estado."
  def release(event, category, quantity) do
    inventory = Map.fetch!(event.categories, category).inventory
    put_inventory(event, category, Inventory.release(inventory, quantity))
  end

  @doc "Confirma la venta de entradas reservadas. Solo con la venta abierta."
  def sell(%Ticketera.Event{status: :on_sale} = event, category, quantity) do
    inventory = Map.fetch!(event.categories, category).inventory
    {:ok, put_inventory(event, category, Inventory.sell(inventory, quantity))}
  end

  def sell(_event, _category, _quantity), do: {:error, :not_on_sale}

  defp ensure_draft(%Ticketera.Event{status: :draft}), do: :ok
  defp ensure_draft(_event), do: {:error, :not_draft}

  defp ensure_on_sale(%Ticketera.Event{status: :on_sale}), do: :ok
  defp ensure_on_sale(_event), do: {:error, :not_on_sale}

  defp fetch_category(event, name) do
    case Map.fetch(event.categories, name) do
      {:ok, category} -> {:ok, category}
      :error -> {:error, :unknown_category}
    end
  end

  defp validate_category(name, price) do
    cond do
      not non_empty_string?(name) -> {:error, :invalid_category}
      not (is_integer(price) and price >= 0) -> {:error, :invalid_price}
      true -> :ok
    end
  end

  defp put_inventory(event, category, inventory) do
    categories =
      Map.update!(event.categories, category, fn cat -> %{cat | inventory: inventory} end)

    %{event | categories: categories}
  end

  defp non_empty_string?(value), do: is_binary(value) and String.trim(value) != ""

  defp fetch_updated_required(attrs, key, current_value, error_reason) do
    if Map.has_key?(attrs, key) do
      value = Map.get(attrs, key)
      if non_empty_string?(value), do: {:ok, value}, else: {:error, error_reason}
    else
      {:ok, current_value}
    end
  end
end
