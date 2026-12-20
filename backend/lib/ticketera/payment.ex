defmodule Ticketera.Payment do
  @moduledoc """
  Pago simulado. Cada medio de prueba tiene un resultado fijo (ver
  docs/protocolo.md, "Medios de pago de prueba"):

    * Tarjetas 4000000000000001 a 4000000000000003: aprobadas.
    * Tarjetas 4000000000000004 y 4000000000000005: rechazadas.
    * Tarjeta 4000000000000006: falla el procesador de pagos.
    * Mercado Pago (`%{method: "mp"}`): aprobado siempre.

  El medio de pago llega como mapa con claves átomo:
  `%{method: "card", card_number: "..."}` o `%{method: "mp"}`.
  """

  @approved_cards ["4000000000000001", "4000000000000002", "4000000000000003"]
  @rejected_cards ["4000000000000004", "4000000000000005"]
  @failing_card "4000000000000006"

  def approved_card, do: hd(@approved_cards)
  def rejected_card, do: hd(@rejected_cards)
  def failing_card, do: @failing_card

  @doc """
  Cobra `amount` (entero, en pesos) con el medio de pago.

  Un mapa que no es un medio válido devuelve `{:error, :invalid_data}`; un
  valor que ni siquiera es un mapa es un bug del llamador y crashea.
  """
  def charge(%{method: "card", card_number: number}, amount)
      when is_binary(number) and is_integer(amount) and amount >= 0 do
    cond do
      number in @approved_cards -> {:ok, %{amount: amount}}
      number in @rejected_cards -> {:error, :payment_rejected}
      number == @failing_card -> {:error, :payment_error}
      true -> {:error, :invalid_card}
    end
  end

  def charge(%{method: "mp"}, amount) when is_integer(amount) and amount >= 0 do
    {:ok, %{amount: amount}}
  end

  def charge(payment, amount) when is_map(payment) and is_integer(amount) and amount >= 0 do
    {:error, :invalid_data}
  end
end
