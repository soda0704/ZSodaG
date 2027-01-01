extends RefCounted
## Compose presentation from the local or replicated pose without owning the actor.

static func update(player: GamePlayer, delta: float) -> void:
	var drag := player.get_node("ItemDrag")
	var heavy: bool = drag.is_heavy_carrying()
	var offering: bool = player.handoff.is_offering()
	var pocket: bool = player.handoff.pocket_pose()
	var climbing := player.is_climbing()
	player.body_animator.set_sleeping(player._is_sleeping_in_bunk)
	var is_remote_client_player := (
		not player.get_multiplayer().is_server() and not player.is_local_player()
	)
	var crouching := (
		player._remote_crouching
		if is_remote_client_player
		else player._is_crouching
	)
	var animation_velocity := (
		player._remote_target_velocity if is_remote_client_player else player.velocity
	)
	var horizontal_speed := Vector2(
		animation_velocity.x,
		animation_velocity.z
	).length()
	var sprinting := (
		horizontal_speed > player.walk_speed + 0.45
		if is_remote_client_player
		else player._sprint_active
	)
	var grounded := player._remote_grounded if is_remote_client_player else player.is_on_floor()
	player.body_animator.update_context(delta,{
		"velocity": animation_velocity,
		"grounded": grounded,
		"sprinting": sprinting and not crouching,
		"crouching": crouching,
		"yaw": player.rotation.y,
		"pitch": player.head.rotation.x,
		"held_item": GamePlayer.NO_ITEM if climbing or pocket or heavy else GamePlayer.FLASHLIGHT_ITEM if player._battery_flashlight_presentation else player._held_item_type,
		"offering": offering or heavy,
		"heavy_carry": heavy,
		"heavy_targets": drag.heavy_body.hand_targets(player.owner_peer_id) if heavy else {},
		"body_transform": player.get_global_transform_interpolated(),
		"offer_pocket": pocket or heavy,
		"offhand_flashlight": player.is_offhand_flashlight_drawn() and not player._battery_flashlight_presentation and not heavy and not pocket,
		"journal_phase": player._journal_phase,
		"journal_map": player._journal_map,
		"journal_loupe": player._journal_loupe,
		"journal_animation_speed": player.journal_animation_speed,
		"carrying": player.is_carrying_corpse(),
		"driving": player.is_driving(),
		"bunk_busy": player.is_bunk_busy(),
		"climbing": climbing,
		"climb_phase": player.get_node("LadderClimb").phase(),
		"reloading": player.weapon != null and player.weapon.reload_left>0.0,
		"aiming": player._aiming and not offering and not heavy
	})
	player.name_label.visible = not player.is_local_player() and not player.is_bunk_busy()
	player.name_label.position.y = lerpf(
		player.name_label.position.y,
		1.55 if crouching else 2.05,
		1.0 - exp(-10.0 * delta)
	)
