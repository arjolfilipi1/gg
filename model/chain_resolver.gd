class_name ChainResolver
extends RefCounted

signal chain_resolved(events: Array)

var priority_player: int = 0
var consecutive_chain_passes: int = 0

func open_chain(engine, first_item: ChainStack.StackItem) -> bool:
	if not engine.chain.is_empty():
		return false
	if not engine.chain.push_item(first_item):
		return false
	priority_player = 1 - first_item.caster_id
	consecutive_chain_passes = 0
	return true

func respond_with_card(engine, player_id: int, card: CardTypes.CardInstance, target_pos: Vector2i) -> bool:
	if player_id != priority_player or engine.chain.is_empty():
		return false
	if not engine.chain.can_respond_with(card.data.spell_speed):
		return false
	var next_pool = ManaResolver.try_pay_cost(engine.mana_pools[player_id], card.data.mana_cost)
	if next_pool == null:
		return false
		
	engine.mana_pools[player_id] = next_pool
	_remove_from_source_zone(engine, card)
	
	var item := ChainStack.StackItem.new()
	item.card = card
	item.spell_speed = card.data.spell_speed
	item.caster_id = player_id
	item.target_pos = target_pos
	engine.chain.push_item(item)
	
	priority_player = 1 - player_id
	consecutive_chain_passes = 0
	return true

func pass_priority(engine, player_id: int) -> Array:
	if player_id != priority_player or engine.chain.is_empty():
		return []
	consecutive_chain_passes += 1
	if consecutive_chain_passes >= 2:
		return resolve_all(engine)
	priority_player = 1 - priority_player
	return []

func resolve_all(engine) -> Array:
	var events: Array = []
	var negated_uids: Dictionary = {}
	
	while not engine.chain.is_empty():
		var item: ChainStack.StackItem = engine.chain.pop_next()
		if negated_uids.has(item.card.uid):
			_send_to_graveyard(engine, item.card)
			events.append({ "type": "NEGATED", "card": item.card })
			continue
			
		match item.card.data.card_type:
			CardTypes.CardType.UNIT:
				events.append(_resolve_unit(engine, item))
			CardTypes.CardType.SPELL:
				events.append(_resolve_spell(engine, item, negated_uids))
			CardTypes.CardType.TACTIC:
				events.append(_resolve_tactic(engine, item, negated_uids))
				
	consecutive_chain_passes = 0
	chain_resolved.emit(events)
	return events

func _resolve_unit(engine, item: ChainStack.StackItem) -> Dictionary:
	var unit := item.card
	if not BoardState.is_in_player_half(item.target_pos, item.caster_id) or engine.board.is_occupied(item.target_pos):
		_send_to_graveyard(engine, unit)
		return { "type": "SUMMON_FIZZLED", "card": unit, "pos": item.target_pos }
		
	unit.zone = CardTypes.Zone.BOARD
	unit.grid_pos = item.target_pos
	unit.current_hp = unit.data.max_hp
	unit.current_atk = unit.data.attack
	unit.summoned_this_turn = not unit.data.keywords.has("haste")
	unit.has_acted_this_round = false
	engine.board.tiles[item.target_pos] = unit
	return { "type": "UNIT_SUMMONED", "card": unit, "pos": item.target_pos }

func _resolve_spell(engine, item: ChainStack.StackItem, negated_uids: Dictionary) -> Dictionary:
	var effects: Array = item.card.data.get_meta("effects", [])
	var applied := _apply_effects(engine, item, effects, negated_uids)
	_send_to_graveyard(engine, item.card)
	return { "type": "SPELL_RESOLVED", "card": item.card, "effects": applied }

func _resolve_tactic(engine, item: ChainStack.StackItem, negated_uids: Dictionary) -> Dictionary:
	var effects: Array = item.card.data.get_meta("effects", [])
	var applied := _apply_effects(engine, item, effects, negated_uids)
	_send_to_graveyard(engine, item.card)
	return { "type": "TACTIC_RESOLVED", "card": item.card, "effects": applied }

func _apply_effects(engine, item: ChainStack.StackItem, effects: Array, negated_uids: Dictionary) -> Array:
	var applied: Array = []
	for eff in effects:
		if typeof(eff) != TYPE_DICTIONARY:
			continue
		var op := str(eff.get("op", ""))
		var amount := int(eff.get("amount", 0))
		match op:
			"DAMAGE_UNIT":
				var target :CardTypes.CardInstance= engine.board.get_unit_at(item.target_pos)
				if target != null:
					target.current_hp -= amount
					applied.append({ "op": op, "target": target, "amount": amount })
					if target.current_hp <= 0:
						engine.board.tiles.erase(target.grid_pos)
						_send_to_graveyard(engine, target)
			"DAMAGE_PLAYER":
				var enemy_id := 1 - item.caster_id
				engine.player_hp[enemy_id] = max(0, engine.player_hp[enemy_id] - amount)
				applied.append({ "op": op, "player_id": enemy_id, "amount": amount })
			"NEGATE_SPELL":
				if not engine.chain.is_empty():
					var top_item: ChainStack.StackItem = engine.chain.stack.back()
					negated_uids[top_item.card.uid] = true
					applied.append({ "op": op, "negated_uid": top_item.card.uid })
	return applied

func _remove_from_source_zone(engine, card: CardTypes.CardInstance) -> void:
	engine.hands[card.owner_id].erase(card)
	engine.resource_rows[card.owner_id].erase(card)
	engine.set_tactics[card.owner_id].erase(card)

func _send_to_graveyard(engine, card: CardTypes.CardInstance) -> void:
	_remove_from_source_zone(engine, card)
	card.zone = CardTypes.Zone.GRAVEYARD
	engine.graveyards[card.owner_id].append(card)
