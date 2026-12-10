defmodule CabWeb.EventRows do
  @moduledoc """
  Events as the home page and the Spars and Tournaments lists show them:
  one row per event with the person's part in it and one action -
  Register (the club's questions open on the page), Cancel, Run.

    * `rows/3` builds the rows (`%{event, club, status, registered,
      checked_in, head, registerable, cancellable}`)
    * `events_table/1` draws them
    * `handle_event/5` answers open_register, close_register, register
      and cancel_registration for a LiveView that keeps `:registering`

  Anyone signed in with an account may register for any open event
  they can see - a member with the member questions, anyone else with
  the club's guest questions (`Cab.Registrations.form_for/2`).
  """
  use CabWeb, :html

  import Ui.FormComponents,
    only: [
      answer_name: 1,
      block_type: 1,
      field_label: 1,
      input_type: 1,
      placeholder: 1,
      prompt: 1
    ]

  alias Cab.Events

  @doc """
  The rows for `events` (each with `:status` and its club, as
  `Cab.Events.list/2` gives them) as `user` sees them: `schedule` is
  their sign-ups (`Cab.Events.user_schedule/1`), `memberships` the clubs
  they belong to (a head runs their club's events).
  """
  def rows(events, user, schedule, memberships) do
    mine = MapSet.new(schedule, & &1.event.id)

    heads =
      for %{status: "approved", role: "head", club_id: id} <- memberships,
          into: MapSet.new(),
          do: id

    for event <- events do
      registered = MapSet.member?(mine, event.id)
      signup? = event.status in [:open, :full]

      %{
        event: event,
        club: event.club,
        status: event.status,
        registered: registered,
        checked_in: registered and signup? and checked_in?(event, user),
        head: MapSet.member?(heads, event.club_id),
        registerable: account?(user) and event.status == :open and not registered,
        cancellable: registered and signup?
      }
    end
  end

  defp account?(nil), do: false
  defp account?(user), do: not Map.get(user, :guest, false)

  # has the head checked the person in for this event?
  defp checked_in?(event, user) do
    case Events.state(event) do
      {:ok, %{signups: signups}} ->
        Enum.any?(signups, &(Events.own_participant?(&1, user) and Events.checked_in?(&1)))

      _error ->
        false
    end
  end

  @doc """
  Register, Cancel: `rows` are the rows on the page (the event is taken
  from them, so only what the page offers can be acted on); `refresh`
  re-reads the page after a change.
  """
  def handle_event("open_register", %{"event" => uuid}, socket, rows, refresh) do
    case find(rows, uuid) do
      %{registerable: true, event: event} ->
        {kind, fields, values} =
          Cab.Registrations.form_for(event.club, socket.assigns.current_user)

        if fields == [],
          do: register(socket, event, %{}, refresh),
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

  def handle_event("close_register", _params, socket, _rows, _refresh),
    do: {:noreply, assign(socket, :registering, nil)}

  def handle_event("register", %{"event" => uuid} = params, socket, rows, refresh) do
    case find(rows, uuid) do
      %{registerable: true, event: event} ->
        register(socket, event, params["answers"] || %{}, refresh)

      _other ->
        {:noreply, socket}
    end
  end

  # the person's own registration, while sign-ups are open
  def handle_event("cancel_registration", %{"event" => uuid}, socket, rows, refresh) do
    user = socket.assigns.current_user

    with %{cancellable: true, event: event} <- find(rows, uuid),
         {:ok, state} <- Events.state(event),
         %{"id" => participant_id} <-
           Enum.find(state.signups, &Events.own_participant?(&1, user)),
         :ok <- Events.remove_signup(user, event, participant_id) do
      if Map.get(user, :guest, false) do
        # a guest's link went with their place: back to the club
        {:noreply,
         socket
         |> Phoenix.LiveView.put_flash(:info, gettext("Registration cancelled."))
         |> Phoenix.LiveView.redirect(to: ~p"/c/#{event.club.uuid}")}
      else
        {:noreply,
         socket
         |> Phoenix.LiveView.put_flash(:info, gettext("Registration cancelled."))
         |> refresh.()}
      end
    else
      {:error, message} when is_binary(message) ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, message)}

      _other ->
        {:noreply,
         Phoenix.LiveView.put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  defp find(rows, uuid), do: Enum.find(rows, &(&1.event.uuid == uuid))

  defp register(socket, event, answers, refresh) do
    case Cab.Registrations.register(socket.assigns.current_user, event, answers) do
      {:ok, _participant_id} ->
        if Phoenix.LiveView.connected?(socket), do: Events.subscribe(event)

        {:noreply,
         socket
         |> assign(:registering, nil)
         |> Phoenix.LiveView.put_flash(:info, gettext("You are registered."))
         |> refresh.()}

      {:error, {:answers, codes}} ->
        registering = socket.assigns.registering
        errors = Ui.FormComponents.answer_errors(registering.fields, codes)
        {:noreply, assign(socket, :registering, %{registering | values: answers, errors: errors})}

      {:error, :conflict, message} ->
        {:noreply,
         socket |> assign(:registering, nil) |> Phoenix.LiveView.put_flash(:error, message)}

      {:error, message} when is_binary(message) ->
        {:noreply, Phoenix.LiveView.put_flash(socket, :error, message)}

      _other ->
        {:noreply,
         Phoenix.LiveView.put_flash(
           socket,
           :error,
           gettext("registration is unavailable right now")
         )}
    end
  end

  # an event's status, as the rows write it
  defp status_words(:open), do: gettext("registration open")
  defp status_words(:full), do: gettext("registration full")
  defp status_words(:closed), do: gettext("registration closed")
  defp status_words(:running), do: gettext("running")
  defp status_words(:finished), do: gettext("finished")

  # the person's part in it, if any
  defp part_words(%{head: true}), do: gettext("you run it")
  defp part_words(%{registered: true, checked_in: true}), do: gettext("you are checked in")
  defp part_words(%{registered: true}), do: gettext("you are registered")
  defp part_words(_row), do: nil

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :rows, :list, required: true
  attr :empty, :string, required: true
  attr :more, :string, default: nil, doc: "a link to the whole list"
  attr :more_label, :string, default: nil
  slot :filter, doc: "above the rows: the section's filters"

  @doc "A section of events: name and club, when, status and the person's part, one action."
  def events_table(assigns) do
    ~H"""
    <.section id={@id} title={@title}>
      <div :if={@filter != []} class="pad">{render_slot(@filter)}</div>
      <.table id={@id <> "-list"} rows={@rows} empty={@empty}>
        <:col :let={row} label={gettext("Event")}>
          <.link navigate={event_path(row.event)}>{row.event.name || row.club.name}</.link>
          <.sub>
            {row.club.name} · {format_name(Cab.Format.of(row.event).key)}
            <span :if={row.event.rated == "yes"}>&middot; {gettext("rated")}</span>
            <span :if={row.event.scheduled_at}>
              · <.local_time at={row.event.scheduled_at} as={:short} />
            </span>
          </.sub>
        </:col>
        <:col :let={row} label={gettext("Status")}>
          {status_words(row.status)}
          <.sub :if={part_words(row)}>{part_words(row)}</.sub>
        </:col>
        <:col :let={row}>
          <.link :if={row.head} navigate={event_run_path(row.event)} class="btn-quiet btn-sm">
            {gettext("Run")}
          </.link>
          <button
            :if={row.registerable}
            type="button"
            class="btn-go btn-sm"
            phx-click="open_register"
            phx-value-event={row.event.uuid}
            id={"register-" <> row.event.uuid}
          >
            {gettext("Register")}
          </button>
          <button
            :if={row.cancellable}
            type="button"
            class="btn-quiet btn-sm quiet"
            phx-click="cancel_registration"
            phx-value-event={row.event.uuid}
            data-confirm={gettext("Cancel your registration?")}
          >
            {gettext("Cancel")}
          </button>
        </:col>
      </.table>
      <div :if={@more} class="pad">
        <.link navigate={@more} class="more">{@more_label}</.link>
      </div>
    </.section>
    """
  end

  attr :registering, :map, required: true
  attr :id, :string, default: "register-form"

  @doc "The club's questions, open on the page while the person registers."
  def register_form(assigns) do
    ~H"""
    <.form_for
      id={@id}
      remember={"club:" <> @registering.event.club.uuid}
      action={~p"/c/#{@registering.event.club.uuid}/register"}
      submit_event="register"
      hidden={[{"event", @registering.event.uuid}]}
      title={
        gettext("Register for %{event}",
          event: @registering.event.name || @registering.event.club.name
        )
      }
      description={
        if @registering.kind == :member,
          do:
            gettext(
              "Your saved answers are filled in. Changes here are for this spar only; your defaults change on My page."
            ),
          else: gettext("You register with your account; one registration per spar.")
      }
      errors={@registering.errors}
    >
      <:block
        :for={field <- @registering.fields}
        name={answer_name(field)}
        type={block_type(field)}
        label={field_label(field)}
        required={field["required"]}
        hint={field["hint"]}
        options={field["options"]}
        value={@registering.values[field["id"]]}
        input={input_type(field)}
        placeholder={placeholder(field)}
        prompt={prompt(field)}
        maxlength={Core.Forms.max_length(field)}
      />
      <:submit note={
        gettext(
          "You appear in this spar's list right away; the club head seats you as a speaker or the adjudicator."
        )
      }>
        {gettext("Register")}
      </:submit>
    </.form_for>
    """
  end
end
