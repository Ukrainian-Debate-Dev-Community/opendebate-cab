defmodule CabWeb.PageHTML do
  @moduledoc "The clubs directory (CabWeb.ClubsLive), Policy and Terms."
  use CabWeb, :html

  embed_templates "page_html/*"

  # the directory's pill filters, each only with something to choose
  defp filter_groups(clubs) do
    for {key, label} <- [
          {:format, gettext("Format")},
          {:language, gettext("Language")},
          {:audience, gettext("Audience")}
        ],
        values = CabWeb.ClubProfile.filter_choices(key, clubs),
        values != [],
        do: {to_string(key), label, values}
  end
end
