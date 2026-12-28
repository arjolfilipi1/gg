class_name RuleEngine
extends RefCounted

var board := BoardState.new()
var chain := ChainStack.new()

var player_hp: Array[int] = [20, 20]
var mana_pools: Array[Dictionary] = [{}, {}]
var hands: Array[Array] = [[], []]
var resource_rows: Array[Array] = [[], []]
var graveyards: Array[Array] = [[], []]

var active_player: int = 0
var consecutive_passes: int = 0
var round_number: int = 1
var match_ended: bool = false
# Step 1: Place a card from hand into the Resource Row to generate its mana
func commit_to_resource_row(player_id: int, card: CardTypes.CardInstance) -> bool:
	if card.zone != CardTypes.Zone.HAND or card.owner_id != player_id:
		return false
	hands[player_id].erase(card)
	resource_rows[player_id].append(card)
	card.zone = CardTypes.Zone.RESOURCE_ROW
	card.resource_turns_remaining = card.data.resourceful_turns # 0 = discard at EOT
	
	# Add mana production to persistent pool
	ManaResolver.add_to_pool(mana_pools[player_id], card.data.mana_production)
	card.mana_produced_this_turn = true
	return true
var chain_resolver := ChainResolver.new()
var set_tactics: Array[Array] = [[], []]

func set_tactic_face_down(player_id: int, card: CardTypes.CardInstance) -> bool:
	if player_id != active_player or not chain.is_empty():
		return false
	if card.owner_id != player_id or card.zone != CardTypes.Zone.HAND:
		return false
	if card.data.card_type != CardTypes.CardType.TACTIC:
		return false
	var next_pool = ManaResolver.try_pay_cost(mana_pools[player_id], card.data.mana_cost)
	if next_pool == null:
		return false
	mana_pools[player_id] = next_pool
	hands[player_id].erase(card)
	set_tactics[player_id].append(card)
	card.zone = CardTypes.Zone.SET_TACTIC
	consecutive_passes = 0
	active_player = 1 - active_player
	return true
signal deck_exhausted(player_id: int)

var decks: Array[Array] = [[], []]
var deck_out_mode: String = "LOSS" # "LOSS", "MILL_DAMAGE", or "NO_OP"
var deck_out_damage: int = 2

func get_deck_count(player_id: int) -> int:
	if player_id != 0 and player_id != 1:
		return 0
	return decks[player_id].size()

func draw_card(player_id: int, count: int = 1) -> Dictionary:
	if match_ended:
		return { "ok": false, "reason": "MATCH_ENDED", "drawn": [] }
	if player_id != 0 and player_id != 1:
		return { "ok": false, "reason": "INVALID_PLAYER", "drawn": [] }

	var drawn: Array = []
	for _i in range(count):
		if decks[player_id].is_empty():
			return _handle_deck_exhausted(player_id, drawn)

		var card: CardTypes.CardInstance = decks[player_id].pop_back()
		card.zone = CardTypes.Zone.HAND
		hands[player_id].append(card)
		drawn.append(card)

	return { "ok": true, "reason": "OK", "drawn": drawn }
var draw_per_round: int = 1

func start_match(deck_0: Array, deck_1: Array, opening_hand_size: int = 5, rng_seed: int = 0) -> void:
	match_ended = false
	consecutive_passes = 0
	round_number = 1
	active_player = 0
	player_hp = [20, 20]
	mana_pools = [{}, {}]
	hands = [[], []]
	resource_rows = [[], []]
	set_tactics = [[], []]
	graveyards = [[], []]

	var rng := RandomNumberGenerator.new()
	if rng_seed != 0:
		rng.seed = rng_seed
	else:
		rng.randomize()

	decks = [deck_0.duplicate(), deck_1.duplicate()]
	for p in [0, 1]:
		_shuffle_array(decks[p], rng)
		for card in decks[p]:
			card.zone = CardTypes.Zone.DECK
		draw_card(p, opening_hand_size)

func _shuffle_array(arr: Array, rng: RandomNumberGenerator) -> void:
	for i in range(arr.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var tmp = arr[i]
		arr[i] = arr[j]
		arr[j] = tmp
func _handle_deck_exhausted(player_id: int, drawn_so_far: Array) -> Dictionary:
	deck_exhausted.emit(player_id)

	match deck_out_mode:
		"MILL_DAMAGE":
			player_hp[player_id] = max(0, player_hp[player_id] - deck_out_damage)
			if player_hp[player_id] <= 0:
				var winner := 1 - player_id
				match_ended = true
				game_over.emit(winner)
				return { "ok": false, "reason": "DECK_OUT_LETHAL", "drawn": drawn_so_far, "winner_id": winner }
			return { "ok": false, "reason": "DECK_OUT_DAMAGE", "drawn": drawn_so_far }
		"NO_OP":
			return { "ok": false, "reason": "DECK_EMPTY", "drawn": drawn_so_far }
		_: # "LOSS"
			var winner := 1 - player_id
			match_ended = true
			game_over.emit(winner)
			return { "ok": false, "reason": "DECK_OUT_LOSS", "drawn": drawn_so_far, "winner_id": winner }
func activate_tactic(
	player_id: int,
	card: CardTypes.CardInstance,
	mode: int,
	target_pos: Vector2i,
	event_name: String = "",
	event_ctx: Dictionary = {}
	) -> bool:
	var in_response := not chain.is_empty()
	var legal_modes := TacticRules.get_available_modes(self, player_id, card, in_response, event_name, event_ctx)
	if mode not in legal_modes:
		return false

	var effective_speed := card.data.spell_speed
	match mode:
		TacticRules.ActivationMode.SET_FREE:
			set_tactics[player_id].erase(card)
		TacticRules.ActivationMode.HAND_CONDITIONAL:
			var next_pool = ManaResolver.try_pay_cost(mana_pools[player_id], card.data.mana_cost)
			if next_pool == null:
				return false
			mana_pools[player_id] = next_pool
			hands[player_id].erase(card)
		TacticRules.ActivationMode.HARD_CAST_SS1:
			var next_pool = ManaResolver.try_pay_cost(mana_pools[player_id], card.data.mana_cost)
			if next_pool == null:
				return false
			mana_pools[player_id] = next_pool
			hands[player_id].erase(card)
			resource_rows[player_id].erase(card)
			effective_speed = 1

	var item := ChainStack.StackItem.new()
	item.card = card
	item.spell_speed = effective_speed
	item.caster_id = player_id
	item.target_pos = target_pos

	if mode == TacticRules.ActivationMode.HARD_CAST_SS1:
		if not chain_resolver.open_chain(self, item):
			return false
		chain_resolver.resolve_all(self)
		consecutive_passes = 0
		active_player = 1 - active_player
		return true

	# Response activation onto an open chain
	if player_id != chain_resolver.priority_player:
		return false
	if not chain.push_item(item):
		return false
	chain_resolver.priority_player = 1 - player_id
	chain_resolver.consecutive_chain_passes = 0
	return true

func play_card_to_chain(player_id: int, card: CardTypes.CardInstance, target_pos: Vector2i) -> bool:
	if player_id != active_player or not chain.is_empty():
		return false
	if card.owner_id != player_id:
		return false
	if card.zone != CardTypes.Zone.HAND and card.zone != CardTypes.Zone.RESOURCE_ROW:
		return false
	if card.data.card_type == CardTypes.CardType.UNIT:
		if not BoardState.is_in_player_half(target_pos, player_id) or board.is_occupied(target_pos):
			return false
	var next_pool = ManaResolver.try_pay_cost(mana_pools[player_id], card.data.mana_cost)
	if next_pool == null:
		return false
		
	mana_pools[player_id] = next_pool
	hands[player_id].erase(card)
	resource_rows[player_id].erase(card)
	
	var item := ChainStack.StackItem.new()
	item.card = card
	item.spell_speed = card.data.spell_speed
	item.caster_id = player_id
	item.target_pos = target_pos
	
	if not chain_resolver.open_chain(self, item):
		return false
		
	# Optional fast path: SS1 cards cannot be responded to, so resolve immediately
	if card.data.spell_speed <= 1:
		chain_resolver.resolve_all(self)
		active_player = 1 - active_player
	consecutive_passes = 0
	return true
# Step 2: Play a card from Hand OR directly from the Resource Row
func play_card(player_id: int, card: CardTypes.CardInstance, target_pos: Vector2i) -> bool:
	if card.owner_id != player_id:
		return false
	if card.zone != CardTypes.Zone.HAND and card.zone != CardTypes.Zone.RESOURCE_ROW:
		return false
	if not chain.can_respond_with(card.data.spell_speed):
		return false
		
	var next_pool = ManaResolver.try_pay_cost(mana_pools[player_id], card.data.mana_cost)
	if next_pool == null:
		return false
		
	if card.data.card_type == CardTypes.CardType.UNIT:
		if not BoardState.is_in_player_half(target_pos, player_id) or board.is_occupied(target_pos):
			return false
			
	# Deduct mana and move out of current zone
	mana_pools[player_id] = next_pool
	if card.zone == CardTypes.Zone.HAND:
		hands[player_id].erase(card)
	else:
		resource_rows[player_id].erase(card)
		
	# Push to chain (if unit, resolve on pop; or resolve immediately if SS1 and empty)
	var item := ChainStack.StackItem.new()
	item.card = card
	item.spell_speed = card.data.spell_speed
	item.caster_id = player_id
	item.target_pos = target_pos
	chain.push_item(item)
	
	consecutive_passes = 0
	return true

# Step 3: Alternating unit activation (Move OR Attack, not both)
func unit_move(player_id: int, unit: CardTypes.CardInstance, dest: Vector2i) -> bool:
	if player_id != active_player or not chain.is_empty():
		return false
	if match_ended:
		return false
	if unit.owner_id != player_id or unit.summoned_this_turn or unit.has_acted_this_round:
		return false
	if dest not in board.get_valid_moves(unit):
		return false
		
	board.tiles.erase(unit.grid_pos)
	unit.grid_pos = dest
	board.tiles[dest] = unit
	unit.has_acted_this_round = true
	
	_switch_active_player()
	return true

func pass_activation(player_id: int) -> void:
	if player_id != active_player:
		return
	consecutive_passes += 1
	if consecutive_passes >= 2:
		_end_round()
	else:
		active_player = 1 - active_player

func _switch_active_player() -> void:
	consecutive_passes = 0
	active_player = 1 - active_player

func _end_round() -> void:
	if match_ended:
		return
	consecutive_passes = 0
	round_number += 1

	# 1. Process Resource Rows
	for p in [0, 1]:
		var to_discard: Array = []
		for card in resource_rows[p]:
			if card.resource_turns_remaining > 0:
				card.resource_turns_remaining -= 1
				card.mana_produced_this_turn = false
			else:
				to_discard.append(card)
		for card in to_discard:
			resource_rows[p].erase(card)
			graveyards[p].append(card)
			card.zone = CardTypes.Zone.GRAVEYARD

	# 2. Reset board units for the new round
	for unit in board.tiles.values():
		unit.summoned_this_turn = false
		unit.has_acted_this_round = false

	# 3. Round draw (bail out if deck-out ends the match)
	if draw_per_round > 0:
		for p in [0, 1]:
			var res := draw_card(p, draw_per_round)
			if not res.get("ok", false) and res.get("reason", "") in ["DECK_OUT_LOSS", "DECK_OUT_LETHAL"]:
				return
signal combat_resolved(event: Dictionary)
signal game_over(winner_id: int)

func can_unit_act(player_id: int, unit: CardTypes.CardInstance) -> bool:
	if player_id != active_player or not chain.is_empty():
		return false
	if unit == null or unit.owner_id != player_id or unit.zone != CardTypes.Zone.BOARD:
		return false
	if unit.data.card_type != CardTypes.CardType.UNIT:
		return false
	if unit.summoned_this_turn or unit.has_acted_this_round:
		return false
	return true

func unit_attack(player_id: int, attacker: CardTypes.CardInstance, target_pos: Vector2i) -> Dictionary:
	if match_ended:
		return { "ok": false, "reason": "MATCH_ENDED" }
	if not can_unit_act(player_id, attacker):
		return { "ok": false, "reason": "INVALID_ACTOR" }
	if not BoardState.is_in_bounds(target_pos):
		return { "ok": false, "reason": "OUT_OF_BOUNDS" }

	var defender := board.get_unit_at(target_pos)
	if defender == null or defender.owner_id == player_id:
		return { "ok": false, "reason": "INVALID_TARGET" }

	var dist := BoardState.chebyshev_dist(attacker.grid_pos, target_pos)
	if dist > attacker.data.attack_range:
		return { "ok": false, "reason": "OUT_OF_RANGE" }
	if board.is_blocked_by_ally(attacker.grid_pos, target_pos, player_id):
		return { "ok": false, "reason": "BLOCKED_BY_ALLY" }

	var atk_damage = max(0, attacker.current_atk)
	defender.current_hp -= atk_damage

	var defender_died := false
	if defender.current_hp <= 0:
		defender_died = true
		_destroy_unit(defender)

	attacker.has_acted_this_round = true
	_switch_active_player()

	var event := {
		"ok": true,
		"type": "UNIT_ATTACK",
		"attacker": attacker,
		"defender": defender,
		"damage": atk_damage,
		"defender_died": defender_died
	}
	combat_resolved.emit(event)
	return event

func attack_player(player_id: int, attacker: CardTypes.CardInstance, target_player_id: int) -> Dictionary:
	if match_ended:
		return { "ok": false, "reason": "MATCH_ENDED" }
	if not can_unit_act(player_id, attacker):
		return { "ok": false, "reason": "INVALID_ACTOR" }
	if target_player_id == player_id or (target_player_id != 0 and target_player_id != 1):
		return { "ok": false, "reason": "INVALID_TARGET" }
	if not board.can_attack_player(attacker, target_player_id):
		return { "ok": false, "reason": "OUT_OF_RANGE_OR_BLOCKED" }

	var dmg = max(0, attacker.current_atk)
	player_hp[target_player_id] = max(0, player_hp[target_player_id] - dmg)

	attacker.has_acted_this_round = true
	var winner := -1
	if player_hp[target_player_id] <= 0:
		winner = player_id
		game_over.emit(winner)
	else:
		_switch_active_player()

	var event := {
		"ok": true,
		"type": "DIRECT_ATTACK",
		"attacker": attacker,
		"target_player_id": target_player_id,
		"damage": dmg,
		"target_hp": player_hp[target_player_id],
		"winner_id": winner
	}
	combat_resolved.emit(event)
	return event

func _destroy_unit(unit: CardTypes.CardInstance) -> void:
	if board.tiles.get(unit.grid_pos, null) == unit:
		board.tiles.erase(unit.grid_pos)
	unit.grid_pos = Vector2i(-1, -1)
	unit.zone = CardTypes.Zone.GRAVEYARD
	if unit not in graveyards[unit.owner_id]:
		graveyards[unit.owner_id].append(unit)
