defmodule Cab.Events.Lifecycle do
  @moduledoc """
  An event's lifecycle: open, schedule and limit, close and reopen
  sign-ups, start, cancel, finish and reopen, and the facts cab
  records on the row.
  """

  import Ecto.Query

  require Logger
  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts.User
  alias Cab.Clubs.Club
  alias Cab.EngineApi
  alias Cab.Repo
  alias Cab.Events.{Draw, Event, Live, Rooms, Support}

  @doc """
  Opens an event: a one-round event in the club's engine organisation,
  ready for sign-ups, plus the gateway row. Motions are NOT set here -
  each room's judge sets their own room's motion once rooms are made.
  `scheduled_at` is the optional planned start (UTC) - see
  `parse_schedule/2` for the form's date/time pair; `max_participants`
  the optional limit on sign-ups (`parse_participant_limit/1`);
  `format` the debate format (a Cab.Format key, BP by default);
  `settings` how it runs: `:rated` (true asks a platform admin to rate
  it - the engine's is_ranked waits for the approval) and `:guests`
  (guests may register; never in a rated event). By default unrated,
  guests welcome.
  """
  def open(
        %User{} = head,
        %Club{} = club,
        name,
        scheduled_at \\ nil,
        max_participants \\ nil,
        format \\ "bp",
        settings \\ %{}
      ) do
    with {:ok, name} <- check_name(name),
         name = name || "Event #{Date.utc_today()}",
         {:ok, actor} <- Support.owner_actor(head, club),
         {:ok, engine_event} <- EngineApi.create_event(actor, club.engine_organisation_id, name),
         {:ok, round} <- EngineApi.create_round(actor, engine_event["id"], "Club round", 1) do
      %Event{
        club_id: club.id,
        opened_by_user_id: head.id,
        engine_event_id: engine_event["id"],
        engine_round_id: round["id"],
        name: engine_event["name"] || name,
        scheduled_at: scheduled_at,
        max_participants: max_participants,
        format: format,
        rated: if(settings[:rated], do: "requested", else: "no"),
        guests: Map.get(settings, :guests, true)
      }
      |> Event.changeset()
      |> Repo.insert()
      |> with_short_link()
      |> with_feedback_form(club)
    end
  end

  @doc """
  The head lets guests register, or stops new ones (those already in
  stay). A rated event, or one asking to be, takes no guests:
  `{:error, message}`.
  """
  def set_guests(%Event{} = event, guests?) when is_boolean(guests?) do
    if guests? and Event.rated?(event) do
      {:error, dgettext("errors", "This event is rated: only people who sign in take part.")}
    else
      event |> Event.guests_changeset(guests?) |> Repo.update() |> Support.notify(event)
    end
  end

  @doc "Events whose heads asked for them to be rated, the oldest request first."
  def rated_requests do
    Repo.all(
      from e in Event,
        join: c in assoc(e, :club),
        where: e.rated == "requested" and is_nil(c.archived_at),
        order_by: [asc: e.inserted_at, asc: e.id],
        preload: [club: c]
    )
  end

  @doc """
  A platform admin rates an event that asked to be: the engine's
  is_ranked is set first, then cab's row says yes. `{:error, message}`
  when the engine refuses, or `{:error, :not_requested}`.
  """
  def approve_rated(%User{} = admin, %Event{rated: "requested"} = event) do
    with {:ok, actor} <- Support.actor_for(admin),
         {:ok, _engine_event} <- EngineApi.rate_event(actor, event.engine_event_id, true) do
      event |> Event.rated_changeset("yes") |> Repo.update()
    end
  end

  def approve_rated(_admin, _event), do: {:error, :not_requested}

  @doc """
  A platform admin declines a request: the event stays unrated (guests
  stay off until the head opens them again). The engine was never told.
  """
  def decline_rated(%Event{rated: "requested"} = event),
    do: event |> Event.rated_changeset("no") |> Repo.update()

  def decline_rated(_event), do: {:error, :not_requested}

  @doc """
  A typed event name, cleaned: `{:ok, name}`, `{:ok, nil}` when
  nothing visible is typed (`open/5` names the event after the
  date), or `{:error, message}`.
  """
  def check_name(name), do: Cab.Text.check(name, max: Rooms.max_lengths().name)

  # the event's short link exists from the start (shared, printed)
  defp with_short_link({:ok, event} = result) do
    {:ok, _link} = Cab.ShortLinks.link(event)
    result
  end

  defp with_short_link(error), do: error

  # the club-night feedback form goes onto the new event; should the
  # engine refuse now, it is added when feedback is first needed
  defp with_feedback_form({:ok, event}, club) do
    case Cab.Feedback.ensure_form(%{event | club: club}) do
      :ok -> :ok
      error -> Logger.warning("feedback form not set for #{event.uuid}: #{inspect(error)}")
    end

    {:ok, event}
  end

  defp with_feedback_form(error, _club), do: error

  @doc """
  Parses the schedule form's optional date ("YYYY-MM-DD") and time
  ("HH:MM") as a wall clock in `zone` (`Cab.TimeZones`; the API's are
  UTC) into a `scheduled_at` UTC datetime. No date -> `{:ok, nil}` (a
  time alone is ignored); malformed input -> `{:error, message}`.
  """
  def parse_schedule(date, time, zone \\ "Etc/UTC") do
    case Support.presence(date) do
      nil ->
        {:ok, nil}

      date_string ->
        with {:ok, date} <- parse_date(date_string),
             {:ok, time} <- parse_time(Support.presence(time)) do
          {:ok, Cab.TimeZones.to_utc(NaiveDateTime.new!(date, time), zone)}
        end
    end
  end

  @doc """
  Parses a form's participant limit: blank -> `{:ok, nil}` (no limit),
  a whole number above zero -> `{:ok, number}`, anything else ->
  `{:error, message}`.
  """
  def parse_participant_limit(limit) when limit in [nil, ""], do: {:ok, nil}
  def parse_participant_limit(limit) when is_integer(limit) and limit > 0, do: {:ok, limit}

  def parse_participant_limit(limit) when is_binary(limit) do
    case {String.trim(limit), Integer.parse(String.trim(limit))} do
      {"", _} -> {:ok, nil}
      {_, {number, ""}} -> parse_participant_limit(number)
      _ -> parse_participant_limit(:invalid)
    end
  end

  def parse_participant_limit(_limit),
    do:
      {:error,
       dgettext(
         "errors",
         "The participant limit is a whole number above zero, or empty for none."
       )}

  @doc """
  The head sets the participant limit (or clears it with `nil`) while
  sign-ups are open, never below the people already signed up. Records
  the engine's
  sign-up count on the row too. Returns `{:ok, event}`,
  `{:error, :conflict, message}` or `{:error, message}`.
  """
  def set_max_participants(%Event{} = event, limit) do
    result =
      with {:ok, limit} <- parse_participant_limit(limit),
           {:ok, state} <- Live.state(event),
           :ok <- Support.require_stage(state, :signup),
           :ok <- require_room_for(limit, length(state.signups)) do
        Repo.transaction(fn ->
          locked = Repo.one!(from s in Event, where: s.id == ^event.id, lock: "FOR UPDATE")

          locked
          |> Event.limit_changeset(limit)
          |> Ecto.Changeset.change(signups_count: length(state.signups))
          |> Repo.update()
          |> case do
            {:ok, saved} -> saved
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end)
      end

    Support.notify(result, event)
  end

  @doc """
  Moves the planned start (`parse_schedule/3`; nil clears it): only
  before the event starts, sign-ups or not - members see the new
  time on the club page. Returns `{:ok, event}` or
  `{:error, :conflict, message}`.
  """
  def reschedule(%Event{} = event, scheduled_at) do
    result =
      with {:ok, state} <- Live.state(event) do
        case state.stage do
          stage when stage in [:signup, :closed] ->
            event
            |> Ecto.Changeset.change(scheduled_at: scheduled_at)
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "The start time can only change before the event starts.")}
        end
      end

    Support.notify(result, event)
  end

  defp require_room_for(limit, count) when is_integer(limit) and limit < count,
    do:
      {:error,
       dngettext(
         "errors",
         "%{count} person is already signed up: the limit cannot be lower.",
         "%{count} people are already signed up: the limit cannot be lower.",
         count
       )}

  defp require_room_for(_limit, _count), do: :ok

  defp parse_date(string) do
    case Date.from_iso8601(string) do
      {:ok, date} -> {:ok, date}
      _ -> {:error, dgettext("errors", "Enter the date as YYYY-MM-DD.")}
    end
  end

  defp parse_time(nil), do: {:ok, ~T[00:00:00]}
  # a time picker may add seconds ("HH:MM:SS")
  defp parse_time(string) do
    case Time.from_iso8601(if String.length(string) <= 5, do: string <> ":00", else: string) do
      {:ok, time} -> {:ok, time}
      _ -> {:error, dgettext("errors", "Enter the time as HH:MM.")}
    end
  end

  @doc """
  The head explicitly closes sign-ups (flow-2's "sign-ups close" edge):
  only possible while `:signup`; rooms are then composed from the
  final attendance. Returns `{:ok, event}` or
  `{:error, :conflict, message}` - the 409 gate.
  """
  def close_signups(%Event{} = event) do
    result =
      with {:ok, state} <- Live.state(event) do
        case state.stage do
          :signup ->
            event
            |> Ecto.Changeset.change(signups_closed_at: DateTime.utc_now(:second))
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "Registration can only be closed while it is open.")}
        end
      end

    Support.notify(result, event)
  end

  @doc """
  REOPEN REGISTRATION (M9): from a running event whose rooms are
  still all pending - the rooms (and their temporary teams) are
  deleted and the public window opens again.
  """
  def reopen_registration(%User{} = head, %Event{} = event) do
    with {:ok, _count} <- Draw.delete_rooms(head, event),
         {:ok, reopened} <- reopen_signups(event) do
      {:ok, reopened}
    end
  end

  @doc """
  START THE SPAR (M9): one gold action - closes public registration
  and creates the rooms FROM THE ALLOCATOR STATE. Only the room
  COUNT is ever automatic (unless the head sets it, see
  `set_draft_rooms/2`); people are placed by the head's drag,
  never by cab. If room creation fails the window reopens, so the
  event stays at :signup with the error on the page.
  """
  def start(%User{} = head, %Event{} = event, rooms_spec) do
    with {:ok, closed} <- close_signups(event) do
      closed = %{closed | club: event.club}

      case Draw.make_rooms(head, closed, rooms_spec) do
        {:ok, _count} = ok ->
          ok

        error ->
          reopen_signups(closed)
          error
      end
    end
  end

  @doc """
  The head reopens sign-ups: only possible while `:closed` (no rooms
  yet). Returns `{:ok, event}` or `{:error, :conflict, message}`.
  """
  def reopen_signups(%Event{} = event) do
    result =
      with {:ok, state} <- Live.state(event) do
        case state.stage do
          :closed ->
            event
            |> Ecto.Changeset.change(signups_closed_at: nil)
            |> Repo.update()

          _stage ->
            {:error, :conflict,
             dgettext("errors", "Registration can only reopen while it is closed.")}
        end
      end

    Support.notify(result, event)
  end

  @doc """
  Deletes (cancels) an event nobody signed up for: the engine event
  is archived (soft delete - owner-only) and the gateway row removed,
  so the club is back to "no event". Only while the event has no
  sign-ups, no rooms and so no ballots (`deletable?/1`); otherwise, and
  for a finished event (the club's history), `{:error, :conflict,
  message}`.
  """
  def cancel(%User{} = head, %Event{} = event) do
    result =
      with :ok <- require_unfinished(event),
           {:ok, state} <- Live.state(event),
           :ok <- require_deletable(state),
           {:ok, actor} <- Support.owner_actor(head, Support.event_club(event)),
           {:ok, _} <- EngineApi.delete_event(actor, event.engine_event_id) do
        Repo.delete(event)
      end

    Support.notify(result, event)
  end

  # a finished event is the club's history: it stays
  defp require_unfinished(%Event{finished_at: %DateTime{}}),
    do:
      {:error, :conflict,
       dgettext(
         "errors",
         "A finished event cannot be deleted: its results stay in the club's history. If it must go, ask an admin."
       )}

  defp require_unfinished(_session), do: :ok

  @doc "Can the head delete this event - nobody signed up, no rooms, not finished?"
  def deletable?(state), do: deletion_refusal(state) == nil

  @doc """
  Why the head cannot delete the event (`state/1`), in words, or nil
  when they can: a finished event stays as the club's history, and
  an event with rooms (so maybe ballots) or sign-ups stays too.
  """
  def deletion_refusal(%{stage: :done}),
    do:
      dgettext(
        "errors",
        "A finished event cannot be deleted: its results stay in the club's history. If it must go, ask an admin."
      )

  def deletion_refusal(%{rooms: [_ | _]}),
    do:
      dgettext(
        "errors",
        "This event has rooms, so it cannot be deleted. Only an event nobody signed up for can be."
      )

  def deletion_refusal(%{signups: [_ | _]}),
    do:
      dgettext(
        "errors",
        "People signed up for this event, so it cannot be deleted. Only an event nobody signed up for can be."
      )

  def deletion_refusal(_state), do: nil

  defp require_deletable(state) do
    case deletion_refusal(state) do
      nil -> :ok
      message -> {:error, :conflict, message}
    end
  end

  @doc """
  Closes the event: round and event completed; results land in club
  history.
  """
  def finish(%User{} = head, %Event{} = event) do
    result =
      with {:ok, actor} <- Support.owner_actor(head, Support.event_club(event)),
           {:ok, state} <- Live.state(event),
           {:ok, _} <- complete_round(actor, state.round),
           {:ok, _} <-
             EngineApi.update_event(actor, event.engine_event_id, %{status: "completed"}) do
        Support.record(event,
          finished_at: DateTime.utc_now(:second),
          winner_name: Rooms.winner_from_rooms(state.rooms),
          winner_user_ids: winner_user_ids(state)
        )

        :ok
      end

    Support.notify(result, event)
  end

  # a reopened event's round stayed completed (see reopen_event/2): the
  # engine refuses to complete it twice, so finishing again leaves it be
  defp complete_round(_actor, %{"status" => "completed"} = round), do: {:ok, round}

  defp complete_round(actor, round),
    do: EngineApi.update_round(actor, round["id"], %{status: "completed"})

  @doc """
  REOPENS a finished event: the engine's event runs again and cab
  forgets that it finished and who won - every ballot and result
  stays, so a ballot can be edited and the event finished again
  (which records the winners anew). The engine keeps its round
  completed, so a reopened event takes no new rooms. Head only (the
  owner routes); `{:error, :conflict, message}` unless finished.
  """
  def reopen_event(%User{} = head, %Event{} = event) do
    result =
      with {:ok, actor} <- Support.owner_actor(head, Support.event_club(event)),
           {:ok, state} <- Live.state(event),
           :ok <- require_finished(state),
           {:ok, _} <-
             EngineApi.update_event(actor, event.engine_event_id, %{status: "in_progress"}) do
        Support.record(event, finished_at: nil, winner_name: nil, winner_user_ids: [])
        :ok
      end

    Support.notify(result, event)
  end

  defp require_finished(%{stage: :done}), do: :ok

  defp require_finished(_state),
    do: {:error, :conflict, dgettext("errors", "Only a finished event can be reopened.")}

  @doc """
  A guest's place claimed after the event finished: if that place
  was on a winning team, the account that claimed it is credited with
  the win (the winners were recorded when the guest had no account).
  """
  def credit_claimed_win(
        %Event{finished_at: %DateTime{}} = event,
        participant_id,
        node_user_id
      )
      when is_integer(node_user_id) do
    with {:ok, state} <- Live.state(event),
         true <- won_by?(state.rooms, participant_id),
         false <- node_user_id in event.winner_user_ids do
      Support.record(event, winner_user_ids: event.winner_user_ids ++ [node_user_id])
    end

    :ok
  end

  def credit_claimed_win(_session, _participant_id, _node_user_id), do: :ok

  defp won_by?(rooms, participant_id) do
    rooms
    |> Enum.filter(&(&1["status"] in ["completed", "confirmed"]))
    |> Enum.flat_map(&(&1["RoomTeams"] || []))
    |> Enum.filter(&(&1["rank"] == 1))
    |> Enum.flat_map(&(&1["RoomSpeakers"] || []))
    |> Enum.any?(&(get_in(&1, ["EventParticipant", "id"]) == participant_id))
  end

  # the winning team's members as gateway-visible engine user ids -
  # copied once at finish so history never re-walks the rooms
  defp winner_user_ids(%{rooms: rooms, signups: signups}) do
    user_of = Map.new(signups, &{&1["id"], &1["user_id"]})

    rooms
    |> Enum.filter(&(&1["status"] in ["completed", "confirmed"]))
    |> Enum.flat_map(&(&1["RoomTeams"] || []))
    |> Enum.filter(&(&1["rank"] == 1))
    |> Enum.flat_map(&(&1["RoomSpeakers"] || []))
    |> Enum.map(&user_of[get_in(&1, ["EventParticipant", "id"])])
    |> Enum.filter(&is_integer/1)
    |> Enum.uniq()
  end

  @doc """
  One-off backfill for rows that predate the lifecycle columns: reads
  the engine once and records name, start, room count, finish and the
  winner. Idempotent. Returns `:ok` or `{:error, message}`.
  """
  def backfill(%Event{} = event) do
    with {:ok, state} <- Live.state(event) do
      done? = state.engine_event["status"] == "completed"

      Support.record(event,
        name: state.engine_event["name"],
        rooms_count: length(state.rooms),
        signups_count: length(state.signups),
        started_at: if(state.rooms != [], do: event.started_at || event.updated_at, else: nil),
        finished_at: if(done?, do: event.finished_at || event.updated_at, else: nil),
        winner_name: if(done?, do: Rooms.winner_from_rooms(state.rooms), else: nil),
        winner_user_ids: if(done?, do: winner_user_ids(state), else: [])
      )

      :ok
    end
  end
end
