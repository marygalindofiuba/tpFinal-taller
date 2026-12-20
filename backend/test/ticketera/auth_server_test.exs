defmodule Ticketera.AuthServerTest do
  use ExUnit.Case, async: true

  alias Ticketera.{Auth, AuthServer, User}

  @email "ana@ejemplo.com"
  @password "clave-segura"

  # Cada test usa un proceso propio, así no comparten usuarios con el de la aplicación.
  setup do
    name = :"auth_server_#{System.unique_integer([:positive])}"
    start_supervised!({AuthServer, name: name})
    %{server: name}
  end

  defp register_ana(server) do
    {:ok, user} = AuthServer.register(server, "Ana", @email, @password, "buyer")
    user
  end

  describe "register" do
    test "guarda el usuario y lo devuelve", %{server: server} do
      assert {:ok, %User{email: @email, role: "buyer"} = user} =
               AuthServer.register(server, "Ana", @email, @password, "buyer")

      assert AuthServer.fetch_user_by_id(server, user.id) == {:ok, user}
    end

    test "rechaza un email ya registrado", %{server: server} do
      register_ana(server)

      assert AuthServer.register(server, "Otra", " ANA@ejemplo.com", "otra-clave-larga", "buyer") ==
               {:error, :email_taken}
    end

    test "devuelve los errores de validación sin guardar nada", %{server: server} do
      assert AuthServer.register(server, "Ana", @email, "corta", "buyer") ==
               {:error, :password_too_short}

      assert AuthServer.login(server, @email, "corta") == {:error, :invalid_credentials}
    end

    test "dos registros simultáneos con el mismo email: solo uno pasa", %{server: server} do
      resultados =
        1..10
        |> Enum.map(fn _ ->
          Task.async(fn -> AuthServer.register(server, "Ana", @email, @password, "buyer") end)
        end)
        |> Enum.map(&Task.await/1)

      assert Enum.count(resultados, &match?({:ok, _}, &1)) == 1
      assert Enum.count(resultados, &(&1 == {:error, :email_taken})) == 9
    end
  end

  describe "login" do
    test "devuelve el usuario y los dos tokens", %{server: server} do
      user = register_ana(server)

      assert {:ok, %{user: ^user, access_token: access, refresh_token: refresh}} =
               AuthServer.login(server, @email, @password)

      assert {:ok, %{"sub" => sub}} = Auth.verify_token(access)
      assert sub == user.id
      assert is_binary(refresh)
    end

    test "password incorrecto y email inexistente dan el mismo error", %{server: server} do
      register_ana(server)

      assert AuthServer.login(server, @email, "clave-incorrecta") ==
               {:error, :invalid_credentials}

      assert AuthServer.login(server, "nadie@ejemplo.com", @password) ==
               {:error, :invalid_credentials}
    end
  end

  describe "authenticate" do
    test "con un access token válido devuelve el usuario", %{server: server} do
      user = register_ana(server)
      {:ok, %{access_token: access}} = AuthServer.login(server, @email, @password)

      assert AuthServer.authenticate(server, access) == {:ok, user}
    end

    test "rechaza un token inválido", %{server: server} do
      assert AuthServer.authenticate(server, "cualquier-cosa") == {:error, :invalid_token}
    end

    test "rechaza un token bien firmado de un usuario que este proceso no conoce",
         %{server: server} do
      otro = :"auth_server_#{System.unique_integer([:positive])}"
      start_supervised!({AuthServer, name: otro}, id: otro)
      {:ok, _user} = AuthServer.register(otro, "Ana", @email, @password, "buyer")
      {:ok, %{access_token: access}} = AuthServer.login(otro, @email, @password)

      assert AuthServer.authenticate(server, access) == {:error, :invalid_token}
    end
  end

  describe "refresh y logout" do
    setup %{server: server} do
      register_ana(server)
      {:ok, %{refresh_token: refresh}} = AuthServer.login(server, @email, @password)
      %{refresh: refresh}
    end

    test "refresh rota el token: el viejo deja de servir", %{server: server, refresh: refresh} do
      assert {:ok, %{access_token: _access, refresh_token: nuevo}} =
               AuthServer.refresh(server, refresh)

      assert AuthServer.refresh(server, refresh) == {:error, :invalid_refresh_token}
      assert {:ok, _tokens} = AuthServer.refresh(server, nuevo)
    end

    test "logout revoca el refresh token y repetirlo no es un error",
         %{server: server, refresh: refresh} do
      assert AuthServer.logout(server, refresh) == :ok
      assert AuthServer.logout(server, refresh) == :ok
      assert AuthServer.refresh(server, refresh) == {:error, :invalid_refresh_token}
    end

    test "borra las sesiones vencidas cuando le toca limpiar", %{server: server} do
      ocho_dias = 8 * 24 * 60 * 60

      :sys.replace_state(server, fn state ->
        sessions = Map.new(state.sessions, fn {k, s} -> {k, %{s | exp: s.exp - ocho_dias}} end)
        %{state | sessions: sessions}
      end)

      send(server, :purge_expired)

      assert :sys.get_state(server).sessions == %{}
    end
  end

  test "la aplicación lo arranca supervisado" do
    assert is_pid(Process.whereis(AuthServer))
  end
end
