defmodule AshInduction.MixProject do
  @moduledoc """
  Deterministic symbolic induction for Ash applications: bounded search over a
  closed target IR that proposes candidate declarations from recorded evidence,
  ranked with an explicit out-of-model share.

  A sparse package of the ash_enterprise repository: it has no dependency on
  the ash_enterprise application and no runtime dependencies at all, so any
  application can take it as a `sparse: "ash_induction"` git dependency. Run
  its own suite from this directory.

  The kernel proposes; it never decides. Persisted proposals, approval and
  activation belong to the host (ADR 0079); probabilities are advisory until
  calibrated on a disjoint held-out split (ADR 0041).
  """

  use Mix.Project

  def project do
    [
      app: :ash_induction,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [extra_applications: [:logger]]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps, do: []
end
