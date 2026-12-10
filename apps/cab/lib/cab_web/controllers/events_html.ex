defmodule CabWeb.EventsHTML do
  @moduledoc """
  The Events list: the public site's filters (a search
  and a club, live as one types and picks; status, format and mine as
  pills) over one list of `CabWeb.EventRows`.
  """
  use CabWeb, :html

  embed_templates "events_html/*"

  defp statuses,
    do: [
      {"open", gettext("Registration open")},
      {"full", gettext("Registration full")},
      {"closed", gettext("Registration closed")},
      {"running", gettext("Running")},
      {"finished", gettext("Finished")}
    ]

  defp formats, do: for(key <- Cab.Format.keys(), do: {key, format_name(key)})

  defp empty_text(filters) when filters == %{}, do: gettext("No events yet.")
  defp empty_text(_filters), do: gettext("Nothing matches these filters.")

  defp set(filters), do: for({key, value} <- filters, value, into: %{}, do: {key, value})
end
