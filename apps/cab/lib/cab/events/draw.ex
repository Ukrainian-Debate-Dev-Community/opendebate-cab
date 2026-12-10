defmodule Cab.Events.Draw do
  @moduledoc """
  The draw: the server-held allocator draft, the room count, and
  making (or deleting) the rooms in the engine.
  """

  import Ecto.Query

  use Gettext, backend: CabWeb.Gettext

  alias Cab.Accounts.User
  alias Cab.EngineApi
  alias Cab.Format
  alias Cab.Repo
  alias Cab.Events.{Event, Lifecycle, Live, People, Query, Support}

  # the most rooms the head may set by hand: well past any club night,
  # and an empty room is refused at Start anyway
  @max_rooms 20

  # a drag changes only cab's draft: owner pages take the new draft,
  # nothing reads the engine
  defp broadcast_draft({:ok, %Event{uuid: uuid, draft_allocation: draft}} = result) do
    Phoenix.PubSub.broadcast(Cab.PubSub, Support.topic(uuid), {:draft_changed, uuid, draft})
    result
  end

  defp broadcast_draft(result), do: result

  @doc """
  THE ALLOCATOR DRAFT (server-held): the head drops a person on a
  slot - `"<room>:<side>:<seat>"` for speakers (the event format's
  sides and seats: `og|oo|cg|co` and `1|2` in BP, `gov|opp` and
  `1|2|3` in Australs), `"<room>:judge"` for the chair. Registration carries no role, so
  anyone fits any slot - the drag decides who judges. The person
  leaves any previous slot; an occupied target sends its occupant to
  that previous slot (a swap) or back to the tray. Editable while
  the event is :signup or :closed. Returns `{:ok, event}`.
  """
  def place(%Event{} = event, participant_id, slot) when is_integer(participant_id) do
    event = Query.get_by_uuid(event.uuid)

    result =
      with {:ok, state} <- Live.state(event),
           :ok <- require_draftable(state),
           {:ok, _person} <- Support.find_participant(state.signups, participant_id),
           rooms = rooms_for(event, state.signups),
           {:ok, _room, _side} <- parse_slot(slot, rooms, Format.of(event)) do
        edit_draft(event, fn current ->
          draft = clean_draft(current, state.signups, rooms)
          from = Enum.find_value(draft, fn {key, pid} -> pid == participant_id && key end)
          occupant = draft[slot]

          draft
          |> Map.delete(from)
          |> Map.put(slot, participant_id)
          |> then(fn d ->
            if occupant && occupant != participant_id && from,
              do: Map.put(d, from, occupant),
              else: d
          end)
        end)
      end

    broadcast_draft(result)
  end

  @doc "Sends a person from the draft back to the tray."
  def unplace(%Event{} = event, participant_id) when is_integer(participant_id) do
    event = Query.get_by_uuid(event.uuid)

    result =
      edit_draft(event, fn current ->
        current
        |> Enum.reject(fn {_key, pid} -> pid == participant_id end)
        |> Map.new()
      end)

    broadcast_draft(result)
  end

  # read-modify-write of the draft under a row lock: two owner tabs
  # dragging at the same moment must not overwrite each other
  defp edit_draft(%Event{id: id}, change) do
    Repo.transaction(fn ->
      locked = Repo.one!(from s in Event, where: s.id == ^id, lock: "FOR UPDATE")

      case save_draft(locked, change.(locked.draft_allocation || %{})) do
        {:ok, saved} -> saved
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  The draft as the allocator renders it: only people still signed
  up, only slots inside today's room count (`rooms_for/2`).
  """
  def draft(%Event{} = event, signups),
    do: clean_draft(event.draft_allocation, signups, rooms_for(event, signups))

  @doc """
  The head sets the allocator's ROOM COUNT by hand: 1 to #{@max_rooms}
  rooms (a whole number, or its digits), or `nil` / "automatic" to let
  it follow the sign-ups again (`room_count/1`). People placed in rooms
  past the new count go back to the tray. Editable while the event
  is :signup or :closed, like the draft itself. Returns
  `{:ok, event}`, `{:error, :conflict, message}` or a changeset-style
  `{:error, %{rooms: message}}`.
  """
  def set_draft_rooms(%Event{} = event, rooms) do
    event = Query.get_by_uuid(event.uuid)

    result =
      with {:ok, rooms} <- parse_draft_rooms(rooms),
           {:ok, state} <- Live.state(event),
           :ok <- require_draftable(state) do
        Repo.transaction(fn ->
          locked = Repo.one!(from s in Event, where: s.id == ^event.id, lock: "FOR UPDATE")
          count = rooms_for(%{locked | draft_rooms: rooms}, state.signups)

          locked
          |> Ecto.Changeset.change(
            draft_rooms: rooms,
            draft_allocation: clean_draft(locked.draft_allocation, state.signups, count)
          )
          |> Repo.update()
          |> case do
            {:ok, saved} -> saved
            {:error, changeset} -> Repo.rollback(changeset)
          end
        end)
      end

    Support.notify(result, event)
  end

  defp parse_draft_rooms(rooms) when rooms in [nil, "automatic"], do: {:ok, nil}

  defp parse_draft_rooms(rooms) when is_integer(rooms) and rooms in 1..@max_rooms,
    do: {:ok, rooms}

  defp parse_draft_rooms(rooms) when is_binary(rooms) do
    case Integer.parse(String.trim(rooms)) do
      {count, ""} -> parse_draft_rooms(count)
      _ -> parse_draft_rooms(:invalid)
    end
  end

  defp parse_draft_rooms(_rooms),
    do:
      {:error,
       %{
         rooms:
           dgettext("errors", "The number of rooms is 1 to %{max}, or automatic.",
             max: @max_rooms
           )
       }}

  @doc "The most rooms the head may set by hand."
  def max_rooms, do: @max_rooms

  @doc """
  START THE SPAR from the server-held draft: the draft becomes the
  rooms spec for `start/3`; on success the draft is cleared.
  """
  def start_from_draft(%User{} = head, %Event{} = event) do
    from_draft(event, &Lifecycle.start(head, &1, &2))
  end

  @doc """
  At :closed (registration already closed), the draft becomes the
  rooms exactly like `start_from_draft/2`, without touching the window.
  """
  def make_rooms_from_draft(%User{} = head, %Event{} = event) do
    from_draft(event, &make_rooms(head, &1, &2))
  end

  defp from_draft(%Event{} = event, create) do
    event = Query.get_by_uuid(event.uuid)

    with {:ok, state} <- Live.state(event),
         rooms = rooms_for(event, state.signups),
         draft = clean_draft(event.draft_allocation, state.signups, rooms),
         spec = draft_spec(draft, rooms, Format.of(event)),
         {:ok, count} <- create.(event, spec) do
      Support.record(event, draft_allocation: %{})
      {:ok, count}
    end
  end

  defp draft_spec(draft, rooms, %Format{} = format) do
    for room <- 1..rooms do
      %{
        "adjudicator_participant_id" => draft["#{room}:judge"],
        "teams" =>
          for side <- format.sides do
            Enum.reject(
              for(seat <- 1..format.seats, do: draft["#{room}:#{side}:#{seat}"]),
              &is_nil/1
            )
          end
      }
    end
  end

  defp require_draftable(%{stage: stage}) when stage in [:signup, :closed], do: :ok

  defp require_draftable(_session),
    do: {:error, :conflict, dgettext("errors", "The rooms are fixed once the event runs.")}

  defp parse_slot(slot, rooms, %Format{} = format) when is_binary(slot) do
    seats = Enum.map(1..format.seats, &Integer.to_string/1)

    case String.split(slot, ":") do
      [room, "judge"] ->
        with {r, ""} when r in 1..rooms//1 <- Integer.parse(room), do: {:ok, r, "judge"}

      [room, side, n] ->
        with true <- side in format.sides and n in seats,
             {r, ""} when r in 1..rooms//1 <- Integer.parse(room),
             do: {:ok, r, side}

      _ ->
        :error
    end
    |> case do
      {:ok, _room, _side} = ok -> ok
      _ -> {:error, dgettext("errors", "That seat doesn't exist.")}
    end
  end

  defp parse_slot(_slot, _rooms, _format),
    do: {:error, dgettext("errors", "That seat doesn't exist.")}

  defp clean_draft(draft, signups, rooms) do
    signed = MapSet.new(signups, & &1["id"])

    for {key, pid} <- draft || %{},
        MapSet.member?(signed, pid),
        {room, _} <- [Integer.parse(key)],
        room in 1..rooms//1,
        into: %{} do
      {key, pid}
    end
  end

  defp save_draft(event, draft) do
    event
    |> Ecto.Changeset.change(draft_allocation: draft)
    |> Repo.update()
  end

  @doc """
  The allocator's automatic ROOM COUNT: a room seats its speakers and
  a judge (`Cab.Format.room_seats/1`: 9 in BP, 7 in Australs), so
  ceil(people / seats), minimum one. Registration carries no role, so
  the count follows everyone signed up; in BP 13 speakers + 1 judge =
  2 rooms. The only automatic part of allocation.
  """
  def room_count(signups, %Format{} = format \\ Format.default()) do
    seats = Format.room_seats(format)
    max(div(length(signups) + seats - 1, seats), 1)
  end

  @doc """
  The allocator's room count for this event: the head's own number
  when they set one (`set_draft_rooms/2`), else the automatic
  `room_count/1`.
  """
  def rooms_for(%Event{draft_rooms: rooms}, _signups) when is_integer(rooms), do: rooms

  def rooms_for(%Event{} = event, signups),
    do: room_count(People.present(signups), Format.of(event))

  @doc "Participant ids seated in a room - as a speaker or the chair."
  def seated_ids(rooms) do
    for room <- rooms,
        seat <-
          Enum.flat_map(room["RoomTeams"] || [], &(&1["RoomSpeakers"] || [])) ++
            (room["RoomAdjudicators"] || []),
        id = get_in(seat, ["EventParticipant", "id"]) || seat["participant_id"],
        is_integer(id),
        into: MapSet.new(),
        do: id
  end

  @doc """
  EXPLICIT room composition: the head says who goes where.
  `rooms_spec` is a list of
  `%{"adjudicator_participant_id" => id, "teams" => [[pid, ...] x teams]}`
  (atom keys and integer-strings accepted) - a team short of the
  format's seats is a declared iron. Only while `:closed`. People are ALWAYS placed by
  the head; cab never pairs anyone automatically. Validated
  against the signups: every pid a signed-up speaker placed at most
  once, every judge a signed-up judge chairing at most one room,
  the format's teams per room (`Cab.Format`), each of one speaker up
  to its seats.
  Returns `{:ok, rooms_created}`, `{:error, :conflict, message}` or a
  changeset-style `{:error, %{rooms: message}}`.
  """
  def make_rooms(%User{} = head, %Event{} = event, rooms_spec) do
    result =
      with {:ok, state} <- Live.state(event),
           :ok <- Support.require_stage(state, :closed),
           {:ok, rooms} <- parse_composition(rooms_spec, state.signups, Format.of(event)),
           {:ok, actor} <- Support.owner_actor(head, Support.event_club(event)),
           :ok <- assign_roles(actor, event, state.signups, rooms),
           {:ok, count} <- create_composition(actor, state, rooms, Format.of(event)) do
        Support.record(event,
          started_at: DateTime.utc_now(:second),
          rooms_count: count,
          room_ids: created_room_ids(actor, state.round)
        )

        {:ok, count}
      end

    Support.notify(result, event)
  end

  # the drag decides roles: chairs become adjudicators, everyone in a
  # team a speaker - only rows whose engine role differs are written
  defp assign_roles(actor, event, signups, rooms) do
    wanted =
      Map.merge(
        Map.new(Enum.flat_map(rooms, &List.flatten(&1.teams)), &{&1, "speaker"}),
        Map.new(rooms, &{&1.adjudicator_participant_id, "adjudicator"})
      )

    signups
    |> Enum.filter(fn p -> wanted[p["id"]] && wanted[p["id"]] != p["role"] end)
    |> Enum.reduce_while(:ok, fn p, :ok ->
      case EngineApi.update_participant(actor, event.engine_event_id, p["id"], %{
             role: wanted[p["id"]]
           }) do
        {:ok, _} -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  # one rooms read right after creating them: short links resolve room
  # numbers from the recorded ids, never asking the engine again
  defp created_room_ids(actor, %{"id" => round_id}) do
    case EngineApi.list_rooms(actor, round_id) do
      {:ok, rooms} -> rooms |> Enum.map(& &1["id"]) |> Enum.sort()
      _ -> []
    end
  end

  defp created_room_ids(_actor, _round), do: []

  defp create_composition(actor, state, rooms, format) do
    by_id = Map.new(state.signups, &{&1["id"], &1})

    specs =
      rooms
      |> Enum.flat_map(& &1.teams)
      |> Enum.map(fn pids ->
        %{
          name: Enum.map_join(pids, " & ", &first_name(by_id[&1]["display_name"])),
          participant_ids: pids
        }
      end)

    judges = Enum.map(rooms, &by_id[&1.adjudicator_participant_id])
    create_event_rooms(actor, state.round, dedupe_names(specs), judges, format)
  end

  defp parse_composition(rooms_spec, participants, format)
       when is_list(rooms_spec) and rooms_spec != [] do
    signed_ids = MapSet.new(participants, & &1["id"])

    with {:ok, rooms} <-
           Enum.reduce_while(rooms_spec, {:ok, []}, &parse_room(&1, &2, format)) do
      rooms = Enum.reverse(rooms)
      judges = Enum.map(rooms, & &1.adjudicator_participant_id)
      pids = Enum.flat_map(rooms, fn room -> List.flatten(room.teams) end)

      cond do
        Enum.any?(judges ++ pids, &(not MapSet.member?(signed_ids, &1))) ->
          {:error, %{rooms: dgettext("errors", "Someone placed in a room isn't in this event.")}}

        judges ++ pids != Enum.uniq(judges ++ pids) ->
          {:error, %{rooms: dgettext("errors", "Someone is placed in two seats.")}}

        true ->
          {:ok, rooms}
      end
    end
  end

  defp parse_composition(_rooms_spec, _participants, _format),
    do: {:error, %{rooms: dgettext("errors", "Rooms must be a non-empty list of room objects.")}}

  defp parse_room(%{} = room, {:ok, acc}, format) do
    judge = composition_int(composition_field(room, :adjudicator_participant_id))

    teams =
      room
      |> composition_field(:teams)
      |> List.wrap()
      |> Enum.map(fn
        team when is_list(team) -> Enum.map(team, &composition_int/1)
        _other -> [nil]
      end)

    cond do
      not is_integer(judge) ->
        {:halt, {:error, %{rooms: dgettext("errors", "Every room needs an adjudicator.")}}}

      length(teams) != Format.teams(format) or
          Enum.any?(teams, fn team ->
            length(team) not in 1..format.seats or
                Enum.any?(team, &(not is_integer(&1)))
          end) ->
        {:halt,
         {:error,
          %{
            rooms:
              dgettext(
                "errors",
                "Every room needs %{count} teams of one to %{seats} speakers (a team short of speakers has an iron).",
                count: Format.teams(format),
                seats: format.seats
              )
          }}}

      true ->
        {:cont, {:ok, [%{adjudicator_participant_id: judge, teams: teams} | acc]}}
    end
  end

  defp parse_room(_room, _acc, _format),
    do: {:halt, {:error, %{rooms: dgettext("errors", "Every room must be an object.")}}}

  defp composition_field(room, key) do
    case Map.fetch(room, key) do
      {:ok, value} -> value
      :error -> Map.get(room, to_string(key))
    end
  end

  defp composition_int(value) when is_integer(value), do: value

  defp composition_int(value) when is_binary(value) do
    case Integer.parse(value) do
      {int, ""} -> int
      _ -> nil
    end
  end

  defp composition_int(_value), do: nil

  defp first_name(nil), do: "?"
  defp first_name(display_name), do: display_name |> String.split() |> hd()

  # team names are unique per engine event - suffix repeats
  defp dedupe_names(specs) do
    {specs, _seen} =
      Enum.map_reduce(specs, %{}, fn spec, seen ->
        count = Map.get(seen, spec.name, 0)
        name = if count == 0, do: spec.name, else: "#{spec.name} #{count + 1}"
        {%{spec | name: name}, Map.put(seen, spec.name, count + 1)}
      end)

    specs
  end

  # Rooms are created motion-less: each room's judge sets their own
  # motion afterwards via set_room_motion/5. Teams go in INLINE as
  # temporary teams (the engine purges them with the room on
  # delete_rooms/2 and they never lock speakers) - the
  # delete-and-recompose loop depends on it.
  defp create_event_rooms(actor, round, team_specs, judges, format) do
    with {:ok, format_id} <- EngineApi.format_id(actor, format.code) do
      create_format_rooms(actor, round, team_specs, judges, format, format_id)
    end
  end

  defp create_format_rooms(actor, round, team_specs, judges, format, format_id) do
    team_specs
    |> Enum.chunk_every(Format.teams(format))
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, 0}, fn {chunk, index}, {:ok, count} ->
      slots =
        chunk
        |> Enum.with_index(1)
        |> Enum.map(fn {spec, position} -> Map.put(spec, :position, position) end)

      chair = Enum.at(judges, index)

      case EngineApi.create_room(
             actor,
             round["id"],
             slots,
             [%{participant_id: chair["id"], role: "chair"}],
             format_id: format_id
           ) do
        {:ok, _} -> {:cont, {:ok, count + 1}}
        {:error, message} -> {:halt, {:error, message}}
      end
    end)
  end

  @doc """
  Deletes the event's rooms so the head can recompose: only
  possible while every room is still `pending` (the engine refuses
  judging/completed/confirmed rooms); the inline temporary teams go
  with their rooms, freeing the speakers for the next pairing.
  Returns `{:ok, rooms_deleted}`.
  """
  def delete_rooms(%User{} = head, %Event{} = event) do
    result =
      with {:ok, actor} <- Support.owner_actor(head, Support.event_club(event)),
           {:ok, round_id} <- Support.event_round_id(actor, event),
           {:ok, rooms} <- EngineApi.list_rooms(actor, round_id) do
        cond do
          rooms == [] ->
            {:error, dgettext("errors", "This event has no rooms to delete.")}

          Enum.any?(rooms, &(&1["status"] != "pending")) ->
            {:error, dgettext("errors", "Rooms can only be deleted before any ballot is in.")}

          true ->
            with {:ok, count} <-
                   Enum.reduce_while(rooms, {:ok, 0}, fn room, {:ok, count} ->
                     case EngineApi.delete_room(actor, room["id"]) do
                       {:ok, _} -> {:cont, {:ok, count + 1}}
                       {:error, message} -> {:halt, {:error, message}}
                     end
                   end) do
              Support.record(event, started_at: nil, rooms_count: 0, room_ids: [])
              {:ok, count}
            end
        end
      end

    Support.notify(result, event)
  end
end
