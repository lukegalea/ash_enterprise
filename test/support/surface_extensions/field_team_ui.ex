defmodule AshEnterpriseWeb.Test.FieldTeamUI do
  @moduledoc "The generated page of `AshEnterprise.Test.FieldExtension`: teams, read as the viewer."

  use AshA2ui.Standalone

  a2ui do
    for_resource AshEnterprise.Accounts.Team
    surface_id "field_teams"
    title "Field teams"
    record_label("team")

    context :team do
      resource AshEnterprise.Accounts.Team
      picker false
    end

    component :table do
      fields [:name, :description, :is_default]
      read_action :read
      select_context :team
    end

    component :detail do
      context :team
      fields [:name, :description]
    end
  end
end
