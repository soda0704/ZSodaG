extends RefCounted
## Rules for older item layouts. The session owns spawning and replication.

static func has_fuse(checkpoint: Dictionary) -> bool:
	for equipment: Dictionary in (checkpoint.get("players", {}) as Dictionary).values():
		if StringName(equipment.get("held_item", &"")) == GamePlayer.FUSE_ITEM:
			return true
	for pickup: Dictionary in checkpoint.get("pickups", []):
		if StringName(pickup.get("item_type", &"")) == GamePlayer.FUSE_ITEM:
			return true
	return false


static func is_original_fuel_location(position: Vector3) -> bool:
	return position.y < 1.0 and position.x > -3.9 and position.x < -1.5 and position.z > 18.6 and position.z < 20.6


static func relocate(item: StringName, original: Transform3D, flashlight_spawn: Transform3D) -> Transform3D:
	# Only relocate uncollected props still at their original authored locations.
	# Inventory, cabin cargo and items carried elsewhere keep their saved state.
	var moves := [
		[&"pistol", Vector3(-29.7, 1.1, 7.05), BaseBlockoutRuntime.WEAPON_LOOT[0]],
		[&"m4a1", Vector3(-7.35, 1.25, 22.5), BaseBlockoutRuntime.WEAPON_LOOT[1]],
		[&"kitchen_knife", Vector3(11.6, 1.08, -7.35), BaseBlockoutRuntime.WEAPON_LOOT[2]],
		[&"rifle_magazine", Vector3(-7.35, 1.2, 23.2), BaseBlockoutRuntime.WEAPON_LOOT[5]],
		[&"tape", Vector3(-7, 1.2, 22.8), BaseBlockoutRuntime.TOOL_LOOT[1]],
	]
	for move: Array in moves:
		if item == move[0] and original.origin.distance_to(move[1]) < 0.65:
			return BaseBlockoutRuntime.loot_transform(move[2])
	if item == GamePlayer.FLASHLIGHT_ITEM and original.origin.distance_to(Vector3(4.8, 0.1, -4.8)) < 0.7:
		var result := flashlight_spawn
		result.origin.x += clampf(original.origin.x - 4.6, 0.0, 0.4)
		return result
	return original
