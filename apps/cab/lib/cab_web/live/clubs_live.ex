defmodule CabWeb.ClubsLive do
  @moduledoc """
  `/clubs` - the clubs directory, live: each club with its next event,
  the same for everyone, with the public site's filters (a city, then
  format, language, audience; `?city=&format=&language=&audience=`)
  that patch the list without a reload. Signed in, a banner points at
  an event open in one of my clubs.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events}

  @filters ~w(city format language audience)

  @impl true
  def mount(_params, _session, socket) do
    all = Clubs.list_clubs()
    next = Events.next_by_club(all)

    open_club =
      case socket.assigns.current_user do
        nil -> nil
        user -> find_open_club(Clubs.list_user_memberships(user), next)
      end

    {:ok,
     assign(socket,
       all_clubs: all,
       cities: all |> Clubs.city_counts() |> Map.keys() |> Enum.sort(),
       member_counts: Clubs.member_counts(Enum.map(all, & &1.id)),
       tonight: next,
       open_club: open_club,
       page_title: gettext("Clubs")
     )}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    filters = Map.take(params, @filters)

    {:noreply,
     assign(socket, filters: filters, clubs: Clubs.filter(socket.assigns.all_clubs, filters))}
  end

  # the city, as it is picked: the URL follows
  @impl true
  def handle_event("city", %{"city" => city}, socket),
    do:
      {:noreply,
       push_patch(socket,
         to: Ui.Components.filter_href(~p"/clubs", socket.assigns.filters, "city", city)
       )}

  @impl true
  def render(assigns), do: CabWeb.PageHTML.clubs(assigns)

  # The first of my clubs with an event open right now (registration
  # or running), for the banner above the directory.
  defp find_open_club(memberships, next) do
    Enum.find_value(memberships, fn membership ->
      case membership.status == "approved" && next[membership.club_id] do
        {_event, stage, _rooms} when stage in [:signup, :running] -> membership.club
        _ -> nil
      end
    end)
  end
end
