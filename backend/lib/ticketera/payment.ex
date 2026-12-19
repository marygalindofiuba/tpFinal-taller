defmodule Ticketera.Payment do
  @moduledoc """
  Pago simulado con tarjetas de prueba fijas.

    * `approved_card/0`: el pago se aprueba.
    * `rejected_card/0`: el banco rechaza el pago.
    * `failing_card/0`: el procesador de pagos falla.

  Cualquier otro número es una tarjeta inválida.
  """

  @approved_card "4111111111111111"
  @rejected_card "4000000000000002"
  @failing_card "4000000000000119"

  def approved_card, do: @approved_card
  def rejected_card, do: @rejected_card
  def failing_card, do: @failing_card

  @doc "Cobra `amount` (entero, en pesos) a la tarjeta."
  def charge(card, amount) when is_binary(card) and is_integer(amount) and amount >= 0 do
    case card do
      @approved_card -> {:ok, %{amount: amount, card_last4: String.slice(card, -4, 4)}}
      @rejected_card -> {:error, :payment_rejected}
      @failing_card -> {:error, :payment_error}
      _other -> {:error, :invalid_card}
    end
  end
end
