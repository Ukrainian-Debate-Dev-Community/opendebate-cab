defmodule CabWeb.EventPaths do
  @moduledoc """
  A spar's own pages, under /events/:uuid whatever club runs it: the spar
  (everyone), You (a participant's seat, motion, ballot and feedback)
  and Run (the club head's stages). Each takes an event or its uuid.
  """
  use Phoenix.VerifiedRoutes,
    endpoint: CabWeb.Endpoint,
    router: CabWeb.Router,
    statics: CabWeb.static_paths()

  def event_path(spar), do: ~p"/events/#{uuid(spar)}"

  def event_you_path(spar), do: ~p"/events/#{uuid(spar)}/you"

  def event_run_path(spar), do: ~p"/events/#{uuid(spar)}/run"

  def event_run_path(spar, nil), do: event_run_path(spar)
  def event_run_path(spar, stage), do: ~p"/events/#{uuid(spar)}/run?#{[stage: stage]}"

  defp uuid(%{uuid: uuid}), do: uuid
  defp uuid(uuid) when is_binary(uuid), do: uuid
end
