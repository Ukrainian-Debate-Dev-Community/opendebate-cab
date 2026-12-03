defmodule CabWeb.ClubStandings do
  @moduledoc """
  One club's standings, as the Standings page shows them with a club
  chosen (`/standings/:tab?club=`) - RULE 0, the engine's output:

    * teams - event by event, the latest finished first (`event`
      walks the club's archive)
    * speakers, adjudicators - every finished event of the club at
      once (speakers one format at a time, `format`)

  A members-only club's standings are its members'; whoever debated a
  night of it keeps that night's teams.
  """
  use Gettext, backend: CabWeb.Gettext

  alias Cab.{Clubs, Events, Standings}

  @doc """
  The page's assigns for `tab` of `club` as `viewer` (with `role` in the
  club) sees it: `{:ok, assigns}`, or `{:deny, :signin}` (anonymous)
  and `{:deny, :members}` for a members-only club.
  """
  def load(club, tab, viewer, role, params) when tab in ~w(speakers adjudicators) do
    if whole_club?(club, role) do
      scope = Standings.latest_finished(club)
      formats = if tab == "speakers", do: Standings.club_formats(club), else: []
      format = standings_format(formats, params["format"], scope)

      {:ok,
       %{
         scope: scope,
         whole_club: true,
         formats: formats,
         format: format,
         rows: if(scope, do: club_rows(tab, club, format), else: []),
         archive: nil
       }}
    else
      deny(viewer)
    end
  end

  def load(club, "teams", viewer, role, params) do
    own = own_events(club, viewer, role)

    scope =
      case {params["event"] || params["session"], own} do
        # someone who only debated here opens on their own latest night
        {nil, [mine | _]} -> standings_scope(club, mine)
        {event, _} -> standings_scope(club, event)
      end

    if standings_allowed?(club, viewer, role, scope) do
      archive = Events.archive(club)
      archive = if own == [], do: archive, else: Enum.filter(archive, &(&1.event_uuid in own))

      {:ok,
       %{
         scope: scope,
         whole_club: false,
         formats: [],
         format: nil,
         rows: if(scope, do: Standings.teams(scope), else: []),
         archive: archive
       }}
    else
      deny(viewer)
    end
  end

  defp deny(nil), do: {:deny, :signin}
  defp deny(_viewer), do: {:deny, :members}

  # A private club's standings are members-only, but whoever debated a
  # night keeps it: for a viewer who is not a member, the finished
  # events of this club they took part in, newest first ([] for
  # public clubs and members, who see everything). A guest's nights come
  # from their personal links; an account's from its engine history.
  defp own_events(%{is_private: false}, _viewer, _role), do: []

  defp own_events(club, viewer, role) do
    cond do
      is_nil(viewer) or Clubs.covers?(role, :member) ->
        []

      Map.get(viewer, :guest, false) ->
        Cab.Links.finished_event_uuids(viewer, club)

      true ->
        for row <- Events.user_history(viewer), row.club_uuid == club.uuid, do: row.event_uuid
    end
  end

  # default: the club's latest finished event; `event` walks the
  # archive (only finished events resolve)
  defp standings_scope(club, nil), do: Standings.latest_finished(club)

  defp standings_scope(club, event_uuid) do
    case Events.get_for_club(club, event_uuid) do
      nil -> nil
      event -> Standings.finished(%{event | club: club})
    end
  end

  # private = standings only: members (ladder) always pass; a guest or
  # user who debated the shown event keeps that event's data - any
  # other event is lost to them
  defp standings_allowed?(%{is_private: false}, _viewer, _role, _scope), do: true

  defp standings_allowed?(_club, viewer, role, scope),
    do: Clubs.covers?(role, :member) or participant_of?(viewer, scope)

  defp participant_of?(nil, _scope), do: false
  defp participant_of?(_user, nil), do: false

  defp participant_of?(%{node_user_id: id}, %{actor: actor, event: event})
       when is_integer(id) do
    case Cab.EngineApi.list_participants(actor, event.engine_event_id) do
      {:ok, participants} -> Enum.any?(participants, &(&1["user_id"] == id))
      _ -> false
    end
  end

  # a guest has no engine account: their personal link names the place
  defp participant_of?(%{id: user_id}, %{event: event}),
    do: Cab.Links.participant_ids(user_id) != [] and Cab.Links.holds_event?(user_id, event)

  defp participant_of?(_user, _scope), do: false

  defp whole_club?(%{is_private: false}, _role), do: true
  defp whole_club?(_club, role), do: Clubs.covers?(role, :member)

  defp club_rows("speakers", club, format), do: Standings.club_speakers(club, format)
  defp club_rows("adjudicators", club, _format), do: Standings.club_adjudicators(club)

  # the speakers table's format: the one asked for, else the latest
  # finished event's, else the first the club ran (adjudicator
  # feedback knows no format)
  defp standings_format([], _asked, _scope), do: nil

  defp standings_format(formats, asked, scope) do
    Enum.find(formats, &(&1.key == asked)) ||
      Enum.find(formats, &(scope && &1.key == scope.event.format)) || hd(formats)
  end
end
