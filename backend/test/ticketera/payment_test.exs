defmodule Ticketera.PaymentTest do
  use ExUnit.Case, async: true

  alias Ticketera.Payment

  defp card(number), do: %{method: "card", card_number: number}

  test "las tarjetas 1, 2 y 3 se aprueban" do
    for number <- ["4000000000000001", "4000000000000002", "4000000000000003"] do
      assert {:ok, %{amount: 300}} = Payment.charge(card(number), 300)
    end
  end

  test "las tarjetas 4 y 5 se rechazan" do
    for number <- ["4000000000000004", "4000000000000005"] do
      assert Payment.charge(card(number), 300) == {:error, :payment_rejected}
    end
  end

  test "la tarjeta 6 hace fallar al procesador de pagos" do
    assert Payment.charge(card("4000000000000006"), 300) == {:error, :payment_error}
  end

  test "mercado pago se aprueba siempre" do
    assert {:ok, %{amount: 300}} = Payment.charge(%{method: "mp"}, 300)
  end

  test "las tarjetas de ayuda coinciden con la tabla" do
    assert {:ok, _receipt} = Payment.charge(card(Payment.approved_card()), 1)
    assert {:error, :payment_rejected} = Payment.charge(card(Payment.rejected_card()), 1)
    assert {:error, :payment_error} = Payment.charge(card(Payment.failing_card()), 1)
  end

  test "un número que no está en la lista es una tarjeta inválida" do
    assert Payment.charge(card("1234"), 300) == {:error, :invalid_card}
  end

  test "un medio de pago desconocido o incompleto es invalid_data" do
    assert Payment.charge(%{method: "cheque"}, 300) == {:error, :invalid_data}
    assert Payment.charge(%{method: "card"}, 300) == {:error, :invalid_data}
    assert Payment.charge(%{}, 300) == {:error, :invalid_data}
  end

  test "algo que no es un mapa es un bug y hace caer al proceso" do
    # El valor pasa por una función para que el compilador no vea el tipo.
    not_a_payment = Function.identity(nil)

    assert_raise FunctionClauseError, fn -> Payment.charge(not_a_payment, 300) end
  end

  test "un monto inválido es un bug y hace caer al proceso" do
    assert_raise FunctionClauseError, fn -> Payment.charge(card(Payment.approved_card()), -1) end
  end
end
