extends SceneTree

var _failures: int = 0
var _uid_seq: int = 1

func _initialize() -> void:
	_test_mana_2_to_1_conversion()
	_test_tactic_hand_conditional_and_chain_negation()
	_test_tactic_set_free_mode()
	_test_tactic_hard_cast_ss1_mode()
	_test_board_chebyshev_and_blocking()
	_test_combat_cleanup_and_lethal_win()
	_test_deck_count_and_empty_deck_loss()
	_test_ai_vs_ai_soak()
	if _failures == 0:
		print("ALL HEADLESS ENGINE TESTS PASSED")
		quit(0)
	else:
		printerr("FAILED TESTS: %d" % _failures)
		quit(1)
func _test_deck_count_and_empty_deck_loss() -> void:
	var engine := RuleEngine.new()
	engine.deck_out_mode = "LOSS"

	var d0 := _make_card_data("deck_card_a", CardTypes.CardType.SPELL, 1, {})
	var d1 := _make_card_data("deck_card_b", CardTypes.CardType.UNIT, 1, {})
	var c0 := _make_instance(engine, d0, 0, CardTypes.Zone.DECK)
	var c1 := _make_instance(engine, d1, 0, CardTypes.Zone.DECK)
	engine.decks[0] = [c0, c1]
	engine.decks[1] = []

	_assert_eq(engine.get_deck_count(0), 2, "Player 0 should start with 2 cards in deck")
	_assert_eq(engine.get_deck_count(1), 0, "Player 1 should start with 0 cards in deck")

	var exhausted_players: Array[int] = []
	var winners: Array[int] = []
	engine.deck_exhausted.connect(func(pid: int) -> void:
		exhausted_players.append(pid)
	)
	engine.game_over.connect(func(winner_id: int) -> void:
		winners.append(winner_id)
	)

	# Draw 2 succeeds and empties deck 0
	var ok_draw := engine.draw_card(0, 2)
	_assert_eq(ok_draw.get("ok", false), true, "Drawing remaining 2 cards should succeed")
	_assert_eq(engine.get_deck_count(0), 0, "Deck 0 count should be 0 after draw")
	_assert_eq(engine.hands[0].size(), 2, "Hand 0 should hold both drawn cards")

	# Next draw from empty deck 0 triggers DECK_OUT_LOSS -> Player 1 wins
	var loss_draw := engine.draw_card(0, 1)
	_assert_eq(loss_draw.get("ok", false), false, "Drawing from empty deck should fail")
	_assert_eq(loss_draw.get("reason", ""), "DECK_OUT_LOSS", "Reason should be DECK_OUT_LOSS")
	_assert_eq(loss_draw.get("winner_id", -1), 1, "Winner should be opponent (1)")
	_assert_eq(exhausted_players, [0], "deck_exhausted should emit once for player 0")
	_assert_eq(winners, [1], "game_over should emit once with winner 1")
	_assert_true(engine.match_ended, "match_ended should be locked true")

	# Repeated draw after match_ended must not re-emit game_over
	var post_end := engine.draw_card(0, 1)
	_assert_eq(post_end.get("reason", ""), "MATCH_ENDED", "Post-end draw should be guarded")
	_assert_eq(winners.size(), 1, "game_over must not fire a second time")
func _place_unit(
	engine: RuleEngine,
	id: String,
	owner_id: int,
	pos: Vector2i,
	move_range: int,
	attack_range: int
) -> CardTypes.CardInstance:
	var data := _make_card_data(id, CardTypes.CardType.UNIT, 1, {})
	data.move_range = move_range
	data.attack_range = attack_range
	data.attack = 3
	data.max_hp = 5
	var inst := _make_instance(engine, data, owner_id, CardTypes.Zone.BOARD)
	inst.grid_pos = pos
	engine.board.tiles[pos] = inst
	return inst

func _test_board_chebyshev_and_blocking() -> void:
	# 1. Chebyshev distance check (diagonals count as 1)
	_assert_eq(BoardState.chebyshev_dist(Vector2i(1, 2), Vector2i(2, 3)), 1, "Diagonal distance should be 1")
	_assert_eq(BoardState.chebyshev_dist(Vector2i(0, 2), Vector2i(2, 4)), 2, "Distance from (0,2) to Player 1 (2,4) should be 2")

	var engine := RuleEngine.new()
	var board := engine.board

	# Player 1 virtual position is Vector2i(2, 4)
	# Place Player 0's ranged attacker at (2, 2) with move_range=2, attack_range=2
	var attacker := _place_unit(engine, "archer", 0, Vector2i(2, 2), 2, 2)

	# Clear straight path to Player 1 at (2, 4) -> distance 2, within attack_range 2
	_assert_true(board.can_attack_player(attacker, 1), "Clear straight path at dist 2 should allow direct attack")

	# Place an ALLY directly between (2, 2) and (2, 4) at (2, 3)
	var ally := _place_unit(engine, "ally_guard", 0, Vector2i(2, 3), 1, 1)
	_assert_true(board.is_blocked_by_ally(Vector2i(2, 2), Vector2i(2, 4), 0), "Ally at (2,3) should block straight line")
	_assert_true(not board.can_attack_player(attacker, 1), "Ally blocker should prevent direct player attack")

	# Movement check: ally at (2, 3) should also block moving to (2, 3) (occupied)
	var moves := board.get_valid_moves(attacker)
	_assert_true(Vector2i(2, 3) not in moves, "Cannot move onto occupied ally tile")

	# Remove ally and place an ENEMY at (2, 3) -> ally-blocking check should NOT trigger
	board.tiles.erase(Vector2i(2, 3))
	_place_unit(engine, "enemy_guard", 1, Vector2i(2, 3), 1, 1)
	_assert_true(not board.is_blocked_by_ally(Vector2i(2, 2), Vector2i(2, 4), 0), "Enemy unit should not trigger ally blocking")
	_assert_true(board.can_attack_player(attacker, 1), "Should allow direct attack past enemy under ally-only blocking rule")

	# Diagonal direct attack check: attacker at (1, 3) -> Player 1 (2, 4) is dist 1
	var diag_attacker := _place_unit(engine, "flanker", 0, Vector2i(1, 3), 1, 1)
	_assert_true(board.can_attack_player(diag_attacker, 1), "Diagonal attacker at (1,3) with range 1 should reach (2,4)")

	# Out-of-range check: attacker at (0, 2) with range 1 cannot reach (2, 4) (dist 2)
	var short_unit := _place_unit(engine, "melee", 0, Vector2i(0, 2), 1, 1)
	_assert_true(not board.can_attack_player(short_unit, 1), "Unit at (0,2) with range 1 should not reach (2,4)")
func _assert_true(cond: bool, msg: String) -> void:
	if not cond:
		_failures += 1
		printerr("FAIL: %s" % msg)

func _assert_eq(actual, expected, msg: String) -> void:
	if actual != expected:
		_failures += 1
		printerr("FAIL: %s (expected=%s, actual=%s)" % [msg, str(expected), str(actual)])

func _make_card_data(
	id: String,
	card_type: int,
	spell_speed: int,
	cost: Dictionary,
	prod: Dictionary = {},
	effects: Array = [],
	trigger_event: String = "",
	trigger_params: Dictionary = {}
) -> CardTypes.CardData:
	var d := CardTypes.CardData.new()
	d.id = id
	d.name = id
	d.card_type = card_type
	d.spell_speed = spell_speed
	d.mana_cost = cost
	d.mana_production = prod
	d.set_meta("effects", effects)
	d.set_meta("trigger_event", trigger_event)
	d.set_meta("trigger_params", trigger_params)
	return d

func _make_instance(engine: RuleEngine, data: CardTypes.CardData, owner_id: int, zone: int) -> CardTypes.CardInstance:
	var inst := CardTypes.CardInstance.new(_uid_seq, data, owner_id)
	_uid_seq += 1
	inst.zone = zone
	match zone:
		CardTypes.Zone.HAND:
			engine.hands[owner_id].append(inst)
		CardTypes.Zone.SET_TACTIC:
			engine.set_tactics[owner_id].append(inst)
	return inst
func _test_combat_cleanup_and_lethal_win() -> void:
	var engine := RuleEngine.new()
	engine.active_player = 0
	engine.player_hp = [20, 5]

	var attacker := _place_unit(engine, "striker", 0, Vector2i(2, 2), 1, 2)
	attacker.data.attack = 5
	attacker.current_atk = 5
	attacker.summoned_this_turn = false
	attacker.has_acted_this_round = false

	# Summoning-sickness guard
	var sick_unit := _place_unit(engine, "rookie", 0, Vector2i(1, 2), 1, 1)
	sick_unit.data.attack = 3
	sick_unit.current_atk = 3
	sick_unit.summoned_this_turn = true

	var defender := _place_unit(engine, "grunt", 1, Vector2i(2, 3), 1, 1)
	defender.data.max_hp = 4
	defender.current_hp = 4

	var sick_res := engine.unit_attack(0, sick_unit, Vector2i(2, 3))
	_assert_eq(sick_res.get("ok", false), false, "Summoned unit should not be allowed to attack")

	# 1. unit_attack() KO cleanup
	var atk_res := engine.unit_attack(0, attacker, Vector2i(2, 3))
	_assert_eq(atk_res.get("ok", false), true, "Attacker should KO defender")
	_assert_eq(atk_res.get("defender_died", false), true, "defender_died should be true")
	_assert_eq(engine.board.get_unit_at(Vector2i(2, 3)), null, "Defeated unit should be cleared from board.tiles")
	_assert_eq(defender.grid_pos, Vector2i(-1, -1), "Defeated unit grid_pos should reset")
	_assert_eq(defender.zone, CardTypes.Zone.GRAVEYARD, "Defeated unit should move to GRAVEYARD")
	_assert_true(defender in engine.graveyards[1], "Defeated unit should be in owner's graveyard")
	_assert_eq(engine.active_player, 1, "Turn should pass to player 1 after unit_attack")

	# 2. attack_player() lethal win condition
	var game_over_winners: Array[int] = []
	engine.game_over.connect(func(winner_id: int) -> void:
		game_over_winners.append(winner_id)
	)

	# Reset for Player 0's next round direct attack against Player 1 at (2, 4)
	engine.active_player = 0
	attacker.has_acted_this_round = false

	var direct_res := engine.attack_player(0, attacker, 1)
	_assert_eq(direct_res.get("ok", false), true, "Direct attack in range should succeed")
	_assert_eq(engine.player_hp[1], 0, "Player 1 HP should drop to 0")
	_assert_eq(direct_res.get("winner_id", -1), 0, "Event should report winner_id 0")
	_assert_eq(game_over_winners.size(), 1, "game_over signal should emit once")
	_assert_eq(game_over_winners[0], 0, "game_over winner_id should be 0")
	_assert_eq(engine.active_player, 0, "active_player should not switch on lethal win")
func _test_mana_2_to_1_conversion() -> void:
	var C := CardTypes.ManaColor
	# Pool has 1 FIRE, 3 WATER, 2 COLORLESS. Cost is 2 FIRE + 1 COLORLESS.
	# 1 FIRE pays 1:1; remaining 1 FIRE shortfall needs 2 off-color (uses 2 COLORLESS first);
	# 1 COLORLESS cost uses 1 WATER.
	var pool := { C.FIRE: 1, C.WATER: 3, C.COLORLESS: 2 }
	var cost := { C.FIRE: 2, C.COLORLESS: 1 }
	var next_pool = ManaResolver.try_pay_cost(pool, cost)
	_assert_true(next_pool != null, "2:1 mana conversion should afford 2 FIRE + 1 COLORLESS")
	if next_pool != null:
		_assert_eq(next_pool.get(C.FIRE, 0), 0, "FIRE pool should be 0")
		_assert_eq(next_pool.get(C.COLORLESS, 0), 0, "COLORLESS should be spent for 2:1 tax first")
		_assert_eq(next_pool.get(C.WATER, 0), 2, "WATER should have 2 remaining")

	# Insufficient pool check: only 1 WATER left cannot pay 2:1 tax for 1 FIRE shortfall
	var short_pool := { C.WATER: 1 }
	var rejected = ManaResolver.try_pay_cost(short_pool, { C.FIRE: 1 })
	_assert_eq(rejected, null, "1 WATER should not satisfy 2:1 tax for 1 FIRE")

func _test_tactic_hand_conditional_and_chain_negation() -> void:
	var C := CardTypes.ManaColor
	var engine := RuleEngine.new()
	engine.active_player = 0
	engine.player_hp = [20, 20]
	engine.mana_pools[0] = { C.FIRE: 2 }
	engine.mana_pools[1] = { C.LIGHT: 1 }

	# Player 0 plays a Spell Speed 2 spell dealing 5 direct damage to Player 1
	var bolt_data := _make_card_data(
		"bolt",
		CardTypes.CardType.SPELL,
		2,
		{ C.FIRE: 1 },
		{},
		[{ "op": "DAMAGE_PLAYER", "amount": 5 }]
	)
	var bolt := _make_instance(engine, bolt_data, 0, CardTypes.Zone.HAND)

	# Player 1 holds a Spell Speed 3 Tactic in HAND with ON_SPELL_CAST condition
	var ward_data := _make_card_data(
		"mirror_ward",
		CardTypes.CardType.TACTIC,
		3,
		{ C.LIGHT: 1 },
		{},
		[{ "op": "NEGATE_SPELL", "amount": 0 }],
		"ON_SPELL_CAST",
		{ "from_opponent": true }
	)
	var ward := _make_instance(engine, ward_data, 1, CardTypes.Zone.HAND)

	var opened := engine.play_card_to_chain(0, bolt, Vector2i(2, 4))
	_assert_true(opened, "Bolt should open chain")
	_assert_eq(engine.chain_resolver.priority_player, 1, "Priority should pass to opponent")

	var event_ctx := { "actor_id": 0, "spell_speed": 2 }
	var modes := TacticRules.get_available_modes(engine, 1, ward, true, "ON_SPELL_CAST", event_ctx)
	_assert_true(TacticRules.ActivationMode.HAND_CONDITIONAL in modes, "HAND_CONDITIONAL should be legal")

	var responded := engine.activate_tactic(1, ward, TacticRules.ActivationMode.HAND_CONDITIONAL, Vector2i.ZERO, "ON_SPELL_CAST", event_ctx)
	_assert_true(responded, "Player 1 should activate Mirror Ward from hand in response")
	_assert_eq(engine.mana_pools[1].get(C.LIGHT, 0), 0, "HAND_CONDITIONAL should pay LIGHT cost")

	# Both pass priority -> LIFO resolves Ward (negates Bolt) then Bolt (fizzles to graveyard)
	engine.chain_resolver.pass_priority(engine, 0)
	var events := engine.chain_resolver.pass_priority(engine, 1)
	_assert_true(not events.is_empty(), "Chain should resolve after two passes")
	_assert_eq(engine.player_hp[1], 20, "Negated spell should deal 0 damage")
	_assert_eq(bolt.zone, CardTypes.Zone.GRAVEYARD, "Negated bolt should go to graveyard")
	_assert_eq(ward.zone, CardTypes.Zone.GRAVEYARD, "Resolved ward should go to graveyard")

func _test_tactic_set_free_mode() -> void:
	var C := CardTypes.ManaColor
	var engine := RuleEngine.new()
	engine.active_player = 0
	engine.mana_pools[0] = { C.FIRE: 1 }
	engine.mana_pools[1] = {} # 0 mana available for Player 1

	var bolt_data := _make_card_data("bolt", CardTypes.CardType.SPELL, 2, { C.FIRE: 1 }, {}, [{ "op": "DAMAGE_PLAYER", "amount": 4 }])
	var bolt := _make_instance(engine, bolt_data, 0, CardTypes.Zone.HAND)

	var ward_data := _make_card_data(
		"set_ward",
		CardTypes.CardType.TACTIC,
		3,
		{ C.LIGHT: 2 },
		{},
		[{ "op": "NEGATE_SPELL", "amount": 0 }],
		"ON_SPELL_CAST",
		{ "from_opponent": true }
	)
	var ward := _make_instance(engine, ward_data, 1, CardTypes.Zone.SET_TACTIC)

	engine.play_card_to_chain(0, bolt, Vector2i(2, 4))
	var event_ctx := { "actor_id": 0, "spell_speed": 2 }
	var ok := engine.activate_tactic(1, ward, TacticRules.ActivationMode.SET_FREE, Vector2i.ZERO, "ON_SPELL_CAST", event_ctx)
	_assert_true(ok, "SET_FREE should activate with 0 mana when condition is met")

	engine.chain_resolver.resolve_all(engine)
	_assert_eq(engine.player_hp[1], 20, "SET_FREE ward should negate bolt")
	_assert_eq(engine.set_tactics[1].size(), 0, "Activated set tactic should leave SET_TACTIC zone")

func _test_tactic_hard_cast_ss1_mode() -> void:
	var C := CardTypes.ManaColor
	var engine := RuleEngine.new()
	engine.active_player = 0
	engine.player_hp = [20, 20]
	engine.mana_pools[0] = { C.FIRE: 1 }

	var flare_data := _make_card_data(
		"flare",
		CardTypes.CardType.TACTIC,
		3, # Native SS3, but hard-cast forces SS1
		{ C.FIRE: 1 },
		{},
		[{ "op": "DAMAGE_PLAYER", "amount": 3 }],
		"ON_SPELL_CAST",
		{ "from_opponent": true }
	)
	var flare := _make_instance(engine, flare_data, 0, CardTypes.Zone.HAND)

	var ok := engine.activate_tactic(0, flare, TacticRules.ActivationMode.HARD_CAST_SS1, Vector2i(2, 4))
	_assert_true(ok, "HARD_CAST_SS1 should resolve on own turn without condition")
	_assert_eq(engine.player_hp[1], 17, "Hard-cast tactic should apply its effect")
	_assert_eq(engine.mana_pools[0].get(C.FIRE, 0), 0, "Hard-cast should pay full cost")
	_assert_eq(engine.active_player, 1, "Turn should pass after SS1 hard-cast")
func _build_soak_deck(owner_id: int, size: int = 16) -> Array:
	var C := CardTypes.ManaColor
	var deck: Array = []
	for i in range(size):
		var data: CardTypes.CardData
		match i % 4:
			0, 1:
				data = _make_card_data("soak_unit_%d" % i, CardTypes.CardType.UNIT, 1, { C.FIRE: 1 }, { C.FIRE: 1 })
				data.attack = 2 + (i % 2)
				data.max_hp = 3 + (i % 2)
				data.move_range = 1
				data.attack_range = 1
				data.resourceful_turns = 1
			2:
				data = _make_card_data("soak_bolt_%d" % i, CardTypes.CardType.SPELL, 2, { C.FIRE: 1 }, {}, [{ "op": "DAMAGE_PLAYER", "amount": 2 }])
			_:
				data = _make_card_data(
					"soak_ward_%d" % i,
					CardTypes.CardType.TACTIC,
					3,
					{ C.LIGHT: 1 },
					{},
					[{ "op": "NEGATE_SPELL", "amount": 0 }],
					"ON_SPELL_CAST",
					{ "from_opponent": true }
				)
		var inst := CardTypes.CardInstance.new(_uid_seq, data, owner_id)
		_uid_seq += 1
		inst.zone = CardTypes.Zone.DECK
		deck.append(inst)
	return deck

func _test_ai_vs_ai_soak() -> void:
	const MAX_STEPS := 600
	const MAX_ROUNDS := 200

	var engine := RuleEngine.new()
	engine.deck_out_mode = "LOSS"
	engine.draw_per_round = 1
	engine.start_match(_build_soak_deck(0, 14), _build_soak_deck(1, 14), 4, 1337)

	var ai := AIController.new()
	var game_over_events: Array[int] = []
	engine.game_over.connect(func(winner_id: int) -> void:
		game_over_events.append(winner_id)
	)

	var pending_response: Dictionary = {}
	var consecutive_no_progress := 0
	var steps := 0
	var hit_step_cap := false

	while not engine.match_ended and steps < MAX_STEPS:
		steps += 1

		if engine.round_number > MAX_ROUNDS:
			_failures += 1
			printerr("FAIL: AI soak exceeded MAX_ROUNDS (%d)" % MAX_ROUNDS)
			break

		if not engine.chain.is_empty():
			var prio := engine.chain_resolver.priority_player
			var resp := ai.choose_chain_response(engine, prio, pending_response)
			if resp.get("action", "PASS") == "RESPOND":
				var ok := engine.activate_tactic(
					prio,
					resp["card"],
					resp["mode"],
					resp.get("target_pos", Vector2i.ZERO),
					pending_response.get("event_name", ""),
					pending_response.get("event_ctx", {})
				)
				if not ok:
					engine.chain_resolver.pass_priority(engine, prio)
				consecutive_no_progress = 0
			else:
				var resolved_events := engine.chain_resolver.pass_priority(engine, prio)
				if not resolved_events.is_empty():
					pending_response.clear()
			continue

		var actor := engine.active_player
		var cmd := ai.choose_turn_action(engine, actor)
		var action: String = cmd.get("action", "PASS")
		var made_progress := false

		match action:
			"COMMIT_RESOURCE":
				made_progress = engine.commit_to_resource_row(actor, cmd["card"])
			"PLAY_CARD":
				var target_pos: Vector2i = cmd.get("target_pos", Vector2i.ZERO)
				made_progress = engine.play_card_to_chain(actor, cmd["card"], target_pos)
				if made_progress and not engine.chain.is_empty():
					pending_response = {
						"event_name": "ON_SPELL_CAST",
						"event_ctx": { "actor_id": actor, "spell_speed": cmd["card"].data.spell_speed }
					}
			"SET_TACTIC":
				made_progress = engine.set_tactic_face_down(actor, cmd["card"])
			"MOVE":
				made_progress = engine.unit_move(actor, cmd["unit"], cmd["dest"])
			"ATTACK_UNIT":
				var res: Dictionary = engine.unit_attack(actor, cmd["unit"], cmd["target_pos"])
				made_progress = res.get("ok", false)
			"ATTACK_PLAYER":
				var res: Dictionary = engine.attack_player(actor, cmd["unit"], cmd["target_player_id"])
				made_progress = res.get("ok", false)
				if made_progress and res.get("winner_id", -1) == -1:
					pending_response = {
						"event_name": "ON_DIRECT_ATTACK",
						"event_ctx": { "actor_id": actor, "spell_speed": 0 }
					}
			_:
				engine.pass_activation(actor)

		if made_progress:
			consecutive_no_progress = 0
		else:
			consecutive_no_progress += 1

		_assert_true(consecutive_no_progress < 64, "AI soak detected possible pass/commit softlock")
		_assert_true(engine.player_hp[0] >= 0 and engine.player_hp[1] >= 0, "Player HP must stay non-negative")

	if not engine.match_ended and steps >= MAX_STEPS:
		hit_step_cap = true

	_assert_true(not hit_step_cap, "AI vs AI soak should finish before MAX_STEPS (%d)" % MAX_STEPS)
	if engine.match_ended:
		_assert_eq(game_over_events.size(), 1, "game_over should emit exactly once on soak termination")
