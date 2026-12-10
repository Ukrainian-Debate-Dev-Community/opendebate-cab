defmodule CabWeb.SeatLive do
  @moduledoc """
  `/events/:event_uuid/you` - a spar's You tab, live: the viewer's part
  in this spar. Registered: whether the head checked them in. Seated:
  the room, the draw, the motion and its prep; the chair publishes the
  motion and submits the ballot, a speaker's team sends feedback
  (`CabWeb.Seats`, shared with My page). An account or a guest's link -
  the page a personal link opens.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events}

  on_mount {CabWeb.LiveScope, :signed_in}

  @impl true
  def mount(_params, _session, socket) do
    %{club: club, spar: spar, club_role: club_role} = socket.assigns
    event = %{spar | club: club}
    if connected?(socket), do: Events.subscribe(event)

    {:ok,
     socket
     |> assign(:event, event)
     |> assign(:seat_spar, event.id)
     |> assign(:run, Clubs.covers?(club_role, :owner))
     |> assign(ballot_drafts: %{}, feedback_drafts: %{})
     |> load()}
  end

  @impl true
  def handle_event(name, params, socket),
    do: CabWeb.Seats.handle_event(name, params, socket)

  @impl true
  def handle_info({:event_state, _uuid, _state}, socket), do: {:noreply, load(socket)}
  def handle_info({:event_changed, _uuid}, socket), do: {:noreply, load(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns), do: CabWeb.SeatHTML.show(assigns)

  defp load(socket) do
    %{event: event, club: club, current_user: user} = socket.assigns

    # the finish arrives as a broadcast: read the row again
    event = %{Events.get_by_uuid(event.uuid) | club: club}

    case Events.state(event) do
      {:ok, state} ->
        my_signup = Enum.find(state.signups, &Events.own_participant?(&1, user))

        socket
        |> assign(:event, event)
        |> assign(:state, state)
        |> assign(:my_signup, my_signup)
        |> assign(:checked_in, my_signup != nil and Events.checked_in?(my_signup))
        |> CabWeb.Seats.load()
        |> assign(:page_title, "#{gettext("You")} — #{state.engine_event["name"]}")

      {:error, _message} ->
        socket
        |> put_flash(:error, gettext("This event is unavailable right now."))
        |> redirect(to: ~p"/c/#{club.uuid}")
    end
  end
end
