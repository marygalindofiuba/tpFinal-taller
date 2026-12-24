defmodule Ticketera.MixProject do
  use Mix.Project

  def project do
    [
      app: :ticketera,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    [
      extra_applications: [:logger, :crypto],
      mod: {Ticketera.Application, []}
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:joken, "~> 2.6"},
      {:cowboy, "~> 2.12"},
      {:gun, "~> 2.1", only: :test}
    ]
  end
end
