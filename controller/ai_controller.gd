class_name AIController
extends RefCounted

const KO_BONUS := 100
const DIRECT_LANE_COL := 2

func choose_turn_action(engine: RuleEngine, player_id: int = 1) -> Dictionary:
	if engine == null or not engine.chain.is_empty():
		return { "action": "PASS" }
	if engine == null or engine.match_ended or not engine.chain.is_empty():
		return { "action": "PASS" }
	var enemy_id := 1 - player_id
	var enemy_player_pos: Vector2i = BoardState.PLAYER_POS.get(enemy_id, Vector2i(DIRECT_LANE_COL, -1))
	var ready_units := _get_ready_units(engine, player_id)

	# 1. Lethal direct-attack check (highest priority)
	for unit in ready_units:
		if engine.board.can_attack_player(unit, enemy_id) and unit.current_atk >= engine.player_hp[enemy_id]:
			return { "action": "ATTACK_PLAYER", "unit": unit, "target_player_id": enemy_id }

	# 2. Best KO / favorable unit trade
	var best_attack := _pick_best_unit_attack(engine, player_id, ready_units)
	if not best_attack.is_empty():
		return best_attack

	# 3. Advance toward middle-column direct lane
	var best_move := _pick_best_move(engine, player_id, ready_units, enemy_player_pos)
	if not best_move.is_empty():
		return best_move

	# 4. Resource Row & Unit Deployment
	var hand: Array = engine.hands[player_id]
	var affordable_units := _get_affordable_units(engine, player_id, hand)
	var highest_val_card := _pick_highest_value_card(hand)

	if highest_val_card != null and not _can_afford_card(engine, player_id, highest_val_card):
		var resource_candidate := _pick_resource_candidate(hand, highest_val_card)
		if resource_candidate != null:
			return { "action": "COMMIT_RESOURCE", "card": resource_candidate }

	if not affordable_units.is_empty():
		var deploy_unit: CardTypes.CardInstance = affordable_units[0]
		var deploy_tile := _pick_deploy_tile(engine, player_id)
		if deploy_tile != Vector2i(-1, -1):
			return { "action": "PLAY_CARD", "card": deploy_unit, "target_pos": deploy_tile }

	# Optional: set a Tactic face-down if affordable and no unit deployment occurred
	for card in hand:
		if card.data.card_type == CardTypes.CardType.TACTIC and _can_afford_card(engine, player_id, card):
			if engine.set_tactics[player_id].size() < 2:
				return { "action": "SET_TACTIC", "card": card }

	# 5. Fallback: pass activation to advance toward round end
	return { "action": "PASS" }

func choose_chain_response(engine: RuleEngine, player_id: int, pending_response: Dictionary) -> Dictionary:
	if engine == null or engine.chain.is_empty():
		return { "action": "PASS" }
	if engine == null or engine.match_ended or not engine.chain.is_empty():
		return { "action": "PASS" }
	var ev_name: String = pending_response.get("event_name", "")
	var ev_ctx: Dictionary = pending_response.get("event_ctx", {})
	var top_item: ChainStack.StackItem = engine.chain.stack.back()
	var is_high_impact := _is_high_impact_stack_item(top_item)

	var best_set_free: Dictionary = {}
	var best_hand_cond: Dictionary = {}

	for zone_list in [engine.set_tactics[player_id], engine.hands[player_id]]:
		for card in zone_list:
			var modes := TacticRules.get_available_modes(engine, player_id, card, true, ev_name, ev_ctx)
			if modes.is_empty():
				continue

			var target_pos := _infer_chain_target(engine, player_id, top_item)

			if TacticRules.ActivationMode.SET_FREE in modes and is_high_impact:
				if best_set_free.is_empty():
					best_set_free = {
						"action": "RESPOND",
						"card": card,
						"mode": TacticRules.ActivationMode.SET_FREE,
						"target_pos": target_pos
					}

			if TacticRules.ActivationMode.HAND_CONDITIONAL in modes and is_high_impact:
				if _should_spend_hand_conditional(engine, player_id, card, top_item) and best_hand_cond.is_empty():
					best_hand_cond = {
						"action": "RESPOND",
						"card": card,
						"mode": TacticRules.ActivationMode.HAND_CONDITIONAL,
						"target_pos": target_pos
					}

	if not best_set_free.is_empty():
		return best_set_free
	if not best_hand_cond.is_empty():
		return best_hand_cond
	return { "action": "PASS" }

func _get_ready_units(engine: RuleEngine, player_id: int) -> Array[CardTypes.CardInstance]:
	var units: Array[CardTypes.CardInstance] = []
	for unit in engine.board.tiles.values():
		if engine.can_unit_act(player_id, unit):
			units.append(unit)
	return units

func _pick_best_unit_attack(
	engine: RuleEngine,
	player_id: int,
	ready_units: Array[CardTypes.CardInstance]
) -> Dictionary:
	var best_score := 0
	var best_cmd := {}

	for attacker in ready_units:
		for pos in engine.board.tiles.keys():
			var defender: CardTypes.CardInstance = engine.board.tiles[pos]
			if defender == null or defender.owner_id == player_id:
				continue
			var dist := BoardState.chebyshev_dist(attacker.grid_pos, pos)
			if dist > attacker.data.attack_range:
				continue
			if engine.board.is_blocked_by_ally(attacker.grid_pos, pos, player_id):
				continue

			var defender_dies :bool= defender.current_hp <= max(0, attacker.current_atk)
			var score := defender.current_atk * 10
			if defender_dies:
				score += KO_BONUS
			else:
				score -= attacker.current_atk * 8

			if score > best_score:
				best_score = score
				best_cmd = {
					"action": "ATTACK_UNIT",
					"unit": attacker,
					"target_pos": pos
				}

	return best_cmd

func _pick_best_move(
	engine: RuleEngine,
	player_id: int,
	ready_units: Array[CardTypes.CardInstance],
	enemy_player_pos: Vector2i
) -> Dictionary:
	var best_score := -999999
	var best_cmd := {}

	for unit in ready_units:
		var current_dist := BoardState.chebyshev_dist(unit.grid_pos, enemy_player_pos)
		for dest in engine.board.get_valid_moves(unit):
			var next_dist := BoardState.chebyshev_dist(dest, enemy_player_pos)
			var score := (current_dist - next_dist) * 25
			if dest.y == 1 or dest.y == 2:
				score += 15
			if dest.x == DIRECT_LANE_COL:
				score += 10
			if score > best_score:
				best_score = score
				best_cmd = {
					"action": "MOVE",
					"unit": unit,
					"dest": dest
				}

	return best_cmd

func _get_affordable_units(engine: RuleEngine, player_id: int, hand: Array) -> Array[CardTypes.CardInstance]:
	var units: Array[CardTypes.CardInstance] = []
	for card in hand:
		if card.data.card_type == CardTypes.CardType.UNIT and _can_afford_card(engine, player_id, card):
			units.append(card)
	units.sort_custom(func(a: CardTypes.CardInstance, b: CardTypes.CardInstance) -> bool:
		return _card_value(a) > _card_value(b)
	)
	return units

func _pick_highest_value_card(hand: Array) -> CardTypes.CardInstance:
	var best: CardTypes.CardInstance = null
	var best_val := -1
	for card in hand:
		var val := _card_value(card)
		if val > best_val:
			best_val = val
			best = card
	return best

func _pick_resource_candidate(hand: Array, protect_card: CardTypes.CardInstance) -> CardTypes.CardInstance:
	var best: CardTypes.CardInstance = null
	var best_score := 999999
	for card in hand:
		if card == protect_card:
			continue
		var score := _card_value(card)
		if card.data.resourceful_turns > 0:
			score -= 20
		if card.data.mana_production.is_empty():
			score += 50
		if score < best_score:
			best_score = score
			best = card
	return best

func _pick_deploy_tile(engine: RuleEngine, player_id: int) -> Vector2i:
	var preferred_rows := [2, 3] if player_id == 1 else [1, 0]
	var col_order := [2, 1, 3, 0, 4]
	for y in preferred_rows:
		for x in col_order:
			var pos := Vector2i(x, y)
			if BoardState.is_in_player_half(pos, player_id) and not engine.board.is_occupied(pos):
				return pos
	return Vector2i(-1, -1)

func _can_afford_card(engine: RuleEngine, player_id: int, card: CardTypes.CardInstance) -> bool:
	return ManaResolver.try_pay_cost(engine.mana_pools[player_id], card.data.mana_cost) != null

func _card_value(card: CardTypes.CardInstance) -> int:
	match card.data.card_type:
		CardTypes.CardType.UNIT:
			return card.data.attack * 3 + card.data.max_hp * 2
		CardTypes.CardType.TACTIC:
			return 18
		_:
			return 12

func _is_high_impact_stack_item(top_item: ChainStack.StackItem) -> bool:
	if top_item == null or top_item.card == null:
		return false
	if top_item.card.data.card_type == CardTypes.CardType.SPELL:
		return true
	if top_item.card.data.card_type == CardTypes.CardType.UNIT:
		var total_cost := 0
		for v in top_item.card.data.mana_cost.values():
			total_cost += int(v)
		return total_cost >= 3
	return false

func _should_spend_hand_conditional(
	engine: RuleEngine,
	player_id: int,
	card: CardTypes.CardInstance,
	top_item: ChainStack.StackItem
) -> bool:
	var remaining = ManaResolver.try_pay_cost(engine.mana_pools[player_id], card.data.mana_cost)
	if remaining == null:
		return false
	for other in engine.hands[player_id]:
		if other != card and ManaResolver.try_pay_cost(remaining, other.data.mana_cost) != null:
			return true
	if top_item != null and engine.board.is_in_bounds(top_item.target_pos):
		var target := engine.board.get_unit_at(top_item.target_pos)
		if target != null and target.owner_id == player_id and target.current_hp >= 4:
			return true
	return false

func _infer_chain_target(engine: RuleEngine, player_id: int, top_item: ChainStack.StackItem) -> Vector2i:
	if top_item != null and engine.board.is_in_bounds(top_item.target_pos):
		return top_item.target_pos
	for pos in engine.board.tiles.keys():
		var unit: CardTypes.CardInstance = engine.board.tiles[pos]
		if unit != null and unit.owner_id != player_id:
			return pos
	return Vector2i.ZERO
