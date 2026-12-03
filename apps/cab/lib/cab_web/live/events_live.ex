defmodule CabWeb.EventsLive do
  @moduledoc """
  `/spars` and `/tournaments` - every event of that kind the person may
  see, across clubs, in one list: running first, then what is coming
  (the soonest first), then the finished (the latest first). A search
  (the event's or the club's name) and filters by club, format, status
  and the person's own (`?q=&club=&format=&status=&mine=true`), as the
  public site's directory filters them, live: typing and picking patch
  the URL. Each row is the home page's (`CabWeb.EventRows`): the
  person's part and one action - Register, Cancel, Run. Anyone with an
  account registers for any open event they see, member or not.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events}

  @kinds %{spars: "spar", tournaments: "tournament"}
  @statuses ~w(open full closed running finished)

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    memberships = if user, do: Clubs.list_user_memberships(user), else: []

    {:ok,
     assign(socket,
       memberships: memberships,
       clubs: visible_clubs(user, memberships),
       # a head (or an admin) opens spars from here
       opens: user != nil and (user.is_admin == true or Enum.any?(memberships, &head?/1)),
       registering: nil
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = %{
      "q" => presence(params["q"] && Core.Text.trim(params["q"])),
      "club" => presence(params["club"]),
      "status" => if(params["status"] in @statuses, do: params["status"]),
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

  # the search and the club, as one types and picks: the URL follows
  @impl true
  def handle_event("filter", params, socket) do
    filters = Map.merge(socket.assigns.filters, Map.take(params, ~w(q club)))
    path = CabWeb.EventsHTML.path(socket.assigns.live_action)

    {:noreply,
     push_patch(socket, to: Ui.Components.filter_href(path, filters, "q", filters["q"]))}
  end

  # Register, Cancel: CabWeb.EventRows, on the rows of the list
  @impl true
  def handle_event(name, params, socket),
    do: CabWeb.EventRows.handle_event(name, params, socket, socket.assigns.rows, &load/1)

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

    rows =
      events
      |> Enum.sort_by(&order/1)
      |> CabWeb.EventRows.rows(user, schedule, memberships)

    assign(socket, :rows, rows)
  end

  # running, then the coming ones soonest first, then the finished latest first
  defp order(%{status: :running} = event), do: {0, date(event)}
  defp order(%{status: :finished} = event), do: {2, -date(event)}
  defp order(event), do: {1, date(event)}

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

  defp head?(%{status: "approved", role: "head"}), do: true
  defp head?(_membership), do: false

  defp presence(value) when is_binary(value) and value != "", do: value
  defp presence(_value), do: nil

  defp title(:spars), do: gettext("Spars")
  defp title(:tournaments), do: gettext("Tournaments")
end
