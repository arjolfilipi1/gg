class_name BoardState
extends RefCounted

const COLS := 5
const ROWS := 4

# Virtual positions for direct player attacks (middle column just past the back row)
const PLAYER_POS := {
	0: Vector2i(2, -1), # Bottom player (controls rows 0 and 1)
	1: Vector2i(2, 4)   # Top player (controls rows 2 and 3)
}

# Dictionary mapping Vector2i -> CardInstance
var tiles: Dictionary = {}

static func is_in_bounds(pos: Vector2i) -> bool:
	return pos.x >= 0 and pos.x < COLS and pos.y >= 0 and pos.y < ROWS

static func is_in_player_half(pos: Vector2i, player_id: int) -> bool:
	if not is_in_bounds(pos):
		return false
	return (pos.y <= 1) if player_id == 0 else (pos.y >= 2)

# Chebyshev distance (diagonals count as 1)
static func chebyshev_dist(a: Vector2i, b: Vector2i) -> int:
	return max(abs(a.x - b.x), abs(a.y - b.y))

func get_unit_at(pos: Vector2i) -> CardTypes.CardInstance:
	return tiles.get(pos, null)

func is_occupied(pos: Vector2i) -> bool:
	return tiles.has(pos)

# Line-of-sight / blocking check: returns true if an ally sits strictly between `from` and `to`
func is_blocked_by_ally(from: Vector2i, to: Vector2i, owner_id: int) -> bool:
	var step := Vector2i(sign(to.x - from.x), sign(to.y - from.y))
	var curr := from + step
	while curr != to:
		if not is_in_bounds(curr):
			break
		var blocker := get_unit_at(curr)
		if blocker != null and blocker.owner_id == owner_id:
			return true
		curr += step
	return false

func get_valid_moves(unit: CardTypes.CardInstance) -> Array[Vector2i]:
	var moves: Array[Vector2i] = []
	var range_val := unit.data.move_range
	for x in range(max(0, unit.grid_pos.x - range_val), min(COLS, unit.grid_pos.x + range_val + 1)):
		for y in range(max(0, unit.grid_pos.y - range_val), min(ROWS, unit.grid_pos.y + range_val + 1)):
			var target := Vector2i(x, y)
			if target == unit.grid_pos or is_occupied(target):
				continue
			if chebyshev_dist(unit.grid_pos, target) <= range_val:
				if not is_blocked_by_ally(unit.grid_pos, target, unit.owner_id):
					moves.append(target)
	return moves

func can_attack_player(unit: CardTypes.CardInstance, enemy_id: int) -> bool:
	var enemy_pos: Vector2i = PLAYER_POS[enemy_id]
	if chebyshev_dist(unit.grid_pos, enemy_pos) > unit.data.attack_range:
		return false
	return not is_blocked_by_ally(unit.grid_pos, enemy_pos, unit.owner_id)
