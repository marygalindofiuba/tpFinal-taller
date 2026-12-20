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

  El proceso que guarda los dos mapas es `Ticketera.AuthServer`.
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

  Es `new_user/4` seguido de `put_user/2`.
  """
  def register(users, name, email, password, role) when is_map(users) do
    with {:ok, user} <- new_user(name, email, password, role),
         {:ok, users} <- put_user(users, user) do
      {:ok, users, user}
    end
  end

  @doc """
  Valida los datos y arma el usuario con el password hasheado, sin mirar si el
  email ya está registrado. Separado de `put_user/2` para que el hash, que es
  lento, se pueda calcular fuera del proceso que guarda los usuarios.
  """
  def new_user(name, email, password, role)
      when is_binary(name) and is_binary(email) and is_binary(password) and is_binary(role) do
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

      true ->
        salt = :crypto.strong_rand_bytes(@salt_length)

        {:ok,
         %User{
           id: generate_id(),
           name: name,
           email: email,
           role: role,
           password_hash: hash(password, salt),
           salt: salt
         }}
    end
  end

  @doc """
  Agrega un usuario armado con `new_user/4`. Falla si su email ya está.
  """
  def put_user(users, %User{email: email} = user) when is_map(users) do
    if Map.has_key?(users, email) do
      {:error, :email_taken}
    else
      {:ok, Map.put(users, email, user)}
    end
  end

  @doc """
  Busca un usuario por email, normalizándolo igual que al registrarse.
  """
  def fetch_user(users, email) when is_map(users) and is_binary(email) do
    Map.fetch(users, normalize_email(email))
  end

  @doc """
  Verifica las credenciales y abre una sesión: devuelve las sesiones
  actualizadas y `%{access_token: ..., refresh_token: ...}`. Email inexistente
  y password incorrecto dan el mismo error, para no revelar qué emails están
  registrados.

  Es `fetch_user/2`, `check_password/2` y `open_session/3` seguidos.
  """
  def login(users, sessions, email, password)
      when is_map(users) and is_map(sessions) and is_binary(email) and is_binary(password) do
    user =
      case fetch_user(users, email) do
        {:ok, user} -> user
        :error -> nil
      end

    with :ok <- check_password(user, password) do
      {sessions, tokens} = open_session(sessions, user)
      {:ok, sessions, tokens}
    end
  end

  @doc """
  Compara el password con el del usuario. Con `nil` (email inexistente) falla
  igual que con un password incorrecto.
  """
  def check_password(%User{} = user, password) when is_binary(password) do
    if :crypto.hash_equals(hash(password, user.salt), user.password_hash) do
      :ok
    else
      {:error, :invalid_credentials}
    end
  end

  def check_password(nil, password) when is_binary(password) do
    # Se hashea igual para que el tiempo de respuesta no delate si el email existe.
    hash(password, :binary.copy(<<0>>, @salt_length))
    {:error, :invalid_credentials}
  end

  @doc """
  Abre una sesión para un usuario ya verificado: devuelve las sesiones
  actualizadas y `%{access_token: ..., refresh_token: ...}`.
  """
  def open_session(sessions, %User{id: user_id, role: role}, now \\ System.system_time(:second))
      when is_map(sessions) and is_integer(now) do
    {sessions, refresh_token} = new_session(sessions, user_id, role, now)

    {sessions,
     %{access_token: generate_access_token(user_id, role, now), refresh_token: refresh_token}}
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

  @doc """
  Borra las sesiones cuyo refresh token ya venció. Ya no sirven para nada y,
  si no se borran, se acumulan.
  """
  def purge_expired(sessions, now \\ System.system_time(:second))
      when is_map(sessions) and is_integer(now) do
    Map.reject(sessions, fn {_key, %{exp: exp}} -> exp <= now end)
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
