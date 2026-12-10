defmodule Cab.Events do
  @moduledoc """
  cab's events - a club's spars now, tournaments later - each a gateway
  row (public uuid) over an engine event, as the engine has them. Debate
  state (signups, rooms, ballots) lives in the engine and `state/1`
  reads it for the live pages; cab records the lifecycle facts it
  performs itself - open, rooms made, finish and the winner - on the
  row, so lists never walk the engine.

  This module is the only door: callers use `Cab.Events`, which
  delegates to one module per concern -

    * `Cab.Events.Live` - the engine state, the stage, the broadcast
    * `Cab.Events.Query` - finding events in cab's rows, lists, counts
    * `Cab.Events.Lifecycle` - open, sign-ups window, start, cancel,
      finish, reopen
    * `Cab.Events.People` - sign-ups, places and the limit, check-in
    * `Cab.Events.Draw` - the allocator draft and making the rooms
    * `Cab.Events.Rooms` - motion, prep, ballot, chairs, winners
    * `Cab.Events.Seats` - one person's history, schedule and seats
    * `Cab.Events.Inbox` - what one person must do now, across events

  `Cab.Events.Event` is the schema; `Cab.Events.Support` holds the
  helpers several of them share.
  """

  alias Cab.Events.{Draw, Inbox, Lifecycle, Live, People, Query, Rooms, Seats}

  # Live
  defdelegate subscribe(event), to: Live
  defdelegate broadcast(event), to: Live
  defdelegate state(event), to: Live
  defdelegate stage_of(event), to: Live
  defdelegate round_by_sequence(actor, engine_event_id, sequence), to: Live

  # Query
  defdelegate short_url(event), to: Query
  defdelegate short_url(event, room_no), to: Query
  defdelegate get_by_uuid(uuid), to: Query
  defdelegate list(viewer), to: Query
  defdelegate list(viewer, filters), to: Query
  defdelegate status(event), to: Query
  defdelegate list_for_club(club), to: Query
  defdelegate open_for_club(club), to: Query
  defdelegate focus_for_club(club), to: Query
  defdelegate get_for_club(club, uuid), to: Query
  defdelegate room_counts(club_ids), to: Query
  defdelegate event_counts(club_ids), to: Query
  defdelegate current_for_club(club), to: Query
  defdelegate next_by_club(clubs), to: Query
  defdelegate club_events(club), to: Query
  defdelegate archive(club), to: Query

  # Lifecycle
  defdelegate open(head, club, name), to: Lifecycle
  defdelegate open(head, club, name, scheduled_at), to: Lifecycle
  defdelegate open(head, club, name, scheduled_at, max_participants), to: Lifecycle
  defdelegate open(head, club, name, scheduled_at, max_participants, format), to: Lifecycle

  defdelegate open(head, club, name, scheduled_at, max_participants, format, settings),
    to: Lifecycle

  defdelegate rated_requests(), to: Lifecycle
  defdelegate approve_rated(admin, event), to: Lifecycle
  defdelegate decline_rated(event), to: Lifecycle
  defdelegate check_name(name), to: Lifecycle
  defdelegate parse_schedule(date, time), to: Lifecycle
  defdelegate parse_schedule(date, time, zone), to: Lifecycle
  defdelegate parse_participant_limit(limit), to: Lifecycle
  defdelegate set_max_participants(event, limit), to: Lifecycle
  defdelegate set_guests(event, guests?), to: Lifecycle
  defdelegate reschedule(event, scheduled_at), to: Lifecycle
  defdelegate close_signups(event), to: Lifecycle
  defdelegate reopen_registration(head, event), to: Lifecycle
  defdelegate start(head, event, rooms_spec), to: Lifecycle
  defdelegate reopen_signups(event), to: Lifecycle
  defdelegate cancel(head, event), to: Lifecycle
  defdelegate deletable?(state), to: Lifecycle
  defdelegate deletion_refusal(refusal), to: Lifecycle
  defdelegate finish(head, event), to: Lifecycle
  defdelegate reopen_event(head, event), to: Lifecycle
  defdelegate credit_claimed_win(event, participant_id, node_user_id), to: Lifecycle
  defdelegate backfill(event), to: Lifecycle

  # People
  defdelegate claim_place(event, fun), to: People
  defdelegate full?(event), to: People
  defdelegate places_left(event), to: People
  defdelegate checked_in?(participant), to: People
  defdelegate present(signups), to: People
  defdelegate check_in(user, event, participant_ids, here?), to: People
  defdelegate signup(user, event), to: People
  defdelegate add_unclaimed(head, event, display_name), to: People
  defdelegate add_guest(event, display_name), to: People
  defdelegate release_unclaimed(event, participant_id), to: People
  defdelegate signup_for(head, event, username), to: People
  defdelegate remove_signup(user, event, participant_id), to: People
  defdelegate remove_signups(user, event, participant_ids), to: People
  defdelegate own_participant?(participant, user), to: People

  # Draw
  defdelegate place(event, participant_id, slot), to: Draw
  defdelegate unplace(event, participant_id), to: Draw
  defdelegate draft(event, signups), to: Draw
  defdelegate set_draft_rooms(event, rooms), to: Draw
  defdelegate max_rooms(), to: Draw
  defdelegate start_from_draft(head, event), to: Draw
  defdelegate make_rooms_from_draft(head, event), to: Draw
  defdelegate room_count(signups), to: Draw
  defdelegate room_count(signups, format), to: Draw
  defdelegate rooms_for(event, signups), to: Draw
  defdelegate seated_ids(rooms), to: Draw
  defdelegate make_rooms(head, event, rooms_spec), to: Draw
  defdelegate delete_rooms(head, event), to: Draw

  # Rooms
  defdelegate room_id_by_number(event, no), to: Rooms
  defdelegate max_lengths(), to: Rooms
  defdelegate set_prep_until(event, room_id, ends_at), to: Rooms
  defdelegate set_room_motion(user, event, room_id, motion_text), to: Rooms
  defdelegate set_room_motion(user, event, room_id, motion_text, attrs), to: Rooms
  defdelegate clean_motion(motion_text, attrs), to: Rooms
  defdelegate submit_ballot(user, event, room_id, scores), to: Rooms
  defdelegate motion?(room), to: Rooms
  defdelegate room_chair?(room, user), to: Rooms
  defdelegate winners_by_room(rooms), to: Rooms
  defdelegate winner_from_rooms(rooms), to: Rooms

  # Seats
  defdelegate user_history(user), to: Seats
  defdelegate user_schedule(user), to: Seats
  defdelegate user_seats(user), to: Seats

  # Inbox
  defdelegate inbox(user, seats), to: Inbox, as: :for_user
  defdelegate inbox(user, seats, opts), to: Inbox, as: :for_user
end
