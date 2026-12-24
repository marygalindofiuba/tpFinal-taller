import Config

# En los tests, 0 le pide al sistema un puerto libre.
config :ticketera, port: if(config_env() == :test, do: 0, else: 4000)

if File.exists?(Path.join(__DIR__, "secrets.exs")) do
  import_config "secrets.exs"
else
  raise "Falta config/secrets.exs. Copiá config/secrets.example.exs y completá el jwt_secret."
end
