defmodule CabWeb.HomeLive do
  @moduledoc """
  `/` - the home page, where people live, live. Signed in: Now first,
  when there is something to do (`Cab.Events.Inbox` - the motion, the
  ballot, feedback, the room they debate in; a head's draw, what a
  running spar owes, a spar to finish - each a link to the event's You
  or Run), then invitations to accept or decline, then Open events: the
  events open for registration, all or only spars or tournaments
  (`?show=spars|tournaments`), each with the person's part in it and one
  action - Register (the club's questions open here), Cancel, Run.
  Anonymous: a welcome and the public open events. The events a person sits
  in or runs push changes, so the page follows without a reload.

  `/l/:code/hub` (`:guest`) is a personal-link guest's home: Now and
  their link's events, the feedback on their adjudication.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events, Invitations}

  # how many open events the page shows; the rest are on /spars, /tournaments
  @shown 20
  @shows %{"spars" => "spar", "tournaments" => "tournament"}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    guest? = socket.assigns.live_action == :guest
    memberships = if user && !guest?, do: Clubs.list_user_memberships(user), else: []
    schedule = if user, do: Events.user_schedule(user), else: []

    if connected?(socket) and user do
      (Enum.map(schedule, & &1.event) ++ headed_events(memberships))
      |> Enum.uniq_by(& &1.id)
      |> Enum.each(&Events.subscribe/1)
    end

    {:ok,
     socket
     |> assign(
       guest: guest?,
       memberships: memberships,
       schedule: schedule,
       invitations: if(user && !guest?, do: Invitations.for_user(user), else: []),
       feedback_on_me: if(guest?, do: guest_feedback_on_me(user, schedule), else: []),
       # the registration form open on the page: %{event, kind, fields, values, errors}
       registering: nil,
       show: "all",
       page_title: if(guest?, do: gettext("Personal link"), else: gettext("Home"))
     )
     |> load_now()}
  end

  # the filter of Open events: all, spars or tournaments
  @impl true
  def handle_params(params, _uri, socket) do
    show = if Map.has_key?(@shows, params["show"]), do: params["show"], else: "all"
    {:noreply, socket |> assign(:show, show) |> load_events()}
  end

  # an event the person sits in or runs changed: read Now and the events again
  @impl true
  def handle_info({:event_state, _uuid, _state}, socket),
    do: {:noreply, socket |> load_now() |> load_events()}

  def handle_info({:event_changed, _uuid}, socket),
    do: {:noreply, socket |> load_now() |> load_events()}

  def handle_info(_message, socket), do: {:noreply, socket}

  # Register, Cancel: CabWeb.EventRows, on the rows of Open events
  @impl true
  def handle_event(name, params, socket),
    do: CabWeb.EventRows.handle_event(name, params, socket, socket.assigns.events, &refresh/1)

  @impl true
  def render(assigns), do: CabWeb.HomeHTML.index(assigns)

  defp refresh(socket) do
    user = socket.assigns.current_user

    socket
    |> assign(:schedule, Events.user_schedule(user))
    |> load_now()
    |> load_events()
  end

  # Now: the seats (rooms they sit in, with feedback state) and what
  # they make the person owe or follow; a guest's link has no head's work
  defp load_now(%{assigns: %{current_user: nil}} = socket),
    do: assign(socket, seats: [], inbox: [])

  defp load_now(socket) do
    socket = CabWeb.Seats.load(socket)
    %{current_user: user, seats: seats, guest: guest?} = socket.assigns
    assign(socket, :inbox, Events.inbox(user, seats, heads?: not guest?))
  end

  # Open events: open for registration, the soonest first; each row says
  # the person's part and what they can do. A guest sees their link's events.
  defp load_events(%{assigns: %{guest: true}} = socket) do
    rows =
      for %{event: event, club: club} <- socket.assigns.schedule do
        event = %{event | club: club}
        status = Events.status(event)

        %{
          event: event,
          club: club,
          status: status,
          registered: true,
          checked_in: false,
          head: false,
          registerable: false,
          cancellable: status in [:open, :full]
        }
      end

    assign(socket, :events, rows)
  end

  defp load_events(socket) do
    %{current_user: user, schedule: schedule, memberships: memberships, show: show} =
      socket.assigns

    rows =
      case Events.list(user, %{"kind" => @shows[show], "status" => "open", "limit" => "100"}) do
        {:ok, events} ->
          events
          |> Enum.sort_by(&date/1)
          |> Enum.take(@shown)
          |> CabWeb.EventRows.rows(user, schedule, memberships)

        _error ->
          []
      end

    assign(socket, :events, rows)
  end

  defp date(event),
    do: DateTime.to_unix(event.scheduled_at || event.inserted_at || DateTime.utc_now())

  # the unfinished events of the clubs the person heads (Now follows them)
  defp headed_events(memberships) do
    for %{role: "head", status: "approved", club: club} <- memberships,
        event <- Events.list_for_club(club),
        is_nil(event.finished_at),
        do: event
  end

  # a guest who adjudicated: the feedback on them in their finished
  # link events, anonymous, as My page shows an account's
  defp guest_feedback_on_me(user, schedule) do
    for %{event: event, club: club} <- schedule,
        event.finished_at != nil,
        event = %{event | club: club},
        {:ok, state} <- [Events.state(event)],
        entries = Cab.Feedback.on_adjudicator(event, state, user),
        entries != [] do
      %{
        event: event,
        state: state,
        entries: entries,
        average: Cab.Feedback.my_average(event, state, user)
      }
    end
  end
end
