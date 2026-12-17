defmodule Ticketera.User do
  @derive {Inspect, except: [:password_hash, :salt]}
  @enforce_keys [:id, :email, :password_hash, :salt]
  defstruct [:id, :email, :password_hash, :salt]
end
