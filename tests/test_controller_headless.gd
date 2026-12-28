extends SceneTree

const CARDS_JSON_PATH := "res://data/cards.json"
const MAX_ROUNDS := 200
const MAX_STEPS := 4000
const OPENING_HAND_SIZE := 5

var _failures: Array[String] = []
var _next_uid: int = 1

func _initialize() -> void:
	call_deferred("_run_all")

func _run_all() -> void:
	_test_database_and_dedup()
	_test_controller_guards_and_chain_lock()
	_test_ai_soak_match()

	if _failures.is_empty():
		print("PASS: Headless CLI harness succeeded.")
		quit(0)
	else:
		for msg in _failures:
			printerr("FAIL: %s" % msg)
		quit(1)

func _assert_true(cond: bool, label: String) -> void:
	if not cond:
		_failures.append(label)

func _build_engine(db: CardDatabase, deck_ids: Array[String]) -> RuleEngine:
	var engine := RuleEngine.new()
	engine.player_hp = [20, 20]
	engine.mana_pools = [{}, {}]
	engine.hands = [[], []]
	engine.resource_rows = [[], []]
	engine.set_tactics = [[], []]
	engine.graveyards = [[], []]
	engine.active_player = 0
	engine.round_number = 1
	engine.consecutive_passes = 0

	for player_id in [0, 1]:
		var deck: Array[CardTypes.CardInstance] = []
		for i in range(deck_ids.size() * 3):
			var card_id := deck_ids[i % deck_ids.size()]
			var inst := db.create_instance(card_id, player_id, _next_uid)
			_next_uid += 1
			if inst != null:
				inst.zone = CardTypes.Zone.DECK
				deck.append(inst)
		deck.shuffle()
		for _j in range(min(OPENING_HAND_SIZE, deck.size())):
			var card: CardTypes.CardInstance = deck.pop_front()
			card.zone = CardTypes.Zone.HAND
			engine.hands[player_id].append(card)
		# Seed minimal starting mana so early plays/sets are testable in soak runs
		ManaResolver.add_to_pool(engine.mana_pools[player_id], {
			CardTypes.ManaColor.FIRE: 2,
			CardTypes.ManaColor.LIGHT: 1,
			CardTypes.ManaColor.COLORLESS: 1
		})

	return engine

func _test_database_and_dedup() -> void:
	var db := CardDatabase.new()
	var loaded := db.load_from_file(CARDS_JSON_PATH)
	_assert_true(loaded, "CardDatabase.load_from_file failed for %s" % CARDS_JSON_PATH)
	if not loaded:
		return

	for id in ["fire_drake", "spark_bolt", "mirror_ward"]:
		_assert_true(db.get_card_data(id) != null, "Missing card data for '%s'" % id)

	# Guard against duplicate IDs in cards.json
	var raw_file := FileAccess.open(CARDS_JSON_PATH, FileAccess.READ)
	if raw_file != null:
		var parsed = JSON.parse_string(raw_file.get_as_text())
		if typeof(parsed) == TYPE_DICTIONARY and parsed.has("cards"):
			var seen := {}
			var dupes: Array[String] = []
			for entry in parsed["cards"]:
				if typeof(entry) == TYPE_DICTIONARY:
					var cid := str(entry.get("id", ""))
					if seen.has(cid):
						dupes.append(cid)
					seen[cid] = true
			_assert_true(dupes.is_empty(), "Duplicate card IDs in cards.json: %s" % [", ".join(dupes)])

func _test_controller_guards_and_chain_lock() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var engine := _build_engine(db, ["fire_drake", "spark_bolt", "mirror_ward"])
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)
	
	var ended := false
	var winner := -1
	print("GUARD_PRE: mc_id=%d eng_id=%d connected=%s" % [
	mc.get_instance_id(),
	engine.get_instance_id(),
	str(engine.game_over.is_connected(mc._on_game_over))
])
	
	var guard_state := { "ended": false, "winner": -1 }
	mc.match_ended.connect(func(w: int) -> void:
		guard_state["ended"] = true
		guard_state["winner"] = w
	)

	# Verify combat & move are blocked while a chain is open
	var unit := db.create_instance("fire_drake", 0, _next_uid)
	_next_uid += 1
	unit.zone = CardTypes.Zone.BOARD
	unit.grid_pos = Vector2i(2, 1)
	unit.summoned_this_turn = false
	engine.board.tiles[unit.grid_pos] = unit

	var spell := db.create_instance("spark_bolt", 1, _next_uid)
	_next_uid += 1
	spell.zone = CardTypes.Zone.HAND
	engine.hands[1].append(spell)

	var item := ChainStack.StackItem.new()
	item.card = spell
	item.spell_speed = spell.data.spell_speed
	item.caster_id = 1
	item.target_pos = Vector2i(2, 1)
	_assert_true(engine.chain_resolver.open_chain(engine, item), "Failed to open test chain")
	_assert_true(not engine.can_unit_act(0, unit), "can_unit_act should be false while chain is open")
	_assert_true(not mc.submit_unit_move(unit, Vector2i(2, 0)), "submit_unit_move should fail while chain is open")

	# Resolve chain and verify match_locked rejects post-game commands
	engine.chain_resolver.resolve_all(engine)
	_assert_true(engine.chain.is_empty(), "Chain should be empty after resolve_all")

	engine.game_over.emit(0)
	
	# Guard test
	print("GUARD_POST: ended=%s winner=%d locked=%s phase=%d" % [
		str(guard_state["ended"]), guard_state["winner"], str(mc.match_locked), mc.phase
	])
	_assert_true(guard_state["ended"] and guard_state["winner"] == 0, "match_ended did not fire with winner 0")
	_assert_true(ended and winner == 0, "match_ended did not fire with winner 0")
	_assert_true(mc.match_locked, "match_locked should be true after game_over")
	_assert_true(not mc.submit_resource(unit), "Locked MatchController accepted submit_resource")

	mc.queue_free()

func _test_ai_soak_match() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var deck_ids: Array[String] = ["fire_drake", "spark_bolt", "mirror_ward"]
	var engine := _build_engine(db, deck_ids)
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var game_over_winner := -1
	var state_updates := 0
	var soak_state := { "winner": -1, "updates": 0 }
	mc.match_ended.connect(func(w: int) -> void:
		soak_state["winner"] = w
	)
	mc.state_changed.connect(func(_snap: Dictionary) -> void:
		soak_state["updates"] += 1
	)

	var steps := 0
	var prev_signature := ""
	var stall_count := 0

	while not mc.match_locked and engine.round_number <= MAX_ROUNDS and steps < MAX_STEPS:
		steps += 1

		# Drive Player 0 with deterministic policy so both sides can act/pass in CLI soak runs
		if not engine.chain.is_empty():
			if engine.chain_resolver.priority_player == 0:
				var options: Array = mc._collect_tactic_options(0)
				if options.is_empty():
					mc.request_chain_pass(0)
				else:
					var opt: Dictionary = options[0]
					var card: CardTypes.CardInstance = opt["card"]
					var modes: Array = opt["modes"]
					mc.submit_chain_response(card, int(modes[0]), Vector2i(2, 2))
		elif engine.active_player == 0:
			var p0_action := ai.choose_turn_action(engine, 0)
			match p0_action.get("action", "PASS"):
				"COMMIT_RESOURCE":
					mc.submit_resource(p0_action["card"])
				"PLAY_CARD":
					mc.submit_play_card(p0_action["card"], p0_action["target_pos"])
				"SET_TACTIC":
					mc.submit_set_tactic(p0_action["card"])
				"MOVE":
					mc.submit_unit_move(p0_action["unit"], p0_action["dest"])
				"ATTACK_UNIT":
					mc.submit_unit_attack(p0_action["unit"], p0_action["target_pos"])
				"ATTACK_PLAYER":
					mc.submit_direct_attack(p0_action["unit"], p0_action.get("target_player_id", 1))
				_:
					mc.submit_pass_activation()

		var sig := "%d|%d|%d|%d|%d|%d" % [
			engine.round_number,
			engine.active_player,
			engine.chain.stack.size(),
			engine.chain_resolver.priority_player if not engine.chain.is_empty() else -1,
			engine.player_hp[0],
			engine.player_hp[1]
		]
		if sig == prev_signature:
			stall_count += 1
		else:
			stall_count = 0
			prev_signature = sig

		_assert_true(stall_count < 8, "Detected softlock/stall at state: %s" % sig)
		if stall_count >= 8:
			break

		_assert_true(engine.player_hp[0] >= 0 and engine.player_hp[1] >= 0, "Negative player HP detected")
		_assert_true(engine.board.tiles.size() <= BoardState.COLS * BoardState.ROWS, "Board tile count exceeded grid bounds")

	# Soak test summary & assertion
	print("SOAK SUMMARY: steps=%d rounds=%d hp=%s winner=%d state_updates=%d" % [
		steps,
		engine.round_number,
		str(engine.player_hp),
		soak_state["winner"],
		soak_state["updates"]
	])

	_assert_true(steps < MAX_STEPS, "Hit MAX_STEPS (%d) during soak test" % MAX_STEPS)
	_assert_true(soak_state["updates"] > 0, "Expected at least one state_changed emission")
	mc.queue_free()
