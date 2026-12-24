defmodule Ticketera.ProtocolTest do
  use ExUnit.Case, async: true
  alias Ticketera.Protocol

  test "lee un pedido completo" do
    assert {:ok, %{type: "reserve", ref: "7", data: %{"quantity" => 2}}} =
             Protocol.decode(~s({"type":"reserve","ref":"7","data":{"quantity":2}}))
  end

  test "sin data usa un mapa vacío" do
    assert {:ok, %{data: %{}}} = Protocol.decode(~s({"type":"list_events","ref":"1"}))
  end

  test "rechaza lo que no cumple el formato y conserva el ref si puede" do
    assert {:error, nil, :invalid_json} = Protocol.decode("{hola")
    assert {:error, nil, :invalid_data} = Protocol.decode("[]")
    assert {:error, nil, :invalid_data} = Protocol.decode(~s({"type":"x","ref":7}))
    assert {:error, "1", :invalid_data} = Protocol.decode(~s({"ref":"1"}))
    assert {:error, "1", :invalid_data} = Protocol.decode(~s({"type":"x","ref":"1","data":[]}))
  end

  test "arma respuestas y notificaciones" do
    assert JSON.decode!(Protocol.ok("1")) ==
             %{"type" => "reply", "ref" => "1", "ok" => true, "data" => %{}}

    assert JSON.decode!(Protocol.error(nil, :invalid_json)) ==
             %{"type" => "reply", "ref" => nil, "ok" => false, "error" => "invalid_json"}

    assert JSON.decode!(Protocol.notification("position", %{position: 3})) ==
             %{"type" => "position", "data" => %{"position" => 3}}
  end
end
