defmodule Ticketera.User do
  @derive {Inspect, except: [:password_hash, :salt]}
  @enforce_keys [:id, :name, :email, :role, :password_hash, :salt]
  defstruct [:id, :name, :email, :role, :password_hash, :salt]
end
