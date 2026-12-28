class_name TacticRules
extends RefCounted

enum ActivationMode {
	NONE,
	HAND_CONDITIONAL, # From hand, condition met, pays cost, uses card.spell_speed
	SET_FREE,         # From SET_TACTIC, condition met, 0 cost, uses card.spell_speed
	HARD_CAST_SS1     # From hand/resource_row, no condition, pays cost, forced SS1
}

static func is_condition_met(card: CardTypes.CardInstance, event_name: String, event_ctx: Dictionary) -> bool:
	var req_event: String = card.data.get_meta("trigger_event", "")
	if req_event == "":
		return false
	if req_event != event_name:
		return false
	var params: Dictionary = card.data.get_meta("trigger_params", {})
	if params.has("min_spell_speed"):
		if int(event_ctx.get("spell_speed", 0)) < int(params["min_spell_speed"]):
			return false
	if params.has("from_opponent") and bool(params["from_opponent"]):
		if int(event_ctx.get("actor_id", -1)) == card.owner_id:
			return false
	return true

static func get_available_modes(
	engine,
	player_id: int,
	card: CardTypes.CardInstance,
	in_response_window: bool,
	event_name: String = "",
	event_ctx: Dictionary = {}
) -> Array[int]:
	var modes: Array[int] = []
	if card.owner_id != player_id or card.data.card_type != CardTypes.CardType.TACTIC:
		return modes

	var cond_ok := in_response_window and is_condition_met(card, event_name, event_ctx)
	var can_pay := ManaResolver.try_pay_cost(engine.mana_pools[player_id], card.data.mana_cost) != null

	# Mode 2: Set face-down + condition met -> FREE response
	if card.zone == CardTypes.Zone.SET_TACTIC and cond_ok:
		if engine.chain.can_respond_with(card.data.spell_speed):
			modes.append(ActivationMode.SET_FREE)

	# Mode 1: Hand + condition met -> pay cost, response at card's spell_speed
	if card.zone == CardTypes.Zone.HAND and cond_ok and can_pay:
		if engine.chain.can_respond_with(card.data.spell_speed):
			modes.append(ActivationMode.HAND_CONDITIONAL)

	# Mode 3: Hard-cast as SS1 on own turn when chain is empty
	if not in_response_window and engine.chain.is_empty() and player_id == engine.active_player:
		if (card.zone == CardTypes.Zone.HAND or card.zone == CardTypes.Zone.RESOURCE_ROW) and can_pay:
			modes.append(ActivationMode.HARD_CAST_SS1)

	return modes
