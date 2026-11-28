defmodule ShotElixirWeb.Api.V2.FightView do
  def render("index.json", %{
        fights: fights,
        meta: meta,
        seasons: seasons,
        is_autocomplete: is_autocomplete
      }) do
    image_maps = if is_autocomplete, do: nil, else: batch_load_nested_image_urls(fights)

    %{
      fights:
        Enum.map(fights, fn fight ->
          if is_autocomplete do
            render_fight_autocomplete(fight)
          else
            render_fight(fight, image_maps)
          end
        end),
      seasons: seasons,
      meta: meta
    }
  end

  # Fallback for backward compatibility
  def render("index.json", %{fights: fights, meta: meta}) do
    image_maps = batch_load_nested_image_urls(fights)

    %{
      fights: Enum.map(fights, &render_fight(&1, image_maps)),
      meta: meta
    }
  end

  def render("show.json", %{fight: fight}) do
    render_fight_detailed(fight)
  end

  def render("error.json", %{errors: errors}) do
    %{
      success: false,
      errors: translate_errors(errors)
    }
  end

  def render("error.json", %{error: error}) do
    %{
      success: false,
      errors: %{base: [error]}
    }
  end

  def render("error.json", %{changeset: changeset}) do
    %{
      errors:
        Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
          Enum.reduce(opts, msg, fn {key, value}, acc ->
            String.replace(acc, "%{#{key}}", to_string(value))
          end)
        end)
    }
  end

  @doc """
  Render a fight for search results or index listings.
  Public function for use by SearchView and other views.
  """
  def render_for_index(fight), do: render_fight(fight)

  defp render_fight(fight, image_maps \\ nil) do
    image_maps = image_maps || batch_load_nested_image_urls([fight])

    %{
      id: fight.id,
      name: fight.name,
      description: fight.description,
      image_url: get_image_url(fight),
      created_at: fight.created_at,
      updated_at: fight.updated_at,
      active: fight.active,
      sequence: fight.sequence,
      characters: render_characters_if_loaded(fight, image_maps.characters),
      character_ids: get_character_ids(fight),
      vehicles: render_vehicles_if_loaded(fight),
      vehicle_ids: get_vehicle_ids(fight),
      adventures: render_adventures_if_loaded(fight, image_maps.adventures),
      adventure_ids: get_adventure_ids(fight),
      entity_class: "Fight",
      started_at: fight.started_at,
      ended_at: fight.ended_at,
      season: fight.season,
      session: fight.session,
      at_a_glance: fight.at_a_glance,
      campaign_id: fight.campaign_id,
      user_id: fight.user_id,
      solo_mode: fight.solo_mode,
      solo_player_character_ids: fight.solo_player_character_ids || [],
      solo_behavior_type: fight.solo_behavior_type,
      image_positions: []
    }
  end

  defp batch_load_nested_image_urls(fights) do
    character_ids =
      fights
      |> Enum.flat_map(fn fight ->
        case Map.get(fight, :shots) do
          shots when is_list(shots) ->
            Enum.reduce(shots, [], fn shot, acc ->
              case Map.get(shot, :character) do
                %{id: id} = char when is_binary(id) ->
                  if is_nil(Map.get(char, :image_url)), do: [id | acc], else: acc

                _ ->
                  acc
              end
            end)

          _ ->
            []
        end
      end)
      |> Enum.uniq()

    adventure_ids =
      fights
      |> Enum.flat_map(fn fight ->
        case Map.get(fight, :adventure_fights) do
          afs when is_list(afs) ->
            Enum.reduce(afs, [], fn af, acc ->
              case Map.get(af, :adventure) do
                %{id: id} = adv when is_binary(id) ->
                  if is_nil(Map.get(adv, :image_url)), do: [id | acc], else: acc

                _ ->
                  acc
              end
            end)

          _ ->
            []
        end
      end)
      |> Enum.uniq()

    %{
      characters: ShotElixir.ActiveStorage.get_image_urls_for_records("Character", character_ids),
      adventures: ShotElixir.ActiveStorage.get_image_urls_for_records("Adventure", adventure_ids)
    }
  end

  # Minimal version for autocomplete requests (Rails FightLiteSerializer)
  defp render_fight_autocomplete(fight) do
    %{
      id: fight.id,
      name: fight.name,
      image_url: get_image_url(fight),
      entity_class: "Fight"
    }
  end

  defp render_fight_detailed(fight) do
    base = render_fight(fight)

    # Add image positions if loaded
    image_positions =
      case Map.get(fight, :image_positions) do
        %Ecto.Association.NotLoaded{} -> []
        nil -> []
        positions -> Enum.map(positions, &render_image_position/1)
      end

    Map.merge(base, %{
      image_positions: image_positions
    })
  end

  defp render_characters_if_loaded(fight, character_image_urls) do
    # Get characters from shots to preserve duplicates (same character can have multiple shots)
    case Map.get(fight, :shots) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      shots ->
        shots
        |> Enum.map(& &1.character)
        |> Enum.filter(&match?(%{id: id} when not is_nil(id), &1))
        |> Enum.map(&render_character_autocomplete(&1, character_image_urls))
    end
  end

  defp render_vehicles_if_loaded(fight) do
    # Get vehicles from shots to preserve duplicates (same vehicle can have multiple shots)
    case Map.get(fight, :shots) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      shots ->
        shots
        |> Enum.map(& &1.vehicle)
        |> Enum.filter(&match?(%{id: id} when not is_nil(id), &1))
        |> Enum.map(&render_vehicle_lite/1)
    end
  end

  defp get_character_ids(fight) do
    # Get character IDs from shots to preserve duplicates (same character can have multiple shots)
    case Map.get(fight, :shots) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      shots ->
        shots
        |> Enum.map(& &1.character_id)
        |> Enum.reject(&is_nil/1)
    end
  end

  defp get_vehicle_ids(fight) do
    # Get vehicle IDs from shots to preserve duplicates (same vehicle can have multiple shots)
    case Map.get(fight, :shots) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      shots ->
        shots
        |> Enum.map(& &1.vehicle_id)
        |> Enum.reject(&is_nil/1)
    end
  end

  defp render_adventures_if_loaded(fight, adventure_image_urls) do
    case Map.get(fight, :adventure_fights) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      adventure_fights ->
        adventure_fights
        |> Enum.map(& &1.adventure)
        |> Enum.filter(&match?(%{id: id} when not is_nil(id), &1))
        |> Enum.map(&render_adventure_lite(&1, adventure_image_urls))
    end
  end

  defp get_adventure_ids(fight) do
    case Map.get(fight, :adventure_fights) do
      %Ecto.Association.NotLoaded{} ->
        []

      nil ->
        []

      adventure_fights ->
        adventure_fights
        |> Enum.map(& &1.adventure_id)
        |> Enum.reject(&is_nil/1)
    end
  end

  defp render_adventure_lite(adventure, adventure_image_urls) do
    %{
      id: adventure.id,
      name: adventure.name,
      image_url: Map.get(adventure, :image_url) || Map.get(adventure_image_urls, adventure.id),
      entity_class: "Adventure"
    }
  end

  defp render_character_autocomplete(character, character_image_urls) do
    %{
      id: character.id,
      name: character.name,
      image_url: Map.get(character, :image_url) || Map.get(character_image_urls, character.id),
      entity_class: "Character"
    }
  end

  defp render_vehicle_lite(vehicle) do
    %{
      id: vehicle.id,
      name: vehicle.name,
      entity_class: "Vehicle"
    }
  end

  defp render_image_position(position) do
    %{
      id: position.id,
      context: position.context,
      x_position: position.x_position,
      y_position: position.y_position,
      style_overrides: position.style_overrides
    }
  end

  # Rails-compatible image URL handling
  defp get_image_url(record) when is_map(record) do
    # Check if image_url is already in the record (pre-loaded)
    case Map.get(record, :image_url) do
      nil ->
        # Try to get entity type from struct, fallback to nil if plain map
        entity_type =
          case Map.get(record, :__struct__) do
            # Plain map, skip ActiveStorage lookup
            nil -> nil
            struct_module -> struct_module |> Module.split() |> List.last()
          end

        if entity_type && Map.get(record, :id) do
          ShotElixir.ActiveStorage.get_image_url(entity_type, record.id)
        else
          nil
        end

      url ->
        url
    end
  end

  defp get_image_url(_), do: nil

  defp translate_errors(changeset) when is_map(changeset) do
    if Map.has_key?(changeset, :errors) do
      Ecto.Changeset.traverse_errors(changeset, fn {msg, opts} ->
        Enum.reduce(opts, msg, fn {key, value}, acc ->
          String.replace(acc, "%{#{key}}", to_string(value))
        end)
      end)
    else
      changeset
    end
  end

  defp translate_errors(errors), do: errors
end
