defmodule ShotElixir.Campaigns do
  @moduledoc """
  The Campaigns context.
  """

  import Ecto.Query, warn: false
  alias ShotElixir.Repo
  alias ShotElixir.Campaigns.Campaign
  alias ShotElixir.Campaigns.CampaignMembership
  alias ShotElixir.ImageLoader
  alias ShotElixir.Slug
  use ShotElixir.Models.Broadcastable

  def list_campaigns do
    Campaign
    |> Repo.all()
    |> Repo.preload([:image_positions])
  end

  def get_campaign!(id) do
    id = Slug.extract_uuid(id)

    Repo.get!(Campaign, id)
    |> Repo.preload([:user, :image_positions])
    |> ImageLoader.load_image_url("Campaign")
  end

  def get_campaign(id) do
    id = Slug.extract_uuid(id)

    case Repo.get(Campaign, id) do
      nil ->
        nil

      campaign ->
        campaign
        |> Repo.preload([:user, :members, :image_positions])
        |> ImageLoader.load_image_url("Campaign")
    end
  end

  @doc """
  Lightweight campaign lookup without preloading user, members, image_positions,
  or ActiveStorage image URLs. Intended for authorization and ownership checks.
  """
  def get_campaign_basic(id) do
    id = Slug.extract_uuid(id)
    Repo.get(Campaign, id)
  end

  def get_user_campaigns(user_id) do
    query =
      from c in Campaign,
        left_join: cm in CampaignMembership,
        on: cm.campaign_id == c.id,
        where: c.user_id == ^user_id or cm.user_id == ^user_id,
        distinct: true

    Repo.all(query)
    |> Repo.preload([:image_positions])
  end

  @doc """
  Check if a user is a member of a campaign.
  """
  def is_campaign_member?(campaign_id, user_id) do
    from(cm in CampaignMembership,
      where: cm.campaign_id == ^campaign_id and cm.user_id == ^user_id
    )
    |> Repo.exists?()
  end

  def list_user_campaigns(user_id, params \\ %{}, _current_user \\ nil) do
    # Get pagination parameters - handle both string and integer params, clamped safely
    per_page = parse_positive_int(params["per_page"], 15, 100)
    page = parse_positive_int(params["page"], 1, 10_000)

    offset = (page - 1) * per_page

    # Base query for user's campaigns (both owned and member); active/hidden filtering is
    # handled below by apply_visibility_filter/2 so visibility=hidden works properly.
    query =
      from c in Campaign,
        left_join: cm in CampaignMembership,
        on: cm.campaign_id == c.id,
        where: c.user_id == ^user_id or cm.user_id == ^user_id,
        group_by: c.id

    # Apply basic filters
    query =
      if params["id"] do
        from c in query, where: c.id == ^params["id"]
      else
        query
      end

    query =
      if params["ids"] do
        ids = parse_ids(params["ids"])
        from c in query, where: c.id in ^ids
      else
        query
      end

    query =
      if params["search"] do
        from c in query, where: ilike(c.name, ^"%#{params["search"]}%")
      else
        query
      end

    # Association-based filters
    query =
      if params["character_id"] && params["character_id"] != "" do
        from c in query,
          join: ch in "characters",
          on: ch.campaign_id == c.id,
          where: ch.id == ^params["character_id"]
      else
        query
      end

    query =
      if params["vehicle_id"] && params["vehicle_id"] != "" do
        from c in query,
          join: v in "vehicles",
          on: v.campaign_id == c.id,
          where: v.id == ^params["vehicle_id"]
      else
        query
      end

    # Apply visibility filtering (default to active only)
    query = apply_visibility_filter(query, params)
    query = apply_at_a_glance_filter(query, params)

    # Apply sorting
    query = apply_sorting(query, params)

    # Get total count for pagination (separate query without group_by)
    count_query =
      from c in Campaign,
        left_join: cm in CampaignMembership,
        on: cm.campaign_id == c.id,
        where: c.user_id == ^user_id or cm.user_id == ^user_id,
        distinct: c.id

    # Apply same filters to count query
    count_query =
      if params["id"] do
        from c in count_query, where: c.id == ^params["id"]
      else
        count_query
      end

    count_query =
      if params["ids"] do
        ids = parse_ids(params["ids"])
        from c in count_query, where: c.id in ^ids
      else
        count_query
      end

    count_query =
      if params["search"] do
        from c in count_query, where: ilike(c.name, ^"%#{params["search"]}%")
      else
        count_query
      end

    count_query =
      if params["character_id"] && params["character_id"] != "" do
        from c in count_query,
          join: ch in "characters",
          on: ch.campaign_id == c.id,
          where: ch.id == ^params["character_id"]
      else
        count_query
      end

    count_query =
      if params["vehicle_id"] && params["vehicle_id"] != "" do
        from c in count_query,
          join: v in "vehicles",
          on: v.campaign_id == c.id,
          where: v.id == ^params["vehicle_id"]
      else
        count_query
      end

    count_query = apply_visibility_filter(count_query, params)
    count_query = apply_at_a_glance_filter(count_query, params)
    total_count = Repo.aggregate(count_query, :count, :id)

    # Apply pagination
    campaigns =
      query
      |> limit(^per_page)
      |> offset(^offset)
      |> Repo.all()
      |> Repo.preload([:image_positions])

    # Load image URLs for all campaigns efficiently
    campaigns_with_images = ImageLoader.load_image_urls(campaigns, "Campaign")

    # Return campaigns with pagination metadata
    %{
      campaigns: campaigns_with_images,
      meta: %{
        current_page: page,
        per_page: per_page,
        total_count: total_count,
        total_pages: div(total_count + per_page - 1, per_page)
      },
      is_autocomplete: params["autocomplete"] == "true" || params["autocomplete"] == true
    }
  end

  defp apply_visibility_filter(query, params) do
    case params["visibility"] do
      "hidden" ->
        from c in query, where: c.active == false

      "all" ->
        query

      _ ->
        # Default to visible (active) only
        from c in query, where: c.active == true
    end
  end

  defp apply_at_a_glance_filter(query, params) do
    case at_a_glance_param(params) do
      "true" ->
        from c in query, where: c.at_a_glance == true

      true ->
        from c in query, where: c.at_a_glance == true

      _ ->
        query
    end
  end

  defp at_a_glance_param(params) do
    Map.get(params, "at_a_glance")
  end

  defp parse_ids(ids_param) when is_binary(ids_param) do
    ids_param
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
  end

  defp parse_ids(ids_param) when is_list(ids_param), do: ids_param
  defp parse_ids(_), do: []

  defp parse_positive_int(nil, default, _max), do: default

  defp parse_positive_int(value, default, max) when is_integer(value) do
    if value > 0, do: min(value, max), else: default
  end

  defp parse_positive_int(value, default, max) when is_binary(value) do
    case Integer.parse(value) do
      {parsed, ""} when parsed > 0 -> min(parsed, max)
      _ -> default
    end
  end

  defp parse_positive_int(_, default, _max), do: default

  defp apply_sorting(query, params) do
    sort = params["sort"] || "created_at"
    order = if String.downcase(params["order"] || "") == "asc", do: :asc, else: :desc

    case sort do
      "name" ->
        order_by(query, [c], [{^order, fragment("LOWER(?)", c.name)}])

      "created_at" ->
        order_by(query, [c], [{^order, c.created_at}])

      "updated_at" ->
        order_by(query, [c], [{^order, c.updated_at}])

      _ ->
        order_by(query, [c], desc: c.created_at)
    end
  end

  def create_campaign(attrs \\ %{}) do
    result =
      %Campaign{}
      |> Campaign.changeset(attrs)
      |> Repo.insert()
      |> broadcast_result(:insert, &Repo.preload(&1, [:user, :members, :image_positions]))

    # Track onboarding milestone and queue seeding job
    case result do
      {:ok, campaign} ->
        ShotElixir.Models.Concerns.OnboardingTrackable.track_milestone(campaign)

        # Queue campaign seeding job (unless this is the master template)
        if campaign_seeding_enabled?() and not campaign.is_master_template do
          case %{"campaign_id" => campaign.id}
               |> ShotElixir.Workers.CampaignSeederWorker.new()
               |> Oban.insert() do
            {:ok, _job} ->
              :ok

            {:error, reason} ->
              require Logger

              Logger.error(
                "[Campaigns] Failed to queue seeding job for campaign #{campaign.id}: #{inspect(reason)}"
              )
          end
        end

        {:ok, campaign}

      error ->
        error
    end
  end

  def update_campaign(%Campaign{} = campaign, attrs) do
    # Handle user_ids separately for membership sync
    {user_ids, campaign_attrs} = Map.pop(attrs, "user_ids")

    result =
      campaign
      |> Campaign.changeset(campaign_attrs)
      |> Repo.update()
      |> broadcast_result(:update, &Repo.preload(&1, [:user, :members, :image_positions]))

    # Sync memberships if user_ids provided
    case {result, user_ids} do
      {{:ok, updated_campaign}, user_ids} when is_list(user_ids) ->
        sync_campaign_members(updated_campaign, user_ids)
        {:ok, Repo.preload(updated_campaign, [:user, :members, :image_positions], force: true)}

      _ ->
        result
    end
  end

  defp campaign_seeding_enabled? do
    config = Application.get_env(:shot_elixir, :campaign_seeding, enabled: true)
    Keyword.get(config, :enabled, true)
  end

  defp sync_campaign_members(campaign, user_ids) do
    # Normalize user_ids to strings to match UUID format from database
    normalized_user_ids = Enum.map(user_ids, &to_string/1)

    # Get current member IDs
    current_member_ids =
      campaign
      |> Repo.preload(:members)
      |> Map.get(:members)
      |> Enum.map(&to_string(&1.id))

    # Find users to add and remove
    ids_to_add = Enum.reject(normalized_user_ids, &(&1 in current_member_ids))
    ids_to_remove = Enum.reject(current_member_ids, &(&1 in normalized_user_ids))

    # Add new members
    Enum.each(ids_to_add, fn user_id ->
      case Repo.get(ShotElixir.Accounts.User, user_id) do
        nil -> :ok
        user -> add_member(campaign, user)
      end
    end)

    # Remove members
    Enum.each(ids_to_remove, fn user_id ->
      case Repo.get(ShotElixir.Accounts.User, user_id) do
        nil -> :ok
        user -> remove_member(campaign, user)
      end
    end)
  end

  def delete_campaign(%Campaign{} = campaign) do
    campaign
    |> Ecto.Changeset.change(active: false)
    |> Repo.update()
    |> broadcast_result(:delete)
  end

  def add_member(campaign, user) do
    %CampaignMembership{}
    |> CampaignMembership.changeset(%{campaign_id: campaign.id, user_id: user.id})
    |> Repo.insert()
    |> case do
      {:ok, _membership} = result ->
        broadcast_change(campaign, :update)

        # Queue email notification
        %{"type" => "joined_campaign", "user_id" => user.id, "campaign_id" => campaign.id}
        |> ShotElixir.Workers.EmailWorker.new()
        |> Oban.insert()

        result

      error ->
        error
    end
  end

  def remove_member(campaign, user) do
    query =
      from cm in CampaignMembership,
        where: cm.campaign_id == ^campaign.id and cm.user_id == ^user.id

    case Repo.delete_all(query) do
      {count, _} ->
        if count > 0 do
          broadcast_change(campaign, :update)

          # Queue email notification
          %{"type" => "removed_from_campaign", "user_id" => user.id, "campaign_id" => campaign.id}
          |> ShotElixir.Workers.EmailWorker.new()
          |> Oban.insert()
        end

        {count, nil}

      other ->
        other
    end
  end

  def is_member?(campaign_id, user_id) do
    query =
      from cm in CampaignMembership,
        where: cm.campaign_id == ^campaign_id and cm.user_id == ^user_id

    Repo.exists?(query)
  end
end
