defmodule OpendebateCab.MixProject do
  use Mix.Project

  # opendebate-cab: the club cabinet, the public site and the engine
  # client. Layering (deps point down only):
  #
  #   engine (Node, engine/) <- core <- ui <- cab <- public
  #
  # ui is the component library both web apps share. Each layer knows
  # nothing above it. The `full` release (the image)
  # runs cab (:4000) and public (:4001) in one node; `cab` runs the
  # cabinet alone.
  def project do
    [
      apps_path: "apps",
      version: "0.10.2",
      start_permanent: Mix.env() == :prod,
      listeners: [Phoenix.CodeReloader],
      deps: [],
      releases: releases()
    ]
  end

  defp releases do
    [
      full: [
        applications: [cab: :permanent, public: :permanent]
      ],
      cab: [
        applications: [cab: :permanent]
      ]
    ]
  end
end
