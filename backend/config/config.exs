import Config

if File.exists?(Path.join(__DIR__, "secrets.exs")) do
  import_config "secrets.exs"
else
  raise "Falta config/secrets.exs. Copiá config/secrets.example.exs y completá el jwt_secret."
end
