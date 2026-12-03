defmodule CabWeb.EventsLive do
  @moduledoc """
  `/spars` and `/tournaments` - every event of that kind the person may
  see, across clubs: Live now, Coming up (registration open, full or
  closed; the soonest first) and Past (the latest first). Filters by
  club, format and the person's own (`?club=&format=&mine=true`), kept
  in the URL. Each row is the home page's (`CabWeb.EventRows`): the
  person's part and one action - Register, Cancel, Run. Anyone with an
  account registers for any open event they see, member or not.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events}

  @kinds %{spars: "spar", tournaments: "tournament"}
  @past 30

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    memberships = if user, do: Clubs.list_user_memberships(user), else: []

    {:ok,
     assign(socket,
       memberships: memberships,
       clubs: visible_clubs(user, memberships),
       registering: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{
      "club" => presence(params["club"]),
      "format" => if(params["format"] in Cab.Format.keys(), do: params["format"]),
      "mine" => if(socket.assigns.current_user && params["mine"] == "true", do: "true")
    }

    {:noreply,
     socket
     |> assign(
       filters: filters,
       page_title: title(socket.assigns.live_action),
       registering: nil
     )
     |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    query =
      params
      |> Map.take(~w(club format mine))
      |> Enum.reject(fn {_key, value} -> value in [nil, "", "false"] end)

    path = if socket.assigns.live_action == :spars, do: ~p"/spars", else: ~p"/tournaments"

    {:noreply,
     push_patch(socket,
       to: if(query == [], do: path, else: path <> "?" <> URI.encode_query(query))
     )}
  end

  # Register, Cancel: CabWeb.EventRows, on the rows of every section
  def handle_event(name, params, socket) do
    %{running: running, coming: coming, past: past} = socket.assigns
    CabWeb.EventRows.handle_event(name, params, socket, running ++ coming ++ past, &load/1)
  end

  @impl true
  def render(assigns), do: CabWeb.EventsHTML.index(assigns)

  defp load(socket) do
    %{current_user: user, memberships: memberships, filters: filters, live_action: action} =
      socket.assigns

    schedule = if user, do: Events.user_schedule(user), else: []
    query = Map.merge(filters, %{"kind" => @kinds[action], "limit" => "200"})

    events =
      case Events.list(user, query) do
        {:ok, events} -> events
        _error -> []
      end

    rows = CabWeb.EventRows.rows(events, user, schedule, memberships)

    assign(socket,
      running: Enum.filter(rows, &(&1.status == :running)),
      coming:
        rows
        |> Enum.filter(&(&1.status in [:open, :full, :closed]))
        |> Enum.sort_by(&date(&1.event)),
      past: rows |> Enum.filter(&(&1.status == :finished)) |> Enum.take(@past)
    )
  end

  defp date(event),
    do: DateTime.to_unix(event.scheduled_at || event.inserted_at || DateTime.utc_now())

  # the club filter offers the clubs whose events the person may see
  defp visible_clubs(user, memberships) do
    member = MapSet.new(for %{status: "approved", club_id: id} <- memberships, do: id)
    admin? = user != nil and user.is_admin == true

    Enum.filter(
      Clubs.list_clubs(),
      &(admin? or not &1.is_private or MapSet.member?(member, &1.id))
    )
  end

  defp presence(value) when is_binary(value) and value != "", do: value
  defp presence(_value), do: nil

  defp title(:spars), do: gettext("Spars")
  defp title(:tournaments), do: gettext("Tournaments")
end
