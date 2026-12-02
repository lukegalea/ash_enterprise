defmodule AshEnterprise.Studio.PublishedSurface do
  @moduledoc """
  A surface a merged studio proposal published, for the members it names to open. The
  `AshStudio.PublishedSurface` fragment on the platform base, in table
  `studio_published_surfaces`.

  ## Who reaches it

    * **Its audience reads it** (`AshEnterprise.Studio.Checks.SurfaceAudience`): every
      member of the tenant when `audience` is empty, otherwise the members holding one of
      the roles it lists (C1 design §5.1, default 2). Reading it shows the spec; opening
      it re-resolves the spec against the studio allowlist and reads its rows as the
      viewer, under the viewer's own grants.
    * **Publishing comes from a merge.** `publish` is reached by the merge of an
      approved proposal (C1 task 6), not called directly: no person and no grant reaches
      it here (`machinery_only`, ADR 0059). `retire` is reached by a role grant.
  """

  use AshEnterprise.Platform.Resource,
    domain: AshEnterprise.Studio,
    ownership: :organization_owned,
    tenant?: true,
    lifecycle?: false,
    archival?: false,
    machinery_only: [:publish],
    extra_grants: [AshEnterprise.Studio.Checks.SurfaceAudience],
    fragments: [AshStudio.PublishedSurface]

  postgres do
    table "studio_published_surfaces"
    repo AshEnterprise.Repo

    custom_indexes do
      index [:status, :key]
    end
  end
end
