defmodule AshEnterprise.Promotion.AgentGate do
  @moduledoc """
  The host's first real promotion slot, `agent.gate` (ADR 0102): the
  pre-flight gate's DMN decision table, `priv/decisions/agent_gate_rules.dmn`,
  served through the `agent.gate` slot, with the gate's recorded calls
  (`AshEnterprise.SystemOne.GateCallOutcome`) as the seam journal.

  ## The slot at open

  `ensure!/0` is the idempotent admission (run by `mix ash_enterprise.seed`,
  and lazily by the confirm and outcome hooks so a deployment that has not
  re-run the seed still has its slot when the first event lands). It opens
  the slot with:

    * **current candidate** — the gate file in force: artifact
      `%{"type" => "decision", "key" => "agent_gate_rules", "version" =>
      "sha256:<file>", "content_hash" => "sha256:<file>", "locator" =>
      %{"path" => "priv/decisions/agent_gate_rules.dmn", "repo" =>
      "ash_enterprise", "xml" => "<the file's exact text>"}}`, decoder
      `AshEnterprise.Promotion.DmnDecoder` with
      `decoder_opts: %{"library" => "ash_decisions", "compare" =>
      "matched_rules"}`, `claim: :equivalent`, seeded `:active` at sequence 1
      and epoch 0. The package has no action that opens a slot already
      serving a candidate (its first cutover promotes a shadow over recorded
      history), so the in-force candidate is seated with `Ash.Seed.update!/2`
      after the real `Slot.open` and `Candidate.propose` actions; the
      candidate's `proposal` map names the in-force file itself.
    * **residual route** — `%{"kind" => "attention", "target" => "gate
      review"}`: a deferred/unknown answer becomes an Attention entry
      (`AshEnterprise.Promotion.AttentionEntry`), never coerced (I9).
    * **journal** — record every ask (`record: true`, `sample: 1.0`,
      `max_rows: 5000`, the package default).

  ## A slot seated before the text was kept

  Until 2027-01-01 the seated candidate named the file and not its text. `ensure!/0`
  repairs such a slot: when the file still has the digest the candidate recorded, its text
  is put on the candidate (`Candidate`'s `:keep_document`, audited). When the file has
  changed since, the text the candidate stands for is not here any more. `ensure!/0` leaves
  the row as it is and the journal goes on, and every act that prepares the candidate (a
  rollback to it and its purge, without which no later promotion is allowed) is refused
  with `{:document_not_kept, path, recorded, found}` until someone runs `:keep_document`
  with the file's text at the recorded digest, which git history has.

  ## The seam

  `record_outcome/1` copies each `GateCallOutcome` into a `SeamRow` of this
  slot (an after-action hook on its `:record` create — not an AshOban
  trigger: in this host an AshOban trigger is a cron-driven sweep over rows,
  and the copy belongs in the outcome's own transaction; the test suite's
  SQL sandbox never runs Oban jobs). The request is the outcome's four gate
  inputs (`tool`, `command`, `path`, `repo_kind` as the DMN declares them),
  the result is its verdict: `answered` with `%{"decision", "rule_id"}`, or
  `unknown` for a `:defer`/unconsulted call.

  The row is written in the outcome's transaction behind a savepoint
  (`AshEnterprise.Repo.Savepoint`): a row that fails, for whatever reason, is undone and
  logged, and the outcome stands. Its position comes from the stored rows
  (`AshEnterprise.Promotion.Changes.NumberSeamRow`), so a restart repeats none.

  ## Propose, promote, rollback, purge

    * **Propose** — confirming a `GateProposal` calls `propose_candidate/3`,
      filing its exact XML as a `:rule` candidate on this slot with the
      `GateProposal` as its proposal ref (and its `content_hash` as the
      digest). Idempotent per proposal.
  The next three are the platform operator's alone, whatever a tenant's roles grant
  (`AshEnterprise.Security.Checks.SlotOperator`): the slot serves the whole host.

    * **Promote** — the person's `Slot.promote` (ACP `promote agent.gate
      <sequence>`, confirm-gated). Activation for this slot stays the file's
      own landing PR: `raise_landing/3` writes an Attention entry naming the
      confirmed table's digest and `priv/decisions/agent_gate_rules.dmn` for
      the PR to cut. The file is never edited here.
    * **Rollback** — the symmetric swap; an Attention entry names the
      previous table's digest and file to reopen by PR.
    * **Purge** — `Slot.purge_now` (with the machinery's in-flight check). Nothing else
      deletes the previous table: the scheduled purge sweep is refused
      (`AshEnterprise.Promotion.Validations.PurgeIsAskedFor`), so the table stays, and a
      rollback stays possible, until the operator purges it.
      The package's `ZeroInFlight` validation asks the decoder for references
      (`DmnDecoder.references/2` is 0) and the slot's own ETS counter. What
      "no outcome of the old epoch is unreconciled" means for this slot is
      `unreconciled/1`: `GateCallOutcome` carries no promotion epoch or
      candidate id, so the answer is `{:unknown,
      :outcome_epoch_not_recorded}` — the person purges after the landing PR
      has merged and the daemon has loaded the file at boot.
  """

  require Ash.Query
  require Logger

  alias AshEnterprise.Promotion.{AttentionEntry, Candidate, DmnDecoder, SeamRow, Slot}
  alias AshEnterprise.Repo.Savepoint
  alias AshEnterprise.SystemOne.{GateCallOutcome, GateProposal}

  @slot_key "agent.gate"
  @gate_key "agent_gate_rules"
  @gate_path "priv/decisions/agent_gate_rules.dmn"
  @decoder AshEnterprise.Promotion.DmnDecoder
  @decoder_opts %{"library" => "ash_decisions", "compare" => "matched_rules"}

  @contract %{
    "input" => %{
      "tool" => "string",
      "command" => "string",
      "path" => "string",
      "repo_kind" => "string"
    },
    "output" => "decision",
    "question" => nil
  }
  @residual_route %{"kind" => "attention", "target" => "gate review"}
  @journal %{"record" => true, "sample" => 1.0, "max_rows" => 5000}
  @acceptance %{"diverge_max" => 0, "min_cases" => 1}

  # Sobelow reads the skip from the source AST; persisting keeps the compiler
  # honest. `in_force_artifact/0` reads the host's own fixed gate file (and a
  # release's priv copy when the cwd is not the source tree), never caller
  # input.
  Module.register_attribute(__MODULE__, :sobelow_skip, persist: true)

  @doc "The slot's key."
  @spec slot_key() :: String.t()
  def slot_key, do: @slot_key

  @doc "The DMN file the slot serves and the landing PR edits."
  @spec gate_path() :: String.t()
  def gate_path, do: @gate_path

  @doc "The decoder options recorded on the slot's candidates."
  @spec decoder_opts() :: map()
  def decoder_opts, do: @decoder_opts

  @doc """
  The idempotent admission: the `agent.gate` slot with its in-force candidate seated, and
  the exact text of every candidate it may still run kept on its row where that is possible.
  """
  @spec ensure!() :: Slot.t()
  def ensure! do
    case get_slot() do
      %Slot{current_candidate_id: id} = slot when not is_nil(id) ->
        keep_documents(slot)
        slot

      _not_serving ->
        admit!()
    end
  end

  # Two first callers may both find no slot. The second waits for the first to commit, is
  # refused by the slot's key, and then finds the slot the first one seated.
  defp admit! do
    case Savepoint.run(fn -> seat_current!(get_slot() || open_slot!()) end) do
      {:ok, slot} -> slot
      {:error, reason} -> seated_meanwhile!(get_slot(), reason)
    end
  end

  defp seated_meanwhile!(%Slot{current_candidate_id: id} = slot, _reason) when not is_nil(id),
    do: slot

  defp seated_meanwhile!(_slot, reason),
    do: raise("the #{@slot_key} slot could not be opened: #{describe(reason)}")

  # The current and the retired candidate are the ones an act prepares. A failure here is not
  # the caller's: the candidate is as it was, and the act that needs it says what is missing.
  defp keep_documents(slot) do
    ids = Enum.reject([slot.current_candidate_id, slot.retired_candidate_id], &is_nil/1)

    Candidate
    |> Ash.Query.filter(id in ^ids and decoder == ^@decoder)
    |> Ash.Query.filter(is_nil(get_path(artifact, ["locator", "xml"])))
    |> Ash.read!(authorize?: false)
    |> Enum.each(&keep_document/1)
  end

  defp keep_document(candidate) do
    xml = read_gate_file!()

    if DmnDecoder.digest(xml) == candidate.artifact["content_hash"] do
      kept =
        Savepoint.run(fn ->
          Ash.update!(candidate, %{xml: xml}, action: :keep_document, authorize?: false)
        end)

      with {:error, reason} <- kept do
        Logger.warning("agent.gate document not kept: #{describe(reason)}")
      end
    end
  end

  @doc "The `agent.gate` slot, or nil when it has not been admitted yet."
  @spec get_slot() :: Slot.t() | nil
  def get_slot do
    Slot
    |> Ash.Query.filter(key == ^@slot_key)
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, nil} -> nil
      {:ok, slot} -> slot
      {:error, error} -> raise error
    end
  end

  @doc """
  The gate file in force, as the artifact the slot's current candidate names:
  type `decision`, key `agent_gate_rules`, version and content hash both the
  file's `sha256:` digest, and a locator naming the repository path and carrying the
  file's exact text, which the candidate still needs once the file has changed.
  """
  @spec in_force_artifact() :: map()
  def in_force_artifact do
    xml = read_gate_file!()
    hash = DmnDecoder.digest(xml)

    %{
      "type" => "decision",
      "key" => @gate_key,
      "version" => hash,
      "content_hash" => hash,
      "locator" => %{"path" => @gate_path, "repo" => "ash_enterprise", "xml" => xml}
    }
  end

  @doc "The `sha256:` digest of the gate file in force."
  @spec in_force_hash() :: String.t()
  def in_force_hash, do: DmnDecoder.digest(read_gate_file!())

  @sobelow_skip ["Traversal.FileModule"]
  defp read_gate_file! do
    candidates = [
      Path.join(File.cwd!(), @gate_path),
      Application.app_dir(:ash_enterprise, @gate_path)
    ]

    Enum.find_value(candidates, fn path ->
      case File.read(path) do
        {:ok, xml} -> xml
        {:error, _reason} -> nil
      end
    end) || raise "the gate file #{@gate_path} could not be read"
  end

  # -- the seam: GateCallOutcome -> SeamRow ----------------------------------

  @doc """
  Copies one recorded `GateCallOutcome` into the slot's seam journal. The
  outcome's id is the seam row's `request_id`, its four gate inputs are the
  request, its `table_decision`/`rule_id` are the verdict (`unknown` for
  `:defer` or an unconsulted call). Returns `{:ok, row}` or `:error`; every
  failure is logged, undone by itself, and never undoes the outcome.
  """
  @spec record_outcome(GateCallOutcome.t()) :: {:ok, SeamRow.t()} | :error
  def record_outcome(%GateCallOutcome{} = outcome) do
    with {:error, reason} <- Savepoint.run(fn -> journal!(outcome) end) do
      Logger.warning("agent.gate seam row refused: #{describe(reason)}")
      :error
    end
  end

  defp journal!(outcome) do
    slot = ensure!()

    Ash.create!(
      SeamRow,
      %{
        slot_id: slot.id,
        epoch: slot.epoch,
        request_id: outcome.id,
        request: request_from_outcome(outcome),
        result: result_from_outcome(outcome),
        candidate_id: slot.current_candidate_id
      },
      action: :record,
      authorize?: false
    )
  end

  defp describe(reason) when is_exception(reason), do: Exception.message(reason)
  defp describe(reason), do: inspect(reason)

  @doc false
  @spec request_from_outcome(GateCallOutcome.t()) :: map()
  def request_from_outcome(outcome) do
    %{
      "tool" => outcome.tool,
      "command" => outcome.command_input,
      "path" => outcome.path,
      "repo_kind" => repo_kind_string(outcome.repo_kind)
    }
  end

  @doc false
  @spec result_from_outcome(GateCallOutcome.t()) :: map()
  def result_from_outcome(%GateCallOutcome{table_decision: nil}), do: unknown_result()
  def result_from_outcome(%GateCallOutcome{table_decision: :defer}), do: unknown_result()

  def result_from_outcome(%GateCallOutcome{} = outcome) do
    %{
      "status" => "answered",
      "value" => %{
        "decision" => Atom.to_string(outcome.table_decision),
        "rule_id" => outcome.rule_id
      }
    }
  end

  defp unknown_result, do: %{"status" => "unknown", "value" => nil}

  defp repo_kind_string(nil), do: nil
  defp repo_kind_string(kind) when is_atom(kind), do: Atom.to_string(kind)
  defp repo_kind_string(kind), do: kind

  # -- propose: GateProposal confirm -> Candidate.propose --------------------

  @doc """
  Files a confirmed `GateProposal`'s exact XML as a `:rule` candidate on the
  `agent.gate` slot. Idempotent: a candidate already carrying this proposal
  ref is the answer. Returns `{:ok, candidate | :exists}` or `{:error,
  reason}`.
  """
  @spec propose_candidate(Slot.t(), GateProposal.t(), term()) ::
          {:ok, Candidate.t() | :exists} | {:error, reason :: term()}
  def propose_candidate(%Slot{} = slot, %GateProposal{} = proposal, tenant) do
    if candidate_for(slot, proposal.id) do
      {:ok, :exists}
    else
      attrs = %{
        slot_id: slot.id,
        kind: :rule,
        artifact: artifact_for_proposal(proposal),
        claim: :equivalent,
        decoder: @decoder,
        decoder_opts: @decoder_opts,
        proposal: %{
          "resource" => "AshEnterprise.SystemOne.GateProposal",
          "id" => proposal.id,
          "digest" => proposal.content_hash,
          "tenant" => tenant
        },
        parent_candidate_id: slot.current_candidate_id,
        needs: [],
        acceptance: @acceptance
      }

      case Ash.create(Candidate, attrs, action: :propose, authorize?: false) do
        {:ok, candidate} -> {:ok, candidate}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc "The artifact a confirmed DMN proposal files: its content hash and its exact XML."
  @spec artifact_for_proposal(GateProposal.t()) :: map()
  def artifact_for_proposal(%GateProposal{} = proposal) do
    %{
      "type" => "decision",
      "key" => @gate_key,
      "version" => proposal.content_hash,
      "content_hash" => proposal.content_hash,
      "locator" => %{
        "path" => @gate_path,
        "repo" => "ash_enterprise",
        "xml" => proposal.xml
      }
    }
  end

  defp candidate_for(slot, proposal_id) do
    Candidate
    |> Ash.Query.filter(slot_id == ^slot.id)
    |> Ash.read!(authorize?: false)
    |> Enum.find(fn candidate ->
      proposal = candidate.proposal || %{}

      proposal["resource"] == "AshEnterprise.SystemOne.GateProposal" and
        proposal["id"] == proposal_id
    end)
  end

  # -- attention entries ------------------------------------------------------

  @doc """
  Raises an attention entry for a residual unknown: the slot's residual route
  reached an ask it could not answer. Returns `{:ok, entry}` or `{:error,
  reason}`; the caller keeps answering `unknown` either way (I9).
  """
  @spec raise_residual(String.t(), String.t() | nil, String.t() | nil) ::
          {:ok, AttentionEntry.t()} | {:error, term()}
  def raise_residual(slot_key, request_id, target) do
    slot = get_slot_for(slot_key)

    raise_entry(%{
      kind: :residual_unknown,
      severity: :warning,
      slot_id: slot && slot.id,
      slot_key: slot_key,
      candidate_id: slot && slot.current_candidate_id,
      request_id: request_id,
      target: target || "gate review"
    })
  end

  @doc """
  Raises the landing (or rollback) entry for a promoted DMN table candidate:
  the digest and the file the person cuts the landing PR for. Never edits the
  file.
  """
  @spec raise_landing(Slot.t(), Candidate.t(), :landing | :rollback) ::
          {:ok, AttentionEntry.t()} | {:error, term()}
  def raise_landing(%Slot{} = slot, %Candidate{} = candidate, kind)
      when kind in [:landing, :rollback] do
    artifact = candidate.artifact || %{}
    locator = artifact["locator"] || %{}

    raise_entry(%{
      kind: kind,
      severity: :caution,
      slot_id: slot.id,
      slot_key: slot.key,
      candidate_id: candidate.id,
      digest: artifact["content_hash"],
      path: locator["path"] || @gate_path,
      target: "landing PR"
    })
  end

  @doc false
  @spec raise_entry(map()) :: {:ok, AttentionEntry.t()} | {:error, term()}
  def raise_entry(attrs) do
    attrs = Map.put_new(attrs, :state, :open)

    case Ash.create(AttentionEntry, attrs, action: :raise, authorize?: false) do
      {:ok, entry} ->
        {:ok, entry}

      {:error, reason} ->
        Logger.warning("agent.gate attention entry refused: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp get_slot_for(slot_key), do: get_slot_safe(slot_key)

  defp get_slot_safe(slot_key) do
    Slot
    |> Ash.Query.filter(key == ^slot_key)
    |> Ash.read_one(authorize?: false)
    |> case do
      {:ok, slot} -> slot
      _ -> nil
    end
  end

  # -- purge ------------------------------------------------------------------

  @doc """
  What "no outcome of the old epoch is unreconciled" means for this slot.

  **Not determinable**: `GateCallOutcome` records the request, the verdict and
  a session ref, but no promotion epoch and no promotion candidate id, so a
  row cannot be attributed to the retired candidate's epoch. The answer is
  `{:unknown, :outcome_epoch_not_recorded}`. Purge therefore relies on the
  platform operator's `purge_now` after the landing PR has merged and the daemon has
  loaded the file at boot — the Attention landing entry names the digest and
  the file to cut.
  """
  @spec unreconciled(term()) :: {:unknown, :outcome_epoch_not_recorded}
  def unreconciled(_candidate), do: {:unknown, :outcome_epoch_not_recorded}

  # -- internals --------------------------------------------------------------

  defp open_slot! do
    Ash.create!(
      Slot,
      %{
        key: @slot_key,
        title: "Agent pre-flight gate",
        contract: @contract,
        residual_route: @residual_route,
        journal: @journal
      },
      action: :open,
      authorize?: false
    )
  end

  defp seat_current!(%Slot{current_candidate_id: id} = slot) when not is_nil(id), do: slot

  defp seat_current!(slot) do
    artifact = in_force_artifact()

    candidate =
      Ash.create!(
        Candidate,
        %{
          slot_id: slot.id,
          kind: :rule,
          artifact: artifact,
          claim: :equivalent,
          decoder: @decoder,
          decoder_opts: @decoder_opts,
          proposal: in_force_proposal(artifact),
          needs: [],
          acceptance: @acceptance
        },
        action: :propose,
        authorize?: false
      )

    candidate =
      Ash.Seed.update!(candidate, %{
        status: :active,
        prepared_hash: artifact["content_hash"],
        promoted_at: DateTime.utc_now()
      })

    Ash.Seed.update!(slot, %{current_candidate_id: candidate.id})
  end

  defp in_force_proposal(artifact) do
    %{
      "resource" => "AshEnterprise.Promotion.AgentGate",
      "id" => @slot_key,
      "digest" => artifact["content_hash"],
      "tenant" => nil
    }
  end
end
