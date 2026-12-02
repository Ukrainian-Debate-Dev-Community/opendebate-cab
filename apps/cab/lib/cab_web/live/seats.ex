defmodule CabWeb.Seats do
  @moduledoc """
  A participant's seats in running spars and what they do there - the
  chair publishes the motion and submits the ballot, a speaker's team
  sends feedback on the adjudicator. The work is done on a spar's You
  (`CabWeb.SeatLive`: that spar's seats, `:seat_spar` its id); My page
  reads every seat for its Now (`Cab.Events.Inbox`).

  The LiveView keeps `:seats`, `:ballot_drafts` (a refused ballot's
  typed rows and message, per room id) and `:feedback_drafts` (a refused
  feedback's values and errors, per room id); `handle_event/3` answers
  publish_motion, submit_ballot and send_feedback.
  """
  use Gettext, backend: CabWeb.Gettext

  import Phoenix.Component, only: [assign: 3, update: 3]
  import Phoenix.LiveView, only: [put_flash: 3]

  alias Cab.Events

  # the chair publishes (or updates) their room's motion; a first
  # publish starts 15 minutes of prep
  def handle_event("publish_motion", %{"event" => uuid, "room" => room} = params, socket) do
    with {room_id, ""} <- Integer.parse(room),
         %{} = seat <- chair_seat(socket.assigns.seats, uuid, room_id),
         {:ok, _} <-
           Events.set_room_motion(
             socket.assigns.current_user,
             seat.event,
             room_id,
             params["motion_text"],
             motion_attrs(params)
           ) do
      first? = is_nil(seat.room["Motion"])

      if first?,
        do:
          Events.set_prep_until(
            seat.event,
            room_id,
            DateTime.add(DateTime.utc_now(), 15, :minute)
          )

      {:noreply,
       socket
       |> put_flash(
         :info,
         if(first?, do: gettext("Motion published."), else: gettext("Motion updated."))
       )
       |> load()}
    else
      {:error, message} when is_binary(message) -> {:noreply, put_flash(socket, :error, message)}
      _other -> {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  # the chair's ballot, inline: ranks derive from the totals; a refused
  # one keeps what was typed, with the message
  def handle_event("submit_ballot", %{"event" => uuid, "room" => room} = params, socket) do
    with {room_id, ""} <- Integer.parse(room),
         %{} = seat <- chair_seat(socket.assigns.seats, uuid, room_id) do
      scores = CabWeb.BallotForm.scores_from_params(params["ballot"], Cab.Format.of(seat.event))

      case Events.submit_ballot(socket.assigns.current_user, seat.event, room_id, scores) do
        :ok ->
          {:noreply,
           socket
           |> update(:ballot_drafts, &Map.delete(&1, room_id))
           |> put_flash(:info, gettext("Ballot submitted."))
           |> load()}

        {:error, :forbidden} ->
          {:noreply,
           put_flash(socket, :error, gettext("This ballot is the club head's to edit now."))}

        {:error, %{scores: message}} ->
          {:noreply,
           update(socket, :ballot_drafts, &Map.put(&1, room_id, {params["ballot"], message}))}

        {:error, message} when is_binary(message) ->
          {:noreply,
           update(socket, :ballot_drafts, &Map.put(&1, room_id, {params["ballot"], message}))}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  # a speaker's team sends its feedback on the room's adjudicator, once
  # the ballot is in; a refused one keeps what was typed
  def handle_event("send_feedback", %{"event" => uuid, "room" => room} = params, socket) do
    with {room_id, ""} <- Integer.parse(room),
         %{} = seat <- speaker_seat(socket.assigns.seats, uuid, room_id) do
      attrs = Map.take(params, ~w(accuracy reasoning discussion))

      case Cab.Feedback.submit(socket.assigns.current_user, seat.event, room_id, attrs) do
        :ok ->
          {:noreply,
           socket
           |> update(:feedback_drafts, &Map.delete(&1, room_id))
           |> put_flash(:info, gettext("Feedback sent."))
           |> load()}

        {:error, %{} = errors} ->
          {:noreply,
           update(socket, :feedback_drafts, &Map.put(&1, room_id, {attrs, field_errors(errors)}))}

        {:error, :conflict, message} ->
          {:noreply, socket |> put_flash(:error, message) |> load()}

        {:error, message} when is_binary(message) ->
          {:noreply, put_flash(socket, :error, message)}

        _other ->
          {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
      end
    else
      _ -> {:noreply, put_flash(socket, :error, gettext("that did not work — try again"))}
    end
  end

  # each seat with its feedback: nil (not a speaker, or not open yet),
  # :open, or {:sent, entry}; the engine is read once per event
  def load(socket) do
    seats =
      socket.assigns.current_user
      |> Events.user_seats()
      |> only(socket.assigns[:seat_spar])

    sent =
      seats
      |> Enum.filter(&(&1.role == :speaker and Cab.Feedback.open?(&1.event, &1.room)))
      |> Enum.uniq_by(& &1.event.id)
      |> Map.new(&{&1.event.id, Cab.Feedback.all(&1.event)})

    assign(socket, :seats, Enum.map(seats, &Map.put(&1, :feedback, seat_feedback(&1, sent))))
  end

  defp seat_feedback(%{role: :speaker} = seat, sent) do
    case Map.fetch(sent, seat.event.id) do
      {:ok, feedback} ->
        case Cab.Feedback.sent_by(feedback, seat.room, seat.room_team) do
          nil -> :open
          entry -> {:sent, entry}
        end

      :error ->
        nil
    end
  end

  defp seat_feedback(_seat, _sent), do: nil

  defp speaker_seat(seats, uuid, room_id) do
    Enum.find(
      seats,
      &(&1.role == :speaker and &1.event.uuid == uuid and &1.room["id"] == room_id)
    )
  end

  defp only(seats, nil), do: seats
  defp only(seats, event_id), do: Enum.filter(seats, &(&1.event.id == event_id))

  defp field_errors(errors) do
    for {key, message} <- errors, key in ~w(accuracy reasoning discussion), into: %{} do
      {String.to_existing_atom(key), message}
    end
  end

  defp chair_seat(seats, uuid, room_id) do
    Enum.find(
      seats,
      &(&1.role == :chair and &1.event.uuid == uuid and &1.room["id"] == room_id)
    )
  end

  defp motion_attrs(params) do
    for key <- ~w(infoslide keyword),
        value = String.trim(params[key] || ""),
        value != "",
        into: %{},
        do: {String.to_existing_atom(key), value}
  end
end
