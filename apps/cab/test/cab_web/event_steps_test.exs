defmodule CabWeb.EventStepsTest do
  use ExUnit.Case, async: true

  import CabWeb.OwnerHTML, only: [event_step: 1]

  test "registration, then rooms, then debates, then finished - none skipped" do
    pending = %{"id" => 1, "status" => "pending", "Motion" => nil}

    assert event_step(%{stage: :signup, rooms: []}) == :registration
    assert event_step(%{stage: :closed, rooms: []}) == :rooms
    # Start spar made the rooms: no motion out yet
    assert event_step(%{stage: :running, rooms: [pending]}) == :rooms
    # the first motion out
    assert event_step(%{stage: :running, rooms: [%{pending | "Motion" => %{"id" => 3}}]}) ==
             :debates

    # or a ballot moving
    assert event_step(%{stage: :running, rooms: [%{pending | "status" => "judging"}]}) ==
             :debates

    assert event_step(%{stage: :done, rooms: [pending]}) == :finished
  end
end
