defmodule Ticketera.PaymentTest do
  use ExUnit.Case, async: true

  alias Ticketera.Payment

  test "la tarjeta aprobada cobra el monto" do
    assert {:ok, %{amount: 300, card_last4: "1111"}} =
             Payment.charge(Payment.approved_card(), 300)
  end

  test "la tarjeta rechazada devuelve :payment_rejected" do
    assert Payment.charge(Payment.rejected_card(), 300) == {:error, :payment_rejected}
  end

  test "la tarjeta con error devuelve :payment_error" do
    assert Payment.charge(Payment.failing_card(), 300) == {:error, :payment_error}
  end

  test "una tarjeta desconocida es inválida" do
    assert Payment.charge("1234", 300) == {:error, :invalid_card}
  end

  test "una tarjeta que no es texto es un bug y hace caer al proceso" do
    # El valor pasa por una función para que el compilador no vea el nil.
    not_a_card = Function.identity(nil)

    assert_raise FunctionClauseError, fn -> Payment.charge(not_a_card, 300) end
  end

  test "un monto inválido es un bug y hace caer al proceso" do
    assert_raise FunctionClauseError, fn -> Payment.charge(Payment.approved_card(), -1) end
  end
end
