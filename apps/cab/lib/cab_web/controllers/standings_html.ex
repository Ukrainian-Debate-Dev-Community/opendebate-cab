defmodule CabWeb.StandingsHTML do
  @moduledoc """
  The standings page (`CabWeb.StandingsLive`): the tab row and one
  tab's content, for all clubs or one club.
  """
  use CabWeb, :html

  embed_templates "standings_html/*"

  @doc """
  The standings tabs (`.selrow`), shared by both scopes -
  the Clubs tab is GLOBAL-ONLY (a club comparing clubs inside its
  own scope makes no sense).
  """
  attr :base, :string, required: true
  attr :active, :string, required: true
  attr :clubs_tab, :boolean, default: true
  attr :query, :list, default: [], doc: "kept on every tab's link (the club)"
  attr :patch, :boolean, default: false

  def standings_tabs(assigns)

  @doc """
  One standings tab's content - RULE 0: the engine's output verbatim
  for ONE event (teams, speakers, judge stats), clubs as plain
  counts. With `archive` and `base` the scope card links the earlier
  events (club scope); nil = global.
  """
  attr :tab, :string, required: true
  attr :scope, :any, default: nil, doc: "%{event, club, actor} or nil (none finished)"
  attr :rows, :list, required: true
  attr :club, :any, default: nil
  attr :archive, :list, default: nil
  attr :base, :string, default: nil
  attr :whole_club, :boolean, default: false, doc: "every finished event of the club at once"

  attr :formats, :list,
    default: [],
    doc: "the formats the table can show (Cab.Format), one at a time"

  attr :format, :any, default: nil, doc: "the format on view"
  attr :query, :list, default: [], doc: "kept on every link (the club)"
  attr :patch, :boolean, default: false

  def standings_body(assigns)

  @doc "The club filter's part of a standings link: `[club: uuid]`, or none."
  def club_query(nil), do: []
  def club_query(club), do: [club: club.uuid]

  # a tab's link, with the page's query and `more`
  defp tab_href(base, tab, query, more \\ []) do
    case query ++ more do
      [] -> "#{base}/#{tab}"
      params -> "#{base}/#{tab}?#{URI.encode_query(params)}"
    end
  end

  # the stepper's link `offset` events from the shown one in the
  # archive (newest first: +1 is earlier, -1 later), nil past either end
  defp step_href(%{archive: archive, scope: scope, base: base, tab: tab} = assigns, offset) do
    index = Enum.find_index(archive, &(&1.event_uuid == scope.event.uuid))
    to = index && index + offset

    case to && to >= 0 && Enum.at(archive, to) do
      %{event_uuid: uuid} -> tab_href(base, tab, assigns.query, event: uuid)
      _ -> nil
    end
  end

  defp scope_date(%{event: event}), do: event.scheduled_at || event.inserted_at

  defp tab_label("teams"), do: gettext("Teams")
  defp tab_label("speakers"), do: gettext("Speakers")
  defp tab_label("adjudicators"), do: gettext("Adjudicators")
  defp tab_label("clubs"), do: gettext("Clubs")
end
