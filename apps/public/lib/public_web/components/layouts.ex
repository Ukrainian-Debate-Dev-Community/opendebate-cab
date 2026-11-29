defmodule PublicWeb.Layouts do
  @moduledoc "The one page frame: the public header, the ribbon under /manage, the footer."
  use PublicWeb, :html

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang={Gettext.get_locale(PublicWeb.Gettext)}>
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <title>{page_title(assigns)}</title>
        <script>
          // scripts run: the phone menu folds (without them its links stay open)
          document.documentElement.classList.add("js")
          // the header's theme choice, applied before the first paint
          try {
            const theme = localStorage.getItem("public-theme")
            if (theme === "light" || theme === "dark") document.documentElement.dataset.theme = theme
          } catch (_e) {}
        </script>
        <link rel="icon" type="image/svg+xml" href={Ui.TenantStatic.icon_href() || ~p"/icon.svg"} />
        <link rel="stylesheet" href={~p"/assets/css/app.css"} />
        <Ui.Components.tenant_theme />
        <script defer src={~p"/assets/js/site.js"}>
        </script>
      </head>
      <body>
        <a class="skip" href="#content">{gettext("Skip to content")}</a>
        <div class="site">
          <.site_header active={assigns[:active]} />
          <.ribbon
            :if={assigns[:access]}
            access={@access}
            manager={@manager}
            active={assigns[:manage_active]}
          />
          <main class="site-main" id="content" tabindex="-1">
            <.flash_banners :if={assigns[:access]} flash={@flash} />
            {@inner_content}
          </main>
          <.site_footer />
        </div>
      </body>
    </html>
    """
  end

  defp page_title(%{page_title: title}) when is_binary(title),
    do: "#{title} | #{Public.Tenant.get(:name)}"

  defp page_title(_assigns), do: Public.Tenant.text(:title)
end
