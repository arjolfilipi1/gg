class_name MatchController
extends Node

signal state_changed(snapshot: Dictionary)
signal prompt_response(player_id: int, options: Array)
signal match_ended(winner_id: int)
signal deck_out_occurred(player_id: int)

enum Phase {
	BOOT,
	PLAYER_ACTION,
	AI_THINKING,
	CHAIN_PRIORITY,
	ROUND_END,
	GAME_OVER
}

@export var ai_think_delay_sec: float = 0.35

var engine: RuleEngine
var ai: AIController
var phase: Phase = Phase.BOOT
var match_locked: bool = false
var is_busy: bool = false
var pending_response: Dictionary = {}
var _ai_timer: SceneTreeTimer = null
var _last_round_seen: int = 1

func bind(p_engine: RuleEngine, p_ai: AIController) -> void:
	engine = p_engine
	ai = p_ai
	match_locked = engine.match_ended if engine != null else false
	is_busy = false
	pending_response.clear()
	_last_round_seen = engine.round_number if engine != null else 1
	phase = Phase.GAME_OVER if match_locked else Phase.PLAYER_ACTION

	if not engine.combat_resolved.is_connected(_on_combat_resolved):
		engine.combat_resolved.connect(_on_combat_resolved)
	if engine.chain_resolver != null and not engine.chain_resolver.chain_resolved.is_connected(_on_chain_resolved):
		engine.chain_resolver.chain_resolved.connect(_on_chain_resolved)
	if not engine.deck_exhausted.is_connected(_on_deck_exhausted):
		engine.deck_exhausted.connect(_on_deck_exhausted)
	if not engine.game_over.is_connected(_on_game_over):
		engine.game_over.connect(_on_game_over)

	_pump_loop()

func set_busy(busy: bool) -> void:
	is_busy = busy
	if not is_busy and not match_locked:
		_pump_loop()

# --- Human Turn Commands (Player 0) ---

func submit_resource(card: CardTypes.CardInstance) -> bool:
	if not _can_human_act_on_turn():
		return false
	var ok := engine.commit_to_resource_row(0, card)
	if ok:
		_emit_state_and_pump()
	return ok

func submit_play_card(card: CardTypes.CardInstance, target_pos: Vector2i) -> bool:
	if not _can_human_act_on_turn():
		return false
	var ok := engine.play_card_to_chain(0, card, target_pos)
	if ok:
		if not engine.chain.is_empty():
			pending_response = {
				"event_name": "ON_SPELL_CAST" if card.data.card_type == CardTypes.CardType.SPELL else "ON_CARD_PLAYED",
				"event_ctx": { "actor_id": 0, "spell_speed": card.data.spell_speed }
			}
		_emit_state_and_pump()
	return ok

func submit_set_tactic(card: CardTypes.CardInstance) -> bool:
	if not _can_human_act_on_turn():
		return false
	var ok := engine.set_tactic_face_down(0, card)
	if ok:
		_emit_state_and_pump()
	return ok

func submit_hard_cast_tactic(card: CardTypes.CardInstance, target_pos: Vector2i) -> bool:
	if not _can_human_act_on_turn():
		return false
	var ok := engine.activate_tactic(
		0,
		card,
		TacticRules.ActivationMode.HARD_CAST_SS1,
		target_pos
	)
	if ok:
		_emit_state_and_pump()
	return ok

func submit_unit_move(unit: CardTypes.CardInstance, dest: Vector2i) -> bool:
	if not _can_human_act_on_turn():
		return false
	var ok := engine.unit_move(0, unit, dest)
	if ok:
		_emit_state_and_pump()
	return ok

func submit_unit_attack(unit: CardTypes.CardInstance, target_pos: Vector2i) -> Dictionary:
	if not _can_human_act_on_turn():
		return { "ok": false, "reason": "CONTROLLER_LOCKED" }
	var res := engine.unit_attack(0, unit, target_pos)
	if res.get("ok", false):
		_pump_loop()
	return res

func submit_direct_attack(unit: CardTypes.CardInstance, target_player_id: int = 1) -> Dictionary:
	if not _can_human_act_on_turn():
		return { "ok": false, "reason": "CONTROLLER_LOCKED" }
	var res := engine.attack_player(0, unit, target_player_id)
	if res.get("ok", false):
		_pump_loop()
	return res

func submit_pass_activation() -> void:
	request_pass_activation(0)

func request_pass_activation(player_id: int) -> void:
	if not _can_human_act_on_turn(player_id):
		return
	engine.pass_activation(player_id)
	_emit_state_and_pump()

func submit_chain_response(
	card: CardTypes.CardInstance,
	mode: int,
	target_pos: Vector2i
) -> bool:
	if match_locked or is_busy or engine == null or engine.match_ended or engine.chain.is_empty():
		return false
	if engine.chain_resolver.priority_player != 0:
		return false
	var ok := engine.activate_tactic(
		0,
		card,
		mode,
		target_pos,
		pending_response.get("event_name", ""),
		pending_response.get("event_ctx", {})
	)
	if ok:
		_emit_state_and_pump()
	return ok

func request_chain_pass(player_id: int) -> void:
	if match_locked or is_busy or player_id != 0 or engine == null or engine.match_ended or engine.chain.is_empty():
		return
	if engine.chain_resolver.priority_player != 0:
		return
	engine.chain_resolver.pass_priority(engine, 0)
	_pump_loop()

# --- Internal Loop ---

func _can_human_act_on_turn(player_id: int = 0) -> bool:
	if match_locked or is_busy or engine == null or engine.match_ended:
		return false
	if player_id != 0 or engine.active_player != 0:
		return false
	return engine.chain.is_empty()

func _emit_state_and_pump() -> void:
	if match_locked or engine == null:
		return
	_check_round_transition()
	state_changed.emit(_build_snapshot())
	if engine.match_ended:
		_on_game_over(1 - engine.active_player)
		return
	_pump_loop()

func _pump_loop() -> void:
	if match_locked or is_busy or engine == null:
		return
	if engine.match_ended:
		match_locked = true
		phase = Phase.GAME_OVER
		return

	_check_round_transition()
	state_changed.emit(_build_snapshot())

	if not engine.chain.is_empty():
		phase = Phase.CHAIN_PRIORITY
		var prio := engine.chain_resolver.priority_player
		if prio == 1:
			_schedule_ai_step()
		else:
			prompt_response.emit(0, _collect_tactic_options(0))
		return

	if engine.active_player == 1:
		phase = Phase.AI_THINKING
		_schedule_ai_step()
	else:
		phase = Phase.PLAYER_ACTION

func _schedule_ai_step() -> void:
	if _ai_timer != null or match_locked or engine.match_ended:
		return

	if ai_think_delay_sec <= 0.0 or not is_inside_tree():
		_execute_ai_step()
		_pump_loop()
		return

	_ai_timer = get_tree().create_timer(ai_think_delay_sec)
	_ai_timer.timeout.connect(func() -> void:
		_ai_timer = null
		if match_locked or is_busy or engine.match_ended:
			return
		_execute_ai_step()
		_pump_loop()
	, CONNECT_ONE_SHOT)

func _execute_ai_step() -> void:
	if ai == null or engine == null or match_locked or engine.match_ended:
		return

	if not engine.chain.is_empty():
		var resp := ai.choose_chain_response(engine, 1, pending_response)
		if resp.get("action", "PASS") == "RESPOND":
			engine.activate_tactic(
				1,
				resp["card"],
				resp["mode"],
				resp.get("target_pos", Vector2i.ZERO),
				pending_response.get("event_name", ""),
				pending_response.get("event_ctx", {})
			)
		else:
			engine.chain_resolver.pass_priority(engine, 1)
		return

	var action := ai.choose_turn_action(engine, 1)
	match action.get("action", "PASS"):
		"COMMIT_RESOURCE":
			engine.commit_to_resource_row(1, action["card"])
		"PLAY_CARD":
			var card: CardTypes.CardInstance = action["card"]
			var target_pos: Vector2i = action.get("target_pos", Vector2i.ZERO)
			if engine.play_card_to_chain(1, card, target_pos) and not engine.chain.is_empty():
				pending_response = {
					"event_name": "ON_SPELL_CAST" if card.data.card_type == CardTypes.CardType.SPELL else "ON_CARD_PLAYED",
					"event_ctx": { "actor_id": 1, "spell_speed": card.data.spell_speed }
				}
		"SET_TACTIC":
			engine.set_tactic_face_down(1, action["card"])
		"MOVE":
			engine.unit_move(1, action["unit"], action["dest"])
		"ATTACK_UNIT":
			engine.unit_attack(1, action["unit"], action["target_pos"])
		"ATTACK_PLAYER":
			engine.attack_player(1, action["unit"], action.get("target_player_id", 0))
		_:
			engine.pass_activation(1)

func _collect_tactic_options(player_id: int) -> Array:
	var out: Array = []
	var ev_name: String = pending_response.get("event_name", "")
	var ev_ctx: Dictionary = pending_response.get("event_ctx", {})
	for zone_list in [engine.hands[player_id], engine.set_tactics[player_id]]:
		for card in zone_list:
			var modes := TacticRules.get_available_modes(engine, player_id, card, true, ev_name, ev_ctx)
			if not modes.is_empty():
				out.append({ "card": card, "modes": modes })
	return out

func _check_round_transition() -> void:
	if engine.round_number != _last_round_seen:
		_last_round_seen = engine.round_number
		phase = Phase.ROUND_END

func _on_deck_exhausted(player_id: int) -> void:
	deck_out_occurred.emit(player_id)
	if not match_locked:
		state_changed.emit(_build_snapshot())

func _on_combat_resolved(event: Dictionary) -> void:
	if match_locked:
		return
	if event.get("type") == "DIRECT_ATTACK":
		pending_response = {
			"event_name": "ON_DIRECT_ATTACK",
			"event_ctx": { "actor_id": event["attacker"].owner_id, "spell_speed": 0 }
		}
	_check_round_transition()
	state_changed.emit(_build_snapshot())

func _on_chain_resolved(_events: Array) -> void:
	pending_response.clear()
	if match_locked:
		return
	_check_round_transition()
	state_changed.emit(_build_snapshot())

func _on_game_over(winner_id: int) -> void:
	if match_locked:
		return
	match_locked = true
	is_busy = false
	phase = Phase.GAME_OVER
	pending_response.clear()
	_ai_timer = null
	match_ended.emit(winner_id)

func _build_snapshot() -> Dictionary:
	return {
		"phase": phase,
		"active_player": engine.active_player,
		"round": engine.round_number,
		"hp": engine.player_hp.duplicate(),
		"deck_counts": [engine.get_deck_count(0), engine.get_deck_count(1)],
		"mana_pools": [engine.mana_pools[0].duplicate(), engine.mana_pools[1].duplicate()],
		"chain_depth": engine.chain.stack.size(),
		"priority_player": engine.chain_resolver.priority_player if not engine.chain.is_empty() else -1,
		"match_ended": engine.match_ended
	}
