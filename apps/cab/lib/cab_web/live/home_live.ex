defmodule CabWeb.HomeLive do
  @moduledoc """
  `/` - the home page, where people live, live. Signed in: Now first,
  when there is something to do (`Cab.Events.Inbox` - the motion, the
  ballot, feedback, the room they debate in; a head's draw, what a
  running spar owes, a spar to finish - each a link to the event's You
  or Run), then invitations to accept or decline, then the events in two
  columns, spars and tournaments: each with the person's part in it and
  one action - Register (the club's questions open here), Cancel, Run.
  Anonymous: a welcome and the public events. The events a person sits
  in or runs push changes, so the page follows without a reload.

  `/l/:code/hub` (`:guest`) is a personal-link guest's home: Now and
  their link's events, the feedback on their adjudication.
  """
  use CabWeb, :live_view

  alias Cab.{Clubs, Events, Invitations}

  # how many events a column shows
  @column 10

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
       page_title: if(guest?, do: gettext("Personal link"), else: gettext("Home"))
     )
     |> load_now()
     |> load_columns()}
  end

  # an event the person sits in or runs changed: read Now and the columns again
  @impl true
  def handle_info({:event_state, _uuid, _state}, socket),
    do: {:noreply, socket |> load_now() |> load_columns()}

  def handle_info({:event_changed, _uuid}, socket),
    do: {:noreply, socket |> load_now() |> load_columns()}

  def handle_info(_message, socket), do: {:noreply, socket}

  # Register: the club's questions open here (prefilled with the
  # member's saved answers); a club that asks none registers at once
  @impl true
  def handle_event("open_register", %{"event" => uuid}, socket) do
    case row(socket, uuid) do
      %{registerable: true, event: event} ->
        {kind, fields, values} =
          Cab.Registrations.form_for(event.club, socket.assigns.current_user)

        if fields == [],
          do: register(socket, event, %{}),
          else:
            {:noreply,
             assign(socket, :registering, %{
               event: event,
               kind: kind,
               fields: fields,
               values: values,
               errors: %{}
             })}

      _other ->
        {:noreply, socket}
    end
  end

  def handle_event("close_register", _params, socket),
    do: {:noreply, assign(socket, :registering, nil)}

  def handle_event("register", %{"event" => uuid} = params, socket) do
    case row(socket, uuid) do
      %{registerable: true, event: event} -> register(socket, event, params["answers"] || %{})
      _other -> {:noreply, socket}
    end
  end

  # cancels the person's own registration while sign-ups are open
  def handle_event("cancel_registration", %{"event" => uuid}, socket) do
    user = socket.assigns.current_user

    with %{registered: true, event: event} <- row(socket, uuid),
         {:ok, state} <- Events.state(event),
         %{"id" => participant_id} <-
           Enum.find(state.signups, &Events.own_participant?(&1, user)),
         :ok <- Events.remove_signup(user, event, participant_id) do
      if socket.assigns.guest do
        # the guest's link went with their place: back to the club
        {:noreply,
         socket
         |> put_flash(:info, gettext("Registration cancelled."))
         |> redirect(to: ~p"/c/#{event.club.uuid}")}
      else
        {:noreply, socket |> put_flash(:info, gettext("Registration cancelled.")) |> refresh()}
      end
    else
      {:error, message} when is_binary(message) -> {:noreply, put_flash(socket, :error, message)}
      _other -> {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  @impl true
  def render(assigns), do: CabWeb.HomeHTML.index(assigns)

  defp register(socket, event, answers) do
    case Cab.Registrations.register(socket.assigns.current_user, event, answers) do
      {:ok, _participant_id} ->
        if connected?(socket), do: Events.subscribe(event)

        {:noreply,
         socket
         |> assign(:registering, nil)
         |> put_flash(:info, gettext("You are registered."))
         |> refresh()}

      {:error, {:answers, codes}} ->
        registering = socket.assigns.registering
        errors = Ui.FormComponents.answer_errors(registering.fields, codes)
        {:noreply, assign(socket, :registering, %{registering | values: answers, errors: errors})}

      {:error, :conflict, message} ->
        {:noreply, socket |> assign(:registering, nil) |> put_flash(:error, message)}

      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, message)}

      _other ->
        {:noreply, put_flash(socket, :error, gettext("registration is unavailable right now"))}
    end
  end

  defp refresh(socket) do
    user = socket.assigns.current_user

    socket
    |> assign(:schedule, Events.user_schedule(user))
    |> load_now()
    |> load_columns()
  end

  defp row(socket, uuid), do: Enum.find(socket.assigns.spars, &(&1.event.uuid == uuid))

  # Now: the seats (rooms they sit in, with feedback state) and what
  # they make the person owe or follow; a guest's link has no head's work
  defp load_now(%{assigns: %{current_user: nil}} = socket),
    do: assign(socket, seats: [], inbox: [])

  defp load_now(socket) do
    socket = CabWeb.Seats.load(socket)
    %{current_user: user, seats: seats, guest: guest?} = socket.assigns
    assign(socket, :inbox, Events.inbox(user, seats, heads?: not guest?))
  end

  # the two columns: the events still to come or running, running first,
  # then the soonest; each row says the person's part and what they can do
  defp load_columns(%{assigns: %{guest: true}} = socket) do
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

    assign(socket, spars: rows, tournaments: [])
  end

  defp load_columns(socket) do
    %{current_user: user, schedule: schedule, memberships: memberships} = socket.assigns
    mine = MapSet.new(schedule, & &1.event.id)

    member_of =
      for %{status: "approved", club_id: id} <- memberships, into: MapSet.new(), do: id

    heads =
      for %{status: "approved", role: "head", club_id: id} <- memberships,
          into: MapSet.new(),
          do: id

    column = fn kind ->
      case Events.list(user, %{"kind" => kind, "limit" => "60"}) do
        {:ok, events} ->
          events
          |> Enum.reject(&(&1.status == :finished))
          |> Enum.sort_by(&{&1.status != :running, date(&1)})
          |> Enum.take(@column)
          |> Enum.map(&row(&1, user, mine, member_of, heads))

        _error ->
          []
      end
    end

    assign(socket, spars: column.("spar"), tournaments: column.("tournament"))
  end

  defp row(event, user, mine, member_of, heads) do
    registered = MapSet.member?(mine, event.id)
    signup? = event.status in [:open, :full]

    %{
      event: event,
      club: event.club,
      status: event.status,
      registered: registered,
      checked_in: registered and signup? and checked_in?(event, user),
      head: MapSet.member?(heads, event.club_id),
      registerable:
        user != nil and event.status == :open and not registered and
          MapSet.member?(member_of, event.club_id),
      cancellable: registered and signup?
    }
  end

  defp date(event),
    do: DateTime.to_unix(event.scheduled_at || event.inserted_at || DateTime.utc_now())

  # has the head checked the person in for this event?
  defp checked_in?(event, user) do
    case Events.state(event) do
      {:ok, %{signups: signups}} ->
        Enum.any?(signups, &(Events.own_participant?(&1, user) and Events.checked_in?(&1)))

      _error ->
        false
    end
  end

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
