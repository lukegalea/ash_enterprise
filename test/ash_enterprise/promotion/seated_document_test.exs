defmodule AshEnterprise.Promotion.SeatedDocumentTest do
  @moduledoc """
  The seated gate table after the gate file has changed (ADR 0102). A promotion asks for a
  pull request that changes the file, so every act on the candidate that served before has to
  work from the text on its row.

  The change is made in a copy: the working directory moves to a temporary tree whose gate file
  differs, which is where the decoder and the slot read it from. SYNTHETIC data only.
  """

  # Serial: the working directory and the agent.gate slot belong to the whole VM.
  use AshEnterprise.DataCase, async: false

  require Ash.Query

  alias AshEnterprise.Promotion.{AgentGate, Candidate, DmnDecoder, Refused, Slot}
  alias AshPromotion.Error, as: Refusal

  @key "agent.gate"
  @path "priv/decisions/agent_gate_rules.dmn"

  setup do
    AshPromotion.Pointer.drop(@key)
    on_exit(fn -> AshPromotion.Pointer.drop(@key) end)
    %{slot: AgentGate.ensure!(), text: File.read!(@path)}
  end

  describe "a slot seated with its text" do
    test "rolls back to the table it retired after the file changed", %{slot: slot, text: text} do
      %{slot: slot, retired: retired} = promoted!(slot)

      changed_file(fn ->
        assert {:ok, rolled} = Ash.update(slot, %{}, action: :rollback, authorize?: false)
        assert rolled.current_candidate_id == retired.id

        assert {:ok, %{xml: ^text}} = DmnDecoder.prepare(reload(retired), %{})
      end)
    end

    test "purges the table it retired after the file changed, which frees the next promotion",
         %{slot: slot} do
      %{slot: slot, retired: retired} = promoted!(slot)

      changed_file(fn ->
        assert {:ok, _slot} = Ash.update(slot, %{}, action: :purge_now, authorize?: false)
        assert Ash.get!(Slot, slot.id, authorize?: false).retired_candidate_id == nil
        assert reload(retired).status == :released
      end)
    end
  end

  describe "a slot seated before the text was kept" do
    setup %{slot: slot} do
      candidate = Ash.get!(Candidate, slot.current_candidate_id, authorize?: false)
      locator = Map.delete(candidate.artifact["locator"], "xml")
      artifact = %{candidate.artifact | "locator" => locator}
      %{candidate: Ash.Seed.update!(candidate, %{artifact: artifact})}
    end

    test "gets it while the file still has the recorded digest",
         %{slot: slot, text: text, candidate: candidate} do
      assert AgentGate.ensure!().id == slot.id

      kept = reload(candidate)
      assert kept.artifact["locator"]["xml"] == text
      assert Map.delete(kept.artifact, "locator") == Map.delete(candidate.artifact, "locator")

      changed_file(fn -> assert {:ok, %{xml: ^text}} = DmnDecoder.prepare(kept, %{}) end)
    end

    test "gets it as the retired candidate too", %{slot: slot, text: text, candidate: candidate} do
      promoted!(slot)
      AgentGate.ensure!()
      assert reload(candidate).artifact["locator"]["xml"] == text
    end

    test "is left alone once the file has changed, and its acts say what is missing",
         %{slot: slot, candidate: candidate} do
      %{slot: slot} = promoted!(slot)
      recorded = candidate.artifact["content_hash"]

      changed_file(fn ->
        found = AgentGate.in_force_hash()
        assert AgentGate.ensure!().id == slot.id
        assert reload(candidate).artifact == candidate.artifact

        for act <- [:rollback, :purge] do
          {:error, error} = Ash.update(slot, %{}, action: act, authorize?: false)
          {:error, reason} = Refusal.from({:error, error})

          assert {:document_not_kept, @path, ^recorded, ^found} =
                   Refused.reason(error) || reason
        end
      end)
    end

    test "takes no other text", %{candidate: candidate, text: text} do
      assert {:error, %Ash.Error.Invalid{} = error} =
               Ash.update(candidate, %{xml: text <> "<!-- later -->"},
                 action: :keep_document,
                 authorize?: false
               )

      assert Exception.message(error) =~ "recorded the digest of"
    end
  end

  # The state a promotion leaves: another table serves, and the seated one is retired.
  defp promoted!(slot) do
    retired =
      Candidate
      |> Ash.get!(slot.current_candidate_id, authorize?: false)
      |> Ash.Seed.update!(%{status: :retired})

    current =
      Candidate
      |> Ash.create!(
        %{
          slot_id: slot.id,
          kind: :rule,
          artifact: AgentGate.in_force_artifact(),
          claim: :equivalent,
          decoder: DmnDecoder,
          decoder_opts: AgentGate.decoder_opts(),
          proposal: %{"resource" => "SYNTHETIC", "id" => Ash.UUID.generate()}
        },
        action: :propose,
        authorize?: false
      )
      |> Ash.Seed.update!(%{status: :active})

    slot =
      Slot
      |> Ash.get!(slot.id, authorize?: false)
      |> Ash.Seed.update!(%{
        epoch: 1,
        current_candidate_id: current.id,
        retired_candidate_id: retired.id
      })

    %{slot: slot, retired: retired}
  end

  defp changed_file(fun) do
    root = Path.join(System.tmp_dir!(), "gate-file-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(root) end)
    changed = File.read!(@path) <> "<!-- SYNTHETIC: landed by a later pull request -->\n"

    File.mkdir_p!(Path.join(root, Path.dirname(@path)))
    File.write!(Path.join(root, @path), changed)
    File.cd!(root, fun)
  end

  defp reload(candidate), do: Ash.get!(Candidate, candidate.id, authorize?: false)
end
