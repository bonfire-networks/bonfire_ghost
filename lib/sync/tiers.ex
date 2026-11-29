defmodule Bonfire.Ghost.Sync.Tiers do
  @moduledoc """
  Syncs Ghost membership tiers into Bonfire circles.

  For each Ghost tier we ensure a **circle** named `ghost_tier:<slug>` exists at instance scope. Members are added to it later by `Bonfire.Ghost.Sync.Members`. Its `extra_info.summary` is `"Ghost tier: <display_name>"`; `extra_info.info` keeps the slug, Ghost tier id, and display name for diffing on re-sync.

  This module deliberately does **not** create roles, ACLs, or grants. Admins compose those themselves using these circles as subjects — same as any other circle in Bonfire's boundaries system.

  Re-running the sync is idempotent: it only creates missing circles, refreshes the circle's display-name metadata when it drifts from Ghost, and marks any orphaned `ghost_tier:*` circles (tier removed upstream) by appending "(archived)" to their summary — nothing is ever deleted.

  See `Bonfire.Ghost.AdminAPI.list_tiers/2` for the upstream Ghost API.
  """

  import Untangle

  alias Bonfire.Boundaries.ManagedCircles
  alias Bonfire.Ghost
  alias Bonfire.Ghost.AdminAPI

  @circle_prefix "ghost_tier:"

  # Ghost slugs are lowercase alphanumeric with dashes/underscores; enforce
  # this as basic input sanitation before composing the circle name.
  @slug_regex ~r/\A[a-z0-9][a-z0-9_-]{0,63}\z/

  @type sync_summary :: %{
          created: non_neg_integer(),
          updated: non_neg_integer(),
          unchanged: non_neg_integer(),
          archived: non_neg_integer(),
          errors: [{String.t(), term()}]
        }

  @empty_summary %{created: 0, updated: 0, unchanged: 0, archived: 0, errors: []}

  @doc """
  Fetches tiers from Ghost and reconciles them with local circles.

  Returns `{:ok, summary, tiers}` on success (the raw Ghost tier payloads are returned so the caller can refresh its UI state without re-fetching) or `{:error, reason}` if the upstream Ghost call fails.

  The Ghost fetch uses `include: "benefits,monthly_price,yearly_price"` — the richer payload needed to render the tier cards in the settings UI — so the returned list is safe to drop straight into the page.
  """
  @spec sync_all(keyword()) :: {:ok, sync_summary(), [map()]} | {:error, term()}
  def sync_all(opts \\ []) do
    with {:ok, c} <- Ghost.admin_client(),
         {:ok, %{"tiers" => tiers}} when is_list(tiers) <-
           AdminAPI.list_tiers(c, include: "benefits,monthly_price,yearly_price") do
      {:ok, sync_tiers(tiers, opts), tiers}
    end
  end

  @doc """
  Reconciles a pre-fetched list of Ghost tier payloads with local circles.

  Exposed primarily for tests — production code goes through `sync_all/1`.
  """
  @spec sync_tiers([map()], keyword()) :: sync_summary()
  def sync_tiers(tiers, opts) when is_list(tiers) do
    summary =
      Enum.reduce(tiers, @empty_summary, fn tier, acc ->
        case sync_tier(tier, opts) do
          {:ok, state} when state in [:created, :updated, :unchanged] ->
            Map.update!(acc, state, &(&1 + 1))

          {:error, reason} ->
            Map.update!(acc, :errors, &[{tier["slug"], reason} | &1])
        end
      end)

    active_slugs =
      tiers
      |> Enum.map(& &1["slug"])
      |> Enum.reject(&is_nil/1)

    @circle_prefix
    |> ManagedCircles.archive_missing(active_slugs)
    |> Enum.reduce(summary, fn
      {_slug, {:ok, :archived}}, acc -> Map.update!(acc, :archived, &(&1 + 1))
      {_slug, {:ok, :unchanged}}, acc -> acc
      {slug, {:error, reason}}, acc -> Map.update!(acc, :errors, &[{slug, reason} | &1])
    end)
  end

  @doc false
  def sync_tier(tier, opts \\ [])

  def sync_tier(
        %{"slug" => slug, "name" => name, "id" => ghost_tier_id} = tier,
        _opts
      )
      when is_binary(slug) and is_binary(name) do
    if Regex.match?(@slug_regex, slug) do
      case ManagedCircles.get_or_create(
             @circle_prefix,
             slug,
             circle_summary(name),
             circle_info(slug, ghost_tier_id, name, tier["type"])
           ) do
        {:ok, _circle, state} -> {:ok, state}
        {:error, reason} -> {:error, reason}
      end
    else
      error(slug, "Ghost tier slug failed validation — refusing to use as circle name")
      {:error, :invalid_slug}
    end
  end

  def sync_tier(tier, _opts) do
    error(tier, "Ghost tier payload missing slug/name/id")
    {:error, :invalid_tier}
  end

  # --- Circle metadata -----------------------------------------------------

  defp circle_summary(display_name), do: "Ghost tier: #{display_name}"

  # Atom keys (not strings): `Circles.create` runs the attrs through `Enums.input_to_atoms`, which drops string keys whose atom isn't already registered in the BEAM atom table. Literal atom keys here guarantee they are registered at module load, so the full info map survives the write.
  defp circle_info(slug, ghost_tier_id, display_name, type) do
    %{
      ghost_tier_slug: slug,
      ghost_tier_id: ghost_tier_id,
      display_name: display_name,
      ghost_tier_type: type
    }
  end
end
