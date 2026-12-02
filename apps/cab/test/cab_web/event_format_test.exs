defmodule CabWeb.EventFormatTest do
  use ExUnit.Case, async: true

  alias CabWeb.EventFormat

  test "judges: the chair first, names from the room or the signups" do
    room = %{
      "RoomAdjudicators" => [
        %{"role" => "panelist", "EventParticipant" => %{"id" => 7}},
        %{"role" => "chair", "EventParticipant" => %{"id" => 5, "display_name" => "Olena"}}
      ]
    }

    assert EventFormat.judges(room, [%{"id" => 7, "display_name" => "Taras"}]) == [
             %{name: "Olena", chair: true},
             %{name: "Taras", chair: false}
           ]

    assert EventFormat.judges(%{}, []) == []
  end

  test "speaker_list: the people who speak, an iron speaker once" do
    iron = %{"EventParticipant" => %{"id" => 1, "display_name" => "Anna"}}
    assert EventFormat.speaker_list(%{"RoomSpeakers" => [iron, iron]}) == ["Anna"]
    assert EventFormat.speaker_list(%{}) == []
  end

  test "rank_points: N - rank, as the engine's standings count it" do
    room = %{"RoomTeams" => [%{}, %{}, %{}, %{}]}
    assert EventFormat.rank_points(room, %{"rank" => 1}) == 3
    assert EventFormat.rank_points(room, %{"rank" => 4}) == 0
    assert EventFormat.rank_points(room, %{}) == nil
  end
end
