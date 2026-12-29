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
	_test_deck_out_loss_mode()
	_test_deck_out_mill_damage_mode()
	_test_deck_out_no_op_mode()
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

func _build_deck(db: CardDatabase, deck_ids: Array[String], owner_id: int, copies: int = 2) -> Array:
	var deck: Array = []
	for _c in range(copies):
		for card_id in deck_ids:
			var inst := db.create_instance(card_id, owner_id, _next_uid)
			_next_uid += 1
			if inst != null:
				deck.append(inst)
	return deck

func _build_engine(db: CardDatabase, deck_ids: Array[String], mode: String = "LOSS", copies: int = 3) -> RuleEngine:
	var engine := RuleEngine.new()
	engine.deck_out_mode = mode
	engine.deck_out_damage = 2
	engine.draw_per_round = 1

	var deck_0 := _build_deck(db, deck_ids, 0, copies)
	var deck_1 := _build_deck(db, deck_ids, 1, copies)
	engine.start_match(deck_0, deck_1, OPENING_HAND_SIZE, 42)

	for player_id in [0, 1]:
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

	var engine := _build_engine(db, ["fire_drake", "spark_bolt", "mirror_ward"], "LOSS", 3)
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var guard_state := { "ended": false, "winner": -1 }
	mc.match_ended.connect(func(w: int) -> void:
		guard_state["ended"] = true
		guard_state["winner"] = w
	)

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

	engine.chain_resolver.resolve_all(engine)
	_assert_true(engine.chain.is_empty(), "Chain should be empty after resolve_all")

	engine.match_ended = true
	engine.game_over.emit(0)

	_assert_true(guard_state["ended"] and guard_state["winner"] == 0, "match_ended did not fire with winner 0")
	_assert_true(mc.match_locked, "match_locked should be true after game_over")
	_assert_true(not mc.submit_resource(unit), "Locked MatchController accepted submit_resource")

	mc.queue_free()

func _test_deck_out_loss_mode() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var engine := RuleEngine.new()
	engine.deck_out_mode = "LOSS"
	engine.draw_per_round = 1

	var deck_0 := _build_deck(db, ["fire_drake", "spark_bolt"], 0, 4) # 8 cards
	var deck_1 := _build_deck(db, ["fire_drake", "spark_bolt"], 1, 4)
	engine.start_match(deck_0, deck_1, OPENING_HAND_SIZE, 42) # 3 cards left per deck
	_assert_true(not engine.match_ended and engine.get_deck_count(0) > 0, "Deck should survive opening draw")

	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var state := { "exhausted_player": -1, "winner": -1 }
	mc.deck_out_occurred.connect(func(pid: int) -> void: state["exhausted_player"] = pid)
	mc.match_ended.connect(func(w: int) -> void: state["winner"] = w)

	while engine.get_deck_count(0) > 0 and not engine.match_ended:
		engine.draw_card(0, 1)

	var res := engine.draw_card(0, 1)
	_assert_true(res.get("reason", "") == "DECK_OUT_LOSS", "Expected DECK_OUT_LOSS, got %s" % str(res))
	_assert_true(engine.match_ended and mc.match_locked, "Expected match_ended & match_locked on LOSS")
	_assert_true(state["exhausted_player"] == 0 and state["winner"] == 1, "Expected P0 exhausted and P1 winner")

	mc.queue_free()

func _test_deck_out_mill_damage_mode() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var engine := _build_engine(db, ["fire_drake"], "MILL_DAMAGE", 1)
	engine.deck_out_damage = 5
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var state := { "hits": 0, "winner": -1 }
	mc.deck_out_occurred.connect(func(_pid: int) -> void: state["hits"] += 1)
	mc.match_ended.connect(func(w: int) -> void: state["winner"] = w)

	while engine.get_deck_count(1) > 0:
		engine.draw_card(1, 1)

	var hp_before := engine.player_hp[1]
	var res := engine.draw_card(1, 1)
	_assert_true(res.get("reason", "") == "DECK_OUT_DAMAGE", "Expected DECK_OUT_DAMAGE")
	_assert_true(engine.player_hp[1] == hp_before - 5, "Expected 5 mill damage")
	_assert_true(not engine.match_ended, "Match should continue after non-lethal mill damage")
	_assert_true(state["hits"] == 1, "Expected deck_out_occurred signal")

	mc.queue_free()

func _test_deck_out_no_op_mode() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var engine := _build_engine(db, ["fire_drake"], "NO_OP", 1)
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var state := { "hits": 0, "ended": false }
	mc.deck_out_occurred.connect(func(_pid: int) -> void: state["hits"] += 1)
	mc.match_ended.connect(func(_w: int) -> void: state["ended"] = true)

	while engine.get_deck_count(0) > 0:
		engine.draw_card(0, 1)

	var hp_before := engine.player_hp[0]
	var res := engine.draw_card(0, 1)
	_assert_true(res.get("reason", "") == "DECK_EMPTY", "Expected DECK_EMPTY")
	_assert_true(engine.player_hp[0] == hp_before, "NO_OP should not deal mill damage")
	_assert_true(not engine.match_ended and not state["ended"], "NO_OP should not end match")
	_assert_true(state["hits"] == 1, "Expected deck_out_occurred signal")

	mc.queue_free()

func _test_ai_soak_match() -> void:
	var db := CardDatabase.new()
	if not db.load_from_file(CARDS_JSON_PATH):
		return

	var engine := _build_engine(db, ["fire_drake", "spark_bolt", "mirror_ward"], "LOSS", 4)
	var ai := AIController.new()
	var mc := MatchController.new()
	mc.ai_think_delay_sec = 0.0
	root.add_child(mc)
	mc.bind(engine, ai)

	var soak_state := { "winner": -1, "updates": 0, "deck_outs": 0 }
	mc.match_ended.connect(func(w: int) -> void: soak_state["winner"] = w)
	mc.state_changed.connect(func(_snap: Dictionary) -> void: soak_state["updates"] += 1)
	mc.deck_out_occurred.connect(func(_pid: int) -> void: soak_state["deck_outs"] += 1)

	var steps := 0
	var prev_signature := ""
	var stall_count := 0

	while not mc.match_locked and engine.round_number <= MAX_ROUNDS and steps < MAX_STEPS:
		steps += 1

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

		var sig := "%d|%d|%d|%d|%d|%d|%d|%d" % [
			engine.round_number,
			engine.active_player,
			engine.chain.stack.size(),
			engine.chain_resolver.priority_player if not engine.chain.is_empty() else -1,
			engine.player_hp[0],
			engine.player_hp[1],
			engine.get_deck_count(0),
			engine.get_deck_count(1)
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

	print("SOAK SUMMARY: steps=%d rounds=%d hp=%s decks=[%d,%d] winner=%d updates=%d deck_outs=%d" % [
		steps,
		engine.round_number,
		str(engine.player_hp),
		engine.get_deck_count(0),
		engine.get_deck_count(1),
		soak_state["winner"],
		soak_state["updates"],
		soak_state["deck_outs"]
	])

	_assert_true(steps < MAX_STEPS, "Hit MAX_STEPS (%d) during soak test" % MAX_STEPS)
	_assert_true(soak_state["updates"] > 0, "Expected at least one state_changed emission")
	mc.queue_free()
