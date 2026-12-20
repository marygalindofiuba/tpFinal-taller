defmodule Ticketera.AuthServer do
  @moduledoc """
  Proceso que guarda los usuarios y las sesiones (refresh tokens). La lógica
  está en `Ticketera.Auth`; este módulo solo guarda el estado y serializa los
  cambios, así dos registros con el mismo email no pueden pasar los dos.

  El proceso no hace trabajo lento. Hashear un password con PBKDF2 tarda, y si
  se hiciera adentro, todos los logins y registros harían fila. Por eso:

    * `register/5` arma el usuario (y su hash) en el proceso que llama, y al
      proceso solo le pide guardarlo.
    * `login/3` le pide el usuario al proceso, verifica el password afuera y
      vuelve solo para abrir la sesión.
    * `authenticate/2` verifica el access token afuera (es una firma, no hace
      falta el estado) y le pide al proceso solo los datos del usuario.

  Una vez por hora borra las sesiones vencidas.

  El estado vive en memoria: si el proceso se reinicia, se pierden usuarios y
  sesiones hasta que haya persistencia.
  """

  use GenServer

  alias Ticketera.{Auth, User}

  @purge_interval_ms 60 * 60 * 1000

  # API

  @doc """
  Arranca el proceso. Por defecto se registra como `Ticketera.AuthServer`;
  los tests pasan otro `:name` para tener uno propio.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc "Ver `Ticketera.Auth.register/5`. Devuelve `{:ok, user}`."
  def register(server \\ __MODULE__, name, email, password, role) do
    with {:ok, user} <- Auth.new_user(name, email, password, role) do
      GenServer.call(server, {:put_user, user})
    end
  end

  @doc """
  Ver `Ticketera.Auth.login/4`. Devuelve
  `{:ok, %{user: user, access_token: ..., refresh_token: ...}}`.
  """
  def login(server \\ __MODULE__, email, password)
      when is_binary(email) and is_binary(password) do
    user =
      case GenServer.call(server, {:fetch_user, email}) do
        {:ok, user} -> user
        :error -> nil
      end

    with :ok <- Auth.check_password(user, password) do
      tokens = GenServer.call(server, {:open_session, user})
      {:ok, Map.put(tokens, :user, user)}
    end
  end

  @doc """
  Verifica un access token y devuelve `{:ok, user}`. Si el token es válido pero
  el usuario no existe (por ejemplo, después de un reinicio sin persistencia),
  da `{:error, :invalid_token}`.
  """
  def authenticate(server \\ __MODULE__, access_token) when is_binary(access_token) do
    with {:ok, %{"sub" => user_id}} <- Auth.verify_token(access_token) do
      case fetch_user_by_id(server, user_id) do
        {:ok, user} -> {:ok, user}
        :error -> {:error, :invalid_token}
      end
    end
  end

  @doc "Busca un usuario por id. Devuelve `{:ok, user}` o `:error`."
  def fetch_user_by_id(server \\ __MODULE__, user_id) when is_binary(user_id) do
    GenServer.call(server, {:fetch_user_by_id, user_id})
  end

  @doc "Ver `Ticketera.Auth.refresh/3`."
  def refresh(server \\ __MODULE__, refresh_token) when is_binary(refresh_token) do
    GenServer.call(server, {:refresh, refresh_token})
  end

  @doc "Ver `Ticketera.Auth.logout/2`. Siempre devuelve `:ok`."
  def logout(server \\ __MODULE__, refresh_token) when is_binary(refresh_token) do
    GenServer.call(server, {:logout, refresh_token})
  end

  # Callbacks

  @impl true
  def init(_opts) do
    schedule_purge()
    # `ids` es un índice id => email, para `authenticate/2` sin recorrer todos los usuarios.
    {:ok, %{users: %{}, ids: %{}, sessions: %{}}}
  end

  @impl true
  def handle_call({:put_user, %User{} = user}, _from, state) do
    case Auth.put_user(state.users, user) do
      {:ok, users} ->
        state = %{state | users: users, ids: Map.put(state.ids, user.id, user.email)}
        {:reply, {:ok, user}, state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:fetch_user, email}, _from, state) do
    {:reply, Auth.fetch_user(state.users, email), state}
  end

  def handle_call({:fetch_user_by_id, user_id}, _from, state) do
    reply =
      case Map.fetch(state.ids, user_id) do
        {:ok, email} -> Map.fetch(state.users, email)
        :error -> :error
      end

    {:reply, reply, state}
  end

  def handle_call({:open_session, %User{} = user}, _from, state) do
    {sessions, tokens} = Auth.open_session(state.sessions, user)
    {:reply, tokens, %{state | sessions: sessions}}
  end

  def handle_call({:refresh, refresh_token}, _from, state) do
    case Auth.refresh(state.sessions, refresh_token) do
      {:ok, sessions, tokens} -> {:reply, {:ok, tokens}, %{state | sessions: sessions}}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:logout, refresh_token}, _from, state) do
    {:ok, sessions} = Auth.logout(state.sessions, refresh_token)
    {:reply, :ok, %{state | sessions: sessions}}
  end

  @impl true
  def handle_info(:purge_expired, state) do
    schedule_purge()
    {:noreply, %{state | sessions: Auth.purge_expired(state.sessions)}}
  end

  defp schedule_purge, do: Process.send_after(self(), :purge_expired, @purge_interval_ms)
end
