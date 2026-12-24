defmodule Ticketera.Protocol do
  @moduledoc """
  Traduce entre el texto que viaja por el WebSocket y los mensajes del servidor.
  El formato está en docs/protocolo.md. Es puro: no conoce la conexión.
  """

  @doc "Lee un pedido. Si falla, devuelve el `ref` (o `nil`) para poder responder."
  def decode(text) when is_binary(text) do
    case JSON.decode(text) do
      {:ok, message} -> parse_request(message)
      {:error, _reason} -> {:error, nil, :invalid_json}
    end
  end

  def ok(ref, data \\ %{}), do: encode(%{type: "reply", ref: ref, ok: true, data: data})

  def error(ref, reason) when is_atom(reason),
    do: encode(%{type: "reply", ref: ref, ok: false, error: reason})

  def notification(type, data), do: encode(%{type: type, data: data})

  defp parse_request(%{"type" => type, "ref" => ref} = message)
       when is_binary(type) and is_binary(ref) do
    case Map.get(message, "data", %{}) do
      data when is_map(data) -> {:ok, %{type: type, ref: ref, data: data}}
      _other -> {:error, ref, :invalid_data}
    end
  end

  defp parse_request(%{"ref" => ref}) when is_binary(ref), do: {:error, ref, :invalid_data}
  defp parse_request(_message), do: {:error, nil, :invalid_data}

  defp encode(message), do: JSON.encode!(message)
end
