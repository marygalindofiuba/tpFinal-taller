defmodule Ticketera.AuthTest do
  use ExUnit.Case, async: true

  alias Ticketera.Auth
  alias Ticketera.User

  @email "ana@ejemplo.com"
  @password "clave-segura"

  defp with_user do
    {:ok, users, user} = Auth.register(%{}, @email, @password)
    {users, user}
  end

  describe "register" do
    test "registra un usuario sin guardar el password en claro" do
      {:ok, users, user} = Auth.register(%{}, @email, @password)

      assert %User{email: @email} = user
      assert users == %{@email => user}
      assert is_binary(user.id)
      assert byte_size(user.salt) == 16
      assert byte_size(user.password_hash) == 32
      refute user.password_hash == @password
    end

    test "rechaza un email sin @" do
      assert Auth.register(%{}, "ana.ejemplo.com", @password) == {:error, :invalid_email}
    end

    test "rechaza un password de menos de 8 caracteres" do
      assert Auth.register(%{}, @email, "1234567") == {:error, :password_too_short}
    end

    test "rechaza un email ya registrado" do
      {users, _user} = with_user()

      assert Auth.register(users, @email, "otra-clave-larga") == {:error, :email_taken}
    end

    test "normaliza el email: mayúsculas y espacios cuentan como el mismo usuario" do
      {:ok, users, user} = Auth.register(%{}, "  Ana@Ejemplo.COM ", @password)

      assert user.email == @email
      assert Map.has_key?(users, @email)
      assert Auth.register(users, "ANA@ejemplo.com", "otra-clave-larga") == {:error, :email_taken}
    end
  end

  describe "login" do
    test "con credenciales correctas devuelve access token y refresh token" do
      {users, user} = with_user()

      assert {:ok, sessions, %{access_token: access, refresh_token: refresh}} =
               Auth.login(users, %{}, @email, @password)

      assert {:ok, %{"sub" => sub}} = Auth.verify_token(access)
      assert sub == user.id
      assert is_binary(refresh)
      assert map_size(sessions) == 1
    end

    test "no guarda el refresh token en claro" do
      {users, _user} = with_user()
      {:ok, sessions, %{refresh_token: refresh}} = Auth.login(users, %{}, @email, @password)

      refute Map.has_key?(sessions, refresh)
    end

    test "con password incorrecto falla" do
      {users, _user} = with_user()

      assert Auth.login(users, %{}, @email, "clave-incorrecta") == {:error, :invalid_credentials}
    end

    test "con email inexistente da el mismo error que con password incorrecto" do
      {users, _user} = with_user()

      assert Auth.login(users, %{}, "nadie@ejemplo.com", @password) ==
               {:error, :invalid_credentials}
    end

    test "acepta el email con otras mayúsculas o espacios" do
      {users, _user} = with_user()

      assert {:ok, _sessions, _tokens} = Auth.login(users, %{}, " ANA@ejemplo.com ", @password)
    end

    test "cada login abre una sesión aparte" do
      {users, _user} = with_user()
      {:ok, sessions, _} = Auth.login(users, %{}, @email, @password)
      {:ok, sessions, _} = Auth.login(users, sessions, @email, @password)

      assert map_size(sessions) == 2
    end
  end

  describe "verify_token" do
    setup do
      {users, user} = with_user()
      {:ok, _sessions, %{access_token: token}} = Auth.login(users, %{}, @email, @password)
      %{token: token, user: user}
    end

    test "acepta un token válido y devuelve sus claims", %{token: token, user: user} do
      assert {:ok, claims} = Auth.verify_token(token)
      assert claims["sub"] == user.id
      assert claims["exp"] > System.system_time(:second)
    end

    test "rechaza un token adulterado", %{token: token} do
      [header, _payload, signature] = String.split(token, ".")

      fake_payload =
        %{"sub" => "otro-usuario", "exp" => System.system_time(:second) + 3600}
        |> JSON.encode!()
        |> Base.url_encode64(padding: false)

      tampered = Enum.join([header, fake_payload, signature], ".")

      assert Auth.verify_token(tampered) == {:error, :invalid_token}
      assert Auth.verify_token("cualquier-cosa") == {:error, :invalid_token}
    end

    test "el access token vence a los 15 minutos", %{token: token} do
      ahora = System.system_time(:second)

      assert {:ok, _claims} = Auth.verify_token(token, ahora + 14 * 60)
      assert Auth.verify_token(token, ahora + 15 * 60 + 1) == {:error, :expired_token}
    end
  end

  describe "refresh" do
    setup do
      {users, user} = with_user()
      {:ok, sessions, %{refresh_token: refresh}} = Auth.login(users, %{}, @email, @password)
      %{sessions: sessions, refresh: refresh, user: user}
    end

    test "con un refresh token válido devuelve un access token nuevo del mismo usuario",
         %{sessions: sessions, refresh: refresh, user: user} do
      assert {:ok, _sessions, %{access_token: access, refresh_token: nuevo}} =
               Auth.refresh(sessions, refresh)

      assert {:ok, %{"sub" => sub}} = Auth.verify_token(access)
      assert sub == user.id
      assert nuevo != refresh
    end

    test "rota el token: el viejo deja de servir y el nuevo sí sirve",
         %{sessions: sessions, refresh: refresh} do
      {:ok, sessions, %{refresh_token: nuevo}} = Auth.refresh(sessions, refresh)

      assert Auth.refresh(sessions, refresh) == {:error, :invalid_refresh_token}
      assert {:ok, _sessions, _tokens} = Auth.refresh(sessions, nuevo)
      assert map_size(sessions) == 1
    end

    test "rechaza un refresh token inventado", %{sessions: sessions} do
      assert Auth.refresh(sessions, "cualquier-cosa") == {:error, :invalid_refresh_token}
    end

    test "rechaza un refresh token vencido a los 7 días", %{sessions: sessions, refresh: refresh} do
      siete_dias_y_un_segundo = System.system_time(:second) + 7 * 24 * 60 * 60 + 1

      assert Auth.refresh(sessions, refresh, siete_dias_y_un_segundo) ==
               {:error, :expired_refresh_token}
    end
  end

  describe "logout" do
    setup do
      {users, _user} = with_user()
      {:ok, sessions, %{refresh_token: refresh}} = Auth.login(users, %{}, @email, @password)
      %{sessions: sessions, refresh: refresh}
    end

    test "revoca el refresh token", %{sessions: sessions, refresh: refresh} do
      assert {:ok, sessions} = Auth.logout(sessions, refresh)

      assert sessions == %{}
      assert Auth.refresh(sessions, refresh) == {:error, :invalid_refresh_token}
    end

    test "cerrar sesión dos veces no es un error", %{sessions: sessions, refresh: refresh} do
      {:ok, sessions} = Auth.logout(sessions, refresh)

      assert Auth.logout(sessions, refresh) == {:ok, sessions}
    end
  end
end
