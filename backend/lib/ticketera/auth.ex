defmodule Ticketera.Auth do
  @moduledoc """
  Registro, login, refresh y logout. Módulo puro: el estado son dos mapas
  que entran y salen de cada función:

    * `users`: `%{email => %Ticketera.User{}}`
    * `sessions`: `%{hash_del_refresh_token => %{user_id: id, role: rol, exp: segundos_unix}}`

  Los passwords se guardan hasheados con PBKDF2-SHA256 y salt aleatorio.
  El login devuelve dos tokens:

    * access token: JWT HS256 de 15 minutos, firmado con el secret de
      `config :ticketera, jwt_secret: ...`. Lleva el id del usuario (`sub`) y
      su rol (`role`). Es el que se manda en cada pedido.
    * refresh token: valor aleatorio de 7 días que solo sirve para pedir un
      access token nuevo con `refresh/3`. Cada uso lo rota (el viejo deja de
      servir) y `logout/2` lo revoca.
  """

  alias Ticketera.User

  @min_password_length 8
  @iterations 100_000
  @hash_length 32
  @salt_length 16
  @access_token_ttl 15 * 60
  @refresh_token_ttl 7 * 24 * 60 * 60
  @refresh_token_bytes 32
  @roles ["buyer", "organizer"]

  @doc """
  Registra un usuario nuevo. El nombre no puede estar vacío, el email tiene que
  tener "@", el password al menos 8 caracteres y el rol tiene que ser "buyer" u
  "organizer". El nombre se guarda sin espacios a los costados y el email se
  normaliza (sin espacios y en minúsculas).
  """
  def register(users, name, email, password, role)
      when is_map(users) and is_binary(name) and is_binary(email) and is_binary(password) and
             is_binary(role) do
    name = String.trim(name)
    email = normalize_email(email)

    cond do
      name == "" ->
        {:error, :invalid_name}

      not String.contains?(email, "@") ->
        {:error, :invalid_email}

      String.length(password) < @min_password_length ->
        {:error, :password_too_short}

      role not in @roles ->
        {:error, :invalid_role}

      Map.has_key?(users, email) ->
        {:error, :email_taken}

      true ->
        salt = :crypto.strong_rand_bytes(@salt_length)

        user = %User{
          id: generate_id(),
          name: name,
          email: email,
          role: role,
          password_hash: hash(password, salt),
          salt: salt
        }

        {:ok, Map.put(users, email, user), user}
    end
  end

  @doc """
  Verifica las credenciales y abre una sesión: devuelve las sesiones
  actualizadas y `%{access_token: ..., refresh_token: ...}`. Email inexistente
  y password incorrecto dan el mismo error, para no revelar qué emails están
  registrados.
  """
  def login(users, sessions, email, password)
      when is_map(users) and is_map(sessions) and is_binary(email) and is_binary(password) do
    case Map.fetch(users, normalize_email(email)) do
      {:ok, user} ->
        if :crypto.hash_equals(hash(password, user.salt), user.password_hash) do
          now = System.system_time(:second)
          {sessions, refresh_token} = new_session(sessions, user.id, user.role, now)

          {:ok, sessions,
           %{
             access_token: generate_access_token(user.id, user.role, now),
             refresh_token: refresh_token
           }}
        else
          {:error, :invalid_credentials}
        end

      :error ->
        # Se hashea igual para que el tiempo de respuesta no delate si el email existe.
        hash(password, :binary.copy(<<0>>, @salt_length))
        {:error, :invalid_credentials}
    end
  end

  @doc """
  Verifica la firma y el vencimiento de un token. Un token sin `sub`, `role` o
  `exp` no es válido. `now` (segundos Unix) se puede pasar para testear el
  vencimiento.
  """
  def verify_token(token, now \\ System.system_time(:second))

  def verify_token(token, now) when is_binary(token) and is_integer(now) do
    case Joken.verify(token, signer()) do
      {:ok, %{"sub" => _, "role" => _, "exp" => exp} = claims} when is_integer(exp) ->
        if exp > now, do: {:ok, claims}, else: {:error, :expired_token}

      _ ->
        {:error, :invalid_token}
    end
  end

  @doc """
  Cambia un refresh token válido por un par nuevo (access + refresh). El refresh
  token usado se borra, así que no se puede usar dos veces (rotación).
  `now` (segundos Unix) se puede pasar para testear el vencimiento.
  """
  def refresh(sessions, refresh_token, now \\ System.system_time(:second))

  def refresh(sessions, refresh_token, now)
      when is_map(sessions) and is_binary(refresh_token) and is_integer(now) do
    key = hash_refresh_token(refresh_token)

    case Map.fetch(sessions, key) do
      {:ok, %{user_id: user_id, role: role, exp: exp}} when exp > now ->
        {sessions, new_refresh_token} =
          sessions |> Map.delete(key) |> new_session(user_id, role, now)

        {:ok, sessions,
         %{
           access_token: generate_access_token(user_id, role, now),
           refresh_token: new_refresh_token
         }}

      {:ok, _vencida} ->
        {:error, :expired_refresh_token}

      :error ->
        {:error, :invalid_refresh_token}
    end
  end

  @doc """
  Cierra la sesión: el refresh token deja de servir. Si el token no existe no
  pasa nada (cerrar dos veces no es un error). El access token que ya se
  entregó sigue valiendo hasta que vence, como máximo 15 minutos.
  """
  def logout(sessions, refresh_token) when is_map(sessions) and is_binary(refresh_token) do
    {:ok, Map.delete(sessions, hash_refresh_token(refresh_token))}
  end

  # La sesión guarda el rol porque refresh/3 no tiene al usuario y lo necesita
  # para el access token nuevo.
  defp new_session(sessions, user_id, role, now) do
    refresh_token =
      Base.url_encode64(:crypto.strong_rand_bytes(@refresh_token_bytes), padding: false)

    session = %{user_id: user_id, role: role, exp: now + @refresh_token_ttl}
    {Map.put(sessions, hash_refresh_token(refresh_token), session), refresh_token}
  end

  # Se guarda el hash y no el token: si alguien lee el estado, no puede usar los tokens.
  defp hash_refresh_token(refresh_token), do: :crypto.hash(:sha256, refresh_token)

  defp generate_access_token(user_id, role, now) do
    claims = %{
      "sub" => user_id,
      "role" => role,
      "exp" => now + @access_token_ttl
    }

    {:ok, token, _claims} = Joken.encode_and_sign(claims, signer())
    token
  end

  defp hash(password, salt) do
    :crypto.pbkdf2_hmac(:sha256, password, salt, @iterations, @hash_length)
  end

  # "  Ana@Ejemplo.com " y "ana@ejemplo.com" son el mismo usuario.
  defp normalize_email(email), do: email |> String.trim() |> String.downcase()

  defp generate_id, do: Base.url_encode64(:crypto.strong_rand_bytes(16), padding: false)

  defp signer, do: Joken.Signer.create("HS256", Application.fetch_env!(:ticketera, :jwt_secret))
end
