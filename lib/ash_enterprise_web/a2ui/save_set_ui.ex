defmodule AshEnterpriseWeb.A2ui.SaveSetUI do
  @moduledoc """
  Keeping an exploration, under the records of a type's page on Explore
  (`AshEnterpriseWeb.ExploreLive`): what to call it, and whether to keep the question or the
  records. The page supplies the type and the question from its own address; the form does
  not send them.
  """

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Explore.SavedSet
    surface_id "explore_save"
    title "Save this exploration"
    record_label "saved set"

    component :form do
      fields [:title, :kind]
      create_action :save
    end

    field :title do
      label "Name"
    end

    field :kind do
      label "Keep"
    end
  end
end
