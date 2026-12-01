defmodule CabWeb.SparPaths do
  @moduledoc """
  A spar's own pages, under /spars/:uuid whatever club runs it: the spar
  (everyone), You (a participant's seat, motion, ballot and feedback)
  and Run (the club head's stages). Each takes a session or its uuid.
  """
  use Phoenix.VerifiedRoutes,
    endpoint: CabWeb.Endpoint,
    router: CabWeb.Router,
    statics: CabWeb.static_paths()

  def spar_path(spar), do: ~p"/spars/#{uuid(spar)}"

  def spar_you_path(spar), do: ~p"/spars/#{uuid(spar)}/you"

  def spar_run_path(spar), do: ~p"/spars/#{uuid(spar)}/run"

  def spar_run_path(spar, nil), do: spar_run_path(spar)
  def spar_run_path(spar, stage), do: ~p"/spars/#{uuid(spar)}/run?#{[stage: stage]}"

  defp uuid(%{uuid: uuid}), do: uuid
  defp uuid(uuid) when is_binary(uuid), do: uuid
end
