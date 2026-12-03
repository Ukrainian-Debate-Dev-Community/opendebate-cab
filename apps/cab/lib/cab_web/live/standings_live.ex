defmodule CabWeb.StandingsLive do
  @moduledoc """
  `/standings/{teams|speakers|adjudicators|clubs}` - the standings,
  live, RULE 0: the engine's output verbatim. Without a club: the
  latest finished event of a public club, and Clubs as plain counts
  from cab's records. With a club (`?club=`, picked live): that club's
  standings (`CabWeb.ClubStandings`) - teams event by event
  (`?event=`), speakers and adjudicators over all its finished events
  (`?format=`); members-only clubs for their members.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Standings}

  @tabs ~w(teams speakers adjudicators clubs)

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       clubs: Clubs.visible_to(socket.assigns.current_user),
       page_title: gettext("Standings")
     )}
  end

  @impl true
  def handle_params(%{"tab" => tab} = params, _uri, socket) when tab in @tabs do
    user = socket.assigns.current_user
    asked = params["club"] not in [nil, ""]

    case club(params["club"], user) do
      nil when asked ->
        {:noreply, push_patch(socket, to: ~p"/standings/#{tab}")}

      nil ->
        {:noreply, socket |> assign(club: nil, tab: tab) |> global(tab)}

      club when tab == "clubs" ->
        {:noreply, push_patch(socket, to: ~p"/standings/teams?#{[club: club.uuid]}")}

      club ->
        role = Clubs.role_for(club, user)

        case CabWeb.ClubStandings.load(club, tab, user, role, params) do
          {:ok, standings} ->
            {:noreply,
             socket
             |> assign(club: club, tab: tab)
             |> assign(standings)}

          {:deny, :signin} ->
            {:noreply,
             socket
             |> put_flash(
               :error,
               gettext("This club's standings are for members. Please sign in.")
             )
             |> redirect(to: ~p"/signin")}

          {:deny, :members} ->
            raise CabWeb.ForbiddenError, gettext("This club's standings are for its members.")
        end
    end
  end

  def handle_params(%{"tab" => _unknown}, _uri, _socket), do: raise(CabWeb.NotFoundError)

  def handle_params(_params, _uri, socket),
    do: {:noreply, push_navigate(socket, to: ~p"/standings/teams")}

  # the club, as it is picked
  @impl true
  def handle_event("club", %{"club" => uuid}, socket) do
    tab = if uuid != "" and socket.assigns.tab == "clubs", do: "teams", else: socket.assigns.tab
    query = if uuid == "", do: [], else: [club: uuid]
    {:noreply, push_patch(socket, to: ~p"/standings/#{tab}?#{query}")}
  end

  @impl true
  def render(assigns), do: CabWeb.StandingsHTML.show(assigns)

  # a club the viewer may pick (archived ones stay hidden)
  defp club(uuid, _user) when uuid in [nil, ""], do: nil

  defp club(uuid, user) do
    case Clubs.get_by_uuid(uuid) do
      %{archived_at: nil} = club -> club
      %{} = club -> if user && user.is_admin, do: club
      nil -> nil
    end
  end

  defp global(socket, "clubs"),
    do: assign(socket, empty() |> Map.put(:rows, Standings.clubs()))

  defp global(socket, tab) do
    scope = Standings.latest_finished()
    assign(socket, %{empty() | scope: scope, rows: rows(tab, scope)})
  end

  defp empty,
    do: %{scope: nil, rows: [], whole_club: false, formats: [], format: nil, archive: nil}

  defp rows(_tab, nil), do: []
  defp rows("teams", scope), do: Standings.teams(scope)
  defp rows("speakers", scope), do: Standings.speakers(scope)
  defp rows("adjudicators", scope), do: Standings.adjudicators(scope)
end
