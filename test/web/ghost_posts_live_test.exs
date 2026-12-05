defmodule Bonfire.Ghost.Web.GhostPostsLiveTest do
  @moduledoc """
  The public `/ghost` page mounts for a guest and shows its title.
  """
  use Bonfire.Ghost.ConnCase, async: false
  import PhoenixTest

  @moduletag :ui

  test "a guest visiting /ghost sees the page title", %{} do
    conn()
    |> visit("/ghost")
    |> assert_has("h1", text: "Ghost Blog")
  end
end
