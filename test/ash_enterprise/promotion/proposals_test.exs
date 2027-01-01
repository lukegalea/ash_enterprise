defmodule AshEnterprise.Promotion.ProposalsTest do
  @moduledoc """
  The proposal seam (`AshEnterprise.Promotion.Proposals`, `AshPromotion.Proposal`):
  what this host's ADR-0079-shaped records read as. A status-only record's check is
  the person's confirm itself, its disposition is its status, and it has no check
  writer — the status is the evidence, read again on every shadow and promote.
  An unknown resource or a record that is gone is an error, never a pass: nothing
  may be shadowed or promoted on a proposal that cannot be read. SYNTHETIC data only.
  """

  use AshEnterprise.DataCase, async: true

  alias AshEnterprise.Promotion.Proposals
  alias AshEnterprise.SystemOne.FilterProposal

  setup do
    ctx = AshEnterprise.Test.DailyFixtures.tenant!()

    fields = fn status ->
      %{
        status: status,
        source: "SYNTHETIC",
        profile: "SYNTHETIC",
        question_id: Ecto.UUID.generate(),
        nl_text: "SYNTHETIC policy text",
        nl_digest: "SYNTHETIC: nl digest",
        wire_question_hash: "SYNTHETIC: wire hash",
        queryables_hash: "SYNTHETIC: queryables hash",
        document: %{"SYNTHETIC" => true}
      }
    end

    proposed =
      Ash.create!(FilterProposal, fields.(:proposed),
        action: :propose,
        authorize?: false,
        tenant: ctx.tenant
      )

    approved =
      Ash.create!(FilterProposal, fields.(:approved),
        action: :propose,
        authorize?: false,
        tenant: ctx.tenant
      )

    refused =
      Ash.create!(FilterProposal, fields.(:rejected),
        action: :propose,
        authorize?: false,
        tenant: ctx.tenant
      )

    ref = fn record ->
      %{
        "resource" => "AshEnterprise.SystemOne.FilterProposal",
        "id" => record.id,
        "tenant" => ctx.tenant
      }
    end

    %{ctx: ctx, ref: ref, proposed: proposed, approved: approved, refused: refused}
  end

  test "a proposed record is unchecked and not approved", %{ref: ref, proposed: proposed} do
    assert {:ok, :unchecked, nil} = Proposals.check(ref.(proposed), %{})
    assert {:ok, :proposed} = Proposals.disposition(ref.(proposed), %{})
  end

  test "a confirmed-and-approved record is checked and approved", %{ref: ref, approved: approved} do
    assert {:ok, :passed, "status:approved"} = Proposals.check(ref.(approved), %{})
    assert {:ok, :approved} = Proposals.disposition(ref.(approved), %{})
  end

  test "a refused record failed its check and is not approved", %{ref: ref, refused: refused} do
    assert {:ok, :failed, "status:rejected"} = Proposals.check(ref.(refused), %{})
    assert {:ok, :rejected} = Proposals.disposition(ref.(refused), %{})
  end

  test "a status-only record has no check writer", %{ref: ref, approved: approved} do
    assert {:error, :no_check_writer} =
             Proposals.record_check(ref.(approved), :passed, nil, nil, %{})
  end

  test "an unknown resource, or a record that is gone, is an error", %{
    ref: ref,
    approved: approved
  } do
    assert {:error, {:unknown_proposal_resource, "AshEnterprise.Nope"}} =
             Proposals.check(
               %{"resource" => "AshEnterprise.Nope", "id" => Ecto.UUID.generate()},
               %{}
             )

    # The same tenant, an id that names nothing: the record is gone.
    assert {:error, {:proposal_not_found, _id}} =
             Proposals.disposition(%{ref.(approved) | "id" => Ecto.UUID.generate()}, %{})

    # No tenant to read in: an error, never a pass.
    assert {:error, _unreadable} =
             Proposals.disposition(
               %{
                 "resource" => "AshEnterprise.SystemOne.FilterProposal",
                 "id" => approved.id,
                 "tenant" => nil
               },
               %{}
             )
  end

  test "a ref that is not a record at all is an error" do
    assert {:error, {:proposal_ref, "the queue"}} = Proposals.check("the queue", %{})
  end
end
