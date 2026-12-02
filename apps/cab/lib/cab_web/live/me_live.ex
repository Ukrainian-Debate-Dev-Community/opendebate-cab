defmodule CabWeb.MeLive do
  @moduledoc """
  `/me` - a person's page, live. Now first: what they must do across
  every event (`Cab.Events.Inbox`) - publish a motion, submit a ballot,
  give feedback, the room they debate in; as a club's head, the draw to
  make, what the rooms still owe, a spar ready to finish - each a link
  to the event's You or Run, where the work is done. Then registration,
  invitations, clubs and schedule, feedback on them, the engine's
  figures per format (rule 0, verbatim) and the history. The events they
  sit in or run push changes, so Now follows without a reload.

  `/l/:code/hub` (`:guest`) is the same page for a personal-link guest:
  their link's events, without an account's clubs, figures, history or
  a head's work.
  """
  use CabWeb, :live_view

  alias Cab.{Accounts, Clubs, EngineApi, Invitations, Events}

  @impl true
  def mount(_params, _session, socket) do
    user = socket.assigns.current_user
    guest? = socket.assigns.live_action == :guest
    memberships = if guest?, do: [], else: Clubs.list_user_memberships(user)
    clubs = for membership <- memberships, membership.status == "approved", do: membership.club
    schedule = Events.user_schedule(user)

    if connected?(socket) do
      (Enum.map(schedule, & &1.event) ++ headed_events(memberships))
      |> Enum.uniq_by(& &1.id)
      |> Enum.each(&Events.subscribe/1)
    end

    {:ok,
     socket
     |> assign(
       guest: guest?,
       by_format: if(guest?, do: [], else: stats_by_format(user)),
       invitations: if(guest?, do: [], else: Invitations.for_user(user)),
       memberships: memberships,
       tonight: Events.next_by_club(clubs),
       schedule: schedule,
       history: if(guest?, do: [], else: Events.user_history(user)),
       feedback_on_me:
         if(guest?,
           do: guest_feedback_on_me(user, schedule),
           else: Cab.Feedback.on_me_recent(user)
         ),
       # the registration form open on the page: %{event, kind, fields, values, errors}
       registering: nil,
       page_title: if(guest?, do: gettext("Personal link"), else: gettext("My page"))
     )
     |> load_now()
     |> load_open_events()}
  end

  # ?format=bp|aus: the figures of that format
  @impl true
  def handle_params(params, _uri, socket) do
    by_format = socket.assigns.by_format
    {format, stats} = chosen_stats(by_format, params["format"])

    {:noreply,
     assign(socket,
       stats: stats,
       stats_format: format,
       stats_formats: Enum.map(by_format, &elem(&1, 0))
     )}
  end

  # an event on the schedule changed (rooms made, a motion out, a
  # ballot in): read where the user sits again
  @impl true
  def handle_info({:event_state, _uuid, _state}, socket),
    do: {:noreply, socket |> load_now() |> load_open_events()}

  def handle_info({:event_changed, _uuid}, socket),
    do: {:noreply, socket |> load_now() |> load_open_events()}

  def handle_info(_message, socket), do: {:noreply, socket}

  # Register: the club's questions open inline (prefilled with the
  # member's saved answers); a club that asks none registers at once
  @impl true
  def handle_event("open_register", %{"event" => uuid}, socket) do
    case open_event(socket, uuid) do
      nil ->
        {:noreply, socket}

      %{event: event} ->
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
    end
  end

  def handle_event("close_register", _params, socket),
    do: {:noreply, assign(socket, :registering, nil)}

  def handle_event("register", %{"event" => uuid} = params, socket) do
    case open_event(socket, uuid) do
      nil -> {:noreply, socket}
      %{event: event} -> register(socket, event, params["answers"] || %{})
    end
  end

  # cancels the user's own registration in an open event
  def handle_event("cancel_registration", %{"event" => uuid}, socket) do
    user = socket.assigns.current_user

    with %{event: event} <- open_event(socket, uuid),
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
        {:noreply,
         socket |> put_flash(:info, gettext("Registration cancelled.")) |> refresh_registrations()}
      end
    else
      {:error, message} when is_binary(message) -> {:noreply, put_flash(socket, :error, message)}
      _other -> {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  @impl true
  def render(assigns), do: CabWeb.MeHTML.show(assigns)

  defp register(socket, event, answers) do
    case Cab.Registrations.register(socket.assigns.current_user, event, answers) do
      {:ok, _participant_id} ->
        if connected?(socket), do: Events.subscribe(event)

        {:noreply,
         socket
         |> assign(:registering, nil)
         |> put_flash(:info, gettext("You are registered."))
         |> refresh_registrations()}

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

  defp refresh_registrations(socket) do
    socket
    |> assign(:schedule, Events.user_schedule(socket.assigns.current_user))
    |> load_open_events()
  end

  defp open_event(socket, uuid),
    do: Enum.find(socket.assigns.open_events, &(&1.event.uuid == uuid))

  # a guest: their link's events while they take sign-ups (they can
  # only cancel there)
  defp load_open_events(%{assigns: %{guest: true}} = socket) do
    rows =
      for %{event: event, club: club} <- socket.assigns.schedule,
          Events.stage_of(event) == :signup,
          do: %{event: %{event | club: club}, club: club, registered: true}

    assign(socket, :open_events, rows)
  end

  # the events taking sign-ups in the user's clubs, soonest first,
  # each marked when the user is in it (their schedule says so)
  defp load_open_events(socket) do
    user = socket.assigns.current_user
    mine = MapSet.new(socket.assigns.schedule, & &1.event.id)

    rows =
      for %{status: "approved", club: club} <- socket.assigns.memberships,
          event <- Events.open_for_club(club) do
        registered = MapSet.member?(mine, event.id)

        %{
          event: %{event | club: club},
          club: club,
          registered: registered,
          checked_in: registered and checked_in?(%{event | club: club}, user)
        }
      end
      |> Enum.sort_by(&(&1.event.scheduled_at || &1.event.inserted_at), DateTime)

    assign(socket, :open_events, rows)
  end

  # has the head checked the user in for this event?
  defp checked_in?(event, user) do
    case Events.state(event) do
      {:ok, %{signups: signups}} ->
        Enum.any?(signups, &(Events.own_participant?(&1, user) and Events.checked_in?(&1)))

      _error ->
        false
    end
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

  # the engine's figures per format the user has debated (Cab.Format
  # order): BP places and Australs wins never in one figure
  defp stats_by_format(user) do
    case Accounts.ensure_node_user(user) do
      %{node_user_id: id} when is_integer(id) ->
        for format <- Cab.Format.all(),
            {:ok, %{} = stats} <- [EngineApi.user_stats(id, id, format.code)],
            (get_in(stats, ["overview", "total_debates_ranked"]) || 0) > 0,
            do: {format, stats}

      _ ->
        []
    end
  end

  # the format asked for, else the one debated most
  defp chosen_stats([], _asked), do: {nil, nil}

  defp chosen_stats(by_format, asked) do
    Enum.find(by_format, fn {format, _stats} -> format.key == asked end) ||
      Enum.max_by(by_format, fn {_format, stats} -> stats["overview"]["total_debates_ranked"] end)
  end

  # Now: the seats (rooms they sit in, with feedback state) and what
  # they make the person owe or follow; a guest's link has no head's work
  defp load_now(socket) do
    socket = CabWeb.Seats.load(socket)
    %{current_user: user, seats: seats, guest: guest?} = socket.assigns
    assign(socket, :inbox, Events.inbox(user, seats, heads?: not guest?))
  end

  # the unfinished events of the clubs the person heads (Now follows them)
  defp headed_events(memberships) do
    for %{role: "head", status: "approved", club: club} <- memberships,
        event <- Events.list_for_club(club),
        is_nil(event.finished_at),
        do: event
  end
end
