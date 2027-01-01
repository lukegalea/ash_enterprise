defmodule AshEnterprise.Promotion.DmnDecoder do
  @moduledoc """
  The promotion decoder for the agent gate's DMN decision table — the
  `AshPromotion.Kind` adapter over `ash_decisions` for the `agent.gate` slot
  (ADR 0102).

  ## Why the host ships one

  `AshPromotion.Kind.Rule` decodes an `AshRules` IR bundle from
  `locator.bundle_json`; a DMN document is not that bundle and `ash_decisions`
  has no lowering from DMN to `AshRules`. So this decoder drives the same
  engine the live gate runs (`AshAgentTools.Gate`): `prepare/2` compiles the
  document with `AshDecisions.Compiler.compile/1`, checks the bytes' SHA-256
  against the artifact's `content_hash`, and holds the compiled snapshot;
  `evaluate/3` evaluates the decision with `record: false` (a trial, never an
  `Evaluation` row) and answers the gate's verdict
  `%{"decision" => ..., "rule_id" => ...}`.

  ## Unknown is never coerced (I9)

  A `defer` verdict is the table saying no rule of this repository spoke. It
  is `:unknown`, never coerced to an answer, and the slot's residual route
  decides where an unknown goes (`agent.gate` routes it to attention). An
  evaluation the engine refuses for a missing declared input is `:unknown`
  too: the table could not read the call. Any other failure is
  `{:error, reason}`, which refuses the ask rather than guessing.

  ## The document

  `locator["xml"]` when present — a confirmed `GateProposal`'s exact bytes —
  else the repository file at `locator["path"]` under the project root (the
  gate file in force). The bytes' digest is `"sha256:" <> lower-hex`, the
  same spelling `GateProposal.content_hash` writes, and `prepared_hash` is
  that digest.

  ## Activation, references, release

  `activate/2` and `release/2` are no-ops: the slot's pointer is the
  activation, and a DMN table holds no held references beyond the slot's own
  in-flight counter (`references/2` is 0). What "no outcome of the old epoch
  is unreconciled" means for this slot is documented by
  `AshEnterprise.Promotion.AgentGate.unreconciled/1`: not determinable,
  `{:unknown, :outcome_epoch_not_recorded}`.
  """

  @behaviour AshPromotion.Kind

  # Sobelow reads the skip from the source AST; persisting keeps the compiler
  # honest. The one file read resolves a fixed repository path under the
  # project root (or reads the confirmed proposal's own bytes), never caller
  # input.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @decision "Gate"

  @impl true
  def kind, do: :rule

  @impl true
  def prepare(candidate, _ctx) do
    artifact = candidate.artifact || %{}
    locator = artifact["locator"] || %{}
    expected = artifact["content_hash"]

    with {:ok, xml} <- load_xml(locator),
         {:ok, graph} <- compile(xml) do
      hash = digest(xml)

      if hash == expected do
        definition = %{
          key: artifact["key"] || "agent_gate_rules",
          version: 1,
          xml: xml,
          graph: graph,
          content_hash: hash
        }

        {:ok, %{xml: xml, definition: definition, hash: hash}}
      else
        {:error, {:prepared_hash_mismatch, expected, hash}}
      end
    end
  end

  @impl true
  def evaluate(%{definition: definition}, packet, _ctx) do
    inputs = normalize_inputs(packet.payload || %{})

    case AshDecisions.Evaluator.evaluate(definition, inputs, decision: @decision, record: false) do
      {:ok, %{outputs: %{"decision" => "defer"}}} ->
        :unknown

      {:ok, %{outputs: %{"decision" => decision, "rule_id" => rule_id}}}
      when decision in ["allow", "ask", "deny"] ->
        {:ok, %{"decision" => decision, "rule_id" => rule_id}}

      {:ok, %{outputs: other}} ->
        {:error, {:unexpected_outputs, other}}

      {:error, {:missing_inputs, _key, _names}} ->
        :unknown

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e -> {:error, Exception.format(:error, e)}
  end

  @impl true
  def agree?(value, other, _ctx), do: value == other

  @impl true
  def activate(_prepared, _ctx), do: :ok

  @impl true
  def references(_prepared, _ctx), do: 0

  @impl true
  def release(_prepared, _ctx), do: :ok

  @impl true
  def live_shadow?, do: true

  @doc "What `prepare/2` actually loaded, as a digest (the XML's SHA-256)."
  @spec prepared_digest(term(), map()) :: String.t() | nil
  def prepared_digest(%{hash: hash}, _ctx), do: hash
  def prepared_digest(_, _ctx), do: nil

  @doc "The digest spelling the artifact's `content_hash` uses."
  @spec digest(String.t()) :: String.t()
  def digest(xml) when is_binary(xml) do
    "sha256:" <> Base.encode16(:crypto.hash(:sha256, xml), case: :lower)
  end

  # The artifact's exact bytes: the confirmed proposal's XML when the locator
  # carries it, else the repository file the locator names.
  defp load_xml(%{"xml" => xml}) when is_binary(xml), do: {:ok, xml}

  defp load_xml(%{"path" => path}) when is_binary(path) do
    root = File.cwd!()
    full = Path.expand(path, root)

    if String.starts_with?(full, root <> "/") do
      read_xml(full, path)
    else
      {:error, {:artifact_outside_root, path}}
    end
  end

  defp load_xml(_locator), do: {:error, {:artifact_missing_locator, "xml"}}

  @sobelow_skip ["Traversal.FileModule"]
  defp read_xml(full, path) do
    case File.read(full) do
      {:ok, xml} -> {:ok, xml}
      {:error, reason} -> {:error, {:artifact_unreadable, path, reason}}
    end
  end

  defp compile(xml) do
    case AshDecisions.Compiler.compile(xml) do
      {:ok, graph} -> {:ok, graph}
      {:error, errors} -> {:error, {:compile_failed, errors}}
    end
  end

  # The DMN's inputs are named strings (`tool`, `command`, `path`,
  # `repo_kind`); an atom value for `repo_kind` is written as its name.
  defp normalize_inputs(payload) do
    Map.new(payload, fn
      {key, value} when is_atom(value) and value not in [nil, true, false] ->
        {to_string(key), Atom.to_string(value)}

      {key, value} ->
        {to_string(key), value}
    end)
  end
end
