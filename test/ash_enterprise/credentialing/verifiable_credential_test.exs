defmodule AshEnterprise.Credentialing.VerifiableCredentialTest do
  @moduledoc """
  The credential in the W3C Verifiable Credentials Data Model 2.0 vocabulary
  (`AshEnterprise.Credentialing.VerifiableCredential`), a façade compiled in every
  environment and addressed by its own type token.

  The refusals come first: the secured licence number for a reader without its grant,
  another tenant's credential, a token nobody registered, and a status write the
  vocabulary refuses with its reason. Each one, got wrong, shows a value without raising.
  """

  use AshEnterprise.DataCase, async: false

  require Ash.Query

  import AshEnterprise.Test.DailyFixtures, only: [tenant!: 0, member!: 3]

  alias AshEnterprise.Accounts.User
  alias AshEnterprise.Audit.EventLog
  alias AshEnterprise.Credentialing
  alias AshEnterprise.Credentialing.{Credential, VerifiableCredential}
  alias AshEnterprise.Provenance
  alias AshEnterprise.Provenance.{Registry, Walk}

  @number_key "AshEnterprise.Credentialing.Credential#number"
  @token "verifiable_credential"

  setup do
    admin = tenant!()
    Map.merge(%{admin: admin}, credential!(admin))
  end

  describe "a reader without the secured column's grant" do
    setup ctx do
      %{reader: member!(ctx.admin, "Reviewer", [{Credential, :read, :global}])}
    end

    test "reads the licence number as hidden, and the rest in the vocabulary's words", ctx do
      assert [row] = Credentialing.list_verifiable_credentials!(as(ctx.reader))

      assert %Ash.ForbiddenField{field: :licence_number} = row.licence_number
      assert row.id == ctx.credential.id
      assert row.type == :licence
      assert row.valid_until == ~D[2030-01-31]
      assert row.credential_status == :pending
      assert row.credential_subject_id == ctx.credential.clinician_id
    end

    test "matches nothing filtering on the licence number, and may not sort by it", ctx do
      assert [] =
               VerifiableCredential
               |> Ash.Query.filter(licence_number == ^ctx.number)
               |> Ash.read!(as(ctx.reader))

      assert {:error, _} =
               VerifiableCredential
               |> Ash.Query.sort(:licence_number)
               |> Ash.read(as(ctx.reader))
    end

    test "gets an unreadable gap explaining it, naming no source row", ctx do
      auditor =
        member!(ctx.admin, "Auditor", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      {:ok, %{explanation: explanation} = result} =
        explain(auditor, ctx.credential.id, "licence_number")

      assert explanation.steps == []
      assert [%{kind: :unreadable, receipt: nil, summary: nil, at: nil}] = explanation.gaps
      refute inspect(result) =~ "credential/"
      refute inspect(result) =~ ctx.number
    end

    test "the holder of the grant reads the number", ctx do
      holder =
        member!(ctx.admin, "Holder", [
          {Credential, :read, :global},
          {@number_key, :read, :global}
        ])

      assert [%{licence_number: number}] = Credentialing.list_verifiable_credentials!(as(holder))
      assert number == ctx.number
    end

    test "a reader with no grant on credentials gets no row", ctx do
      nobody = member!(ctx.admin, "Nobody", [])
      assert Credentialing.list_verifiable_credentials!(as(nobody)) == []
    end
  end

  describe "another tenant" do
    test "reads none of this tenant's credentials, and cannot explain one", ctx do
      other = tenant!()

      assert Credentialing.list_verifiable_credentials!(as(other)) == []

      assert {:ok, []} =
               Ash.read(VerifiableCredential, actor: ctx.admin.actor, tenant: other.tenant)

      assert {:error, seen} = explain(other, ctx.credential.id, "valid_until")
      assert {:error, unseen} = explain(other, Ash.UUID.generate(), "valid_until")
      assert mask(seen) == mask(unseen)
    end

    test "a read with no tenant is refused", ctx do
      assert {:error, _} = Ash.read(VerifiableCredential, actor: ctx.admin.actor)
    end
  end

  describe "the type token" do
    test "is the façade's own, and its addresses explain" do
      assert Registry.resource(@token) == {:ok, VerifiableCredential}
      assert Registry.token(VerifiableCredential) == {:ok, @token}
    end

    test "an unknown token names no type", ctx do
      assert {:error, error} =
               Walk.explain(
                 "#{Provenance.base()}/verifiable_credentials/#{ctx.credential.id}#valid_until",
                 as(ctx.admin)
               )

      assert Exception.message(error) =~ "names no known type"
    end
  end

  describe "writes" do
    test "a status is refused by the route with its reason, before the credential is touched",
         ctx do
      before = events_for(ctx.credential, ctx.admin)

      for status <- [:active, :pending] do
        assert {:error, %Ash.Error.Invalid{errors: [error]}} =
                 Credentialing.set_verifiable_credential_status(
                   ctx.credential.id,
                   status,
                   as(ctx.admin)
                 )

        assert %Ash.Error.Changes.InvalidAttribute{field: :credential_status, value: ^status} =
                 error

        assert Exception.message(error) =~
                 ":credential_status cannot be set to #{inspect(status)}"

        assert Exception.message(error) =~ "only through its governed activation"
      end

      assert %{status: :pending} = Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
      assert events_for(ctx.credential, ctx.admin) == before
    end

    test "a correction is the credential's own correct: one audit row, on the credential",
         ctx do
      before = events_for(ctx.credential, ctx.admin)

      corrected =
        Credentialing.correct_verifiable_credential!(
          ctx.credential.id,
          ~D[2031-06-30],
          as(ctx.admin)
        )

      assert corrected.valid_until == ~D[2031-06-30]

      assert %{expires_on: ~D[2031-06-30]} =
               Ash.get!(Credential, ctx.credential.id, as(ctx.admin))

      assert [event] = events_for(ctx.credential, ctx.admin) -- before
      assert to_string(event.action) == "correct"
      assert to_string(event.resource) =~ "Credentialing.Credential"
    end

    test "a reader the credential's policy does not let write changes nothing", ctx do
      reader = member!(ctx.admin, "Reviewer", [{Credential, :read, :global}])

      assert {:error, _} =
               Credentialing.correct_verifiable_credential(
                 ctx.credential.id,
                 ~D[2031-06-30],
                 as(reader)
               )

      assert %{expires_on: ~D[2030-01-31]} =
               Ash.get!(Credential, ctx.credential.id, as(ctx.admin))
    end
  end

  describe "explain" do
    test "valid_until is derived from expires_on, and on to the correction that set it", ctx do
      Credentialing.correct_verifiable_credential!(
        ctx.credential.id,
        ~D[2031-06-30],
        as(ctx.admin)
      )

      auditor =
        member!(ctx.admin, "Auditor", [
          {Credential, :read, :global},
          {EventLog, :read, :global},
          {User, :read, :global}
        ])

      {:ok, %{explanation: explanation}} = explain(auditor, ctx.credential.id, "valid_until")

      derived = Enum.find(explanation.steps, &(&1.relation == :was_derived_from))
      base = Provenance.base()
      assert iri(derived.entity) == "#{base}/#{@token}/#{ctx.credential.id}#valid_until"
      assert iri(derived.antecedent) == "#{base}/credential/#{ctx.credential.id}#expires_on"
      assert derived.plan.key == @token

      assert derived.plan.version ==
               AshStrangler.Facade.Info.mapping_version(VerifiableCredential)

      generated = Enum.find(explanation.steps, &(&1.relation == :was_generated_by))
      assert iri(generated.entity) == "#{base}/credential/#{ctx.credential.id}#expires_on"
      assert generated.summary =~ "correct"
      assert explanation.gaps == []
    end
  end

  describe "the profile" do
    test "sets every opt-out, adds no system column, and declares no rule of its own" do
      assert Ash.DataLayer.data_layer(VerifiableCredential) == Ash.DataLayer.Simple
      assert Ash.Resource.Info.authorizers(VerifiableCredential) == []
      assert Ash.Resource.Info.multitenancy_strategy(VerifiableCredential) == nil
      refute AshEvents.Events in Spark.extensions(VerifiableCredential)

      names = VerifiableCredential |> Ash.Resource.Info.attributes() |> Enum.map(& &1.name)

      assert Enum.sort(names) ==
               Enum.sort([
                 :id,
                 :type,
                 :credential_subject_id,
                 :valid_until,
                 :credential_status,
                 :licence_number
               ])

      assert Ash.Resource.Info.attribute(VerifiableCredential, :licence_number).sensitive?
    end
  end

  defp credential!(admin) do
    clinic = Credentialing.register_clinic!("VC #{System.unique_integer([:positive])}", as(admin))

    clinician =
      Credentialing.register_clinician!(
        %{first_name: "Synthetic", last_name: "Person", job_title: "Nurse", clinic_id: clinic.id},
        as(admin)
      )

    number = "SYN-#{System.unique_integer([:positive])}"

    credential =
      Credentialing.record_credential!(
        %{kind: :licence, number: number, expires_on: ~D[2030-01-31], clinician_id: clinician.id},
        as(admin)
      )

    %{credential: credential, number: number}
  end

  defp as(member), do: [actor: member.actor, tenant: member.tenant]

  defp explain(member, id, attribute),
    do: Walk.explain("#{Provenance.base()}/#{@token}/#{id}##{attribute}", as(member))

  defp events_for(record, member) do
    EventLog
    |> Ash.Query.filter(record_id == ^record.id)
    |> Ash.Query.sort(sequence: :asc)
    |> Ash.read!(authorize?: false, tenant: member.tenant)
  end

  defp iri(address), do: AshProvenance.Address.to_iri(address)

  # Only the id differs between the two addresses, so the two refusals may not differ in anything else.
  defp mask(error), do: error |> Exception.message() |> String.replace(~r/[0-9a-f-]{36}/, "<id>")
end
