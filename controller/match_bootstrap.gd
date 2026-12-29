class_name MatchBootstrap
extends Node

signal inspector_card_changed(card: CardTypes.CardInstance)
signal inspector_cleared()
signal match_finished(winner_id: int)

@export var cards_json_path: String = "res://data/cards.json"
@export var opening_hand_size: int = 5
@export var deck_copies_per_card: int = 4
@export var rng_seed: int = 0
@export var deck_out_mode: String = "LOSS"
@export var deck_out_damage: int = 2
@export var ai_think_delay_sec: float = 0.35
@export var viewer_player_id: int = 0

@export var board_view_path: NodePath
@export var match_controller_path: NodePath

var board_view: BoardView
var controller: MatchController
var engine: RuleEngine
var ai: AIController
var database: CardDatabase

var _selected_unit: CardTypes.CardInstance = null
var _selected_hand_card: CardTypes.CardInstance = null
var _next_uid: int = 1

func _ready() -> void:
	board_view = get_node_or_null(board_view_path) as BoardView
	controller = get_node_or_null(match_controller_path) as MatchController

	if controller == null:
		controller = MatchController.new()
		controller.name = "MatchController"
		add_child(controller)

	controller.ai_think_delay_sec = ai_think_delay_sec

	if board_view != null:
		_connect_board_signals()

	start_new_match()

func start_new_match(custom_deck_ids: Array[String] = []) -> bool:
	database = CardDatabase.new()
	if board_view != null:
		board_view.bind_controller(controller)
	
	if not database.load_from_file(cards_json_path):
		push_error("MatchBootstrap: failed to load cards from %s" % cards_json_path)
		return false

	var deck_ids := custom_deck_ids
	if deck_ids.is_empty():
		deck_ids = ["fire_drake", "spark_bolt", "mirror_ward"]

	_next_uid = 1
	var deck_0 := _build_deck(deck_ids, 0, deck_copies_per_card)
	var deck_1 := _build_deck(deck_ids, 1, deck_copies_per_card)

	engine = RuleEngine.new()
	engine.deck_out_mode = deck_out_mode
	engine.deck_out_damage = deck_out_damage
	engine.draw_per_round = 1
	engine.start_match(deck_0, deck_1, opening_hand_size, rng_seed)

	# Seed initial mana for test/prototype playability
	for pid in [0, 1]:
		ManaResolver.add_to_pool(engine.mana_pools[pid], {
			CardTypes.ManaColor.FIRE: 2,
			CardTypes.ManaColor.LIGHT: 1,
			CardTypes.ManaColor.COLORLESS: 1
		})

	_clear_selection()
	ai = AIController.new()

	if not controller.match_ended.is_connected(_on_controller_match_ended):
		controller.match_ended.connect(_on_controller_match_ended)

	if board_view != null:
		board_view.bind_controller(controller, viewer_player_id)
		board_view.set_direct_target_enabled(viewer_player_id, false)
		board_view.set_direct_target_enabled(1 - viewer_player_id, true)

	controller.bind(engine, ai)
	_refresh_highlights()
	print("BOOT CHECK: bv=", board_view, " bv_ctrl=", (board_view.controller if board_view else null),
	" boot_ctrl=", controller, " eng=", engine, " ctrl_eng=", (controller.engine if controller else null))
	return true

func submit_selected_as_resource() -> bool:
	if _selected_hand_card == null or controller == null:
		return false
	var ok := controller.submit_resource(_selected_hand_card)
	if ok:
		_clear_selection()
		_refresh_highlights()
	return ok

func submit_selected_as_tactic_set() -> bool:
	if _selected_hand_card == null or controller == null:
		return false
	var ok := controller.submit_set_tactic(_selected_hand_card)
	if ok:
		_clear_selection()
		_refresh_highlights()
	return ok

func submit_pass_turn() -> void:
	if controller == null:
		return
	_clear_selection()
	controller.request_pass_activation(viewer_player_id)
	_refresh_highlights()

func _build_deck(deck_ids: Array[String], owner_id: int, copies: int) -> Array:
	var out: Array = []
	for _c in range(copies):
		for card_id in deck_ids:
			var inst := database.create_instance(card_id, owner_id, _next_uid)
			_next_uid += 1
			if inst != null:
				out.append(inst)
	return out

func _connect_board_signals() -> void:
	if not board_view.tile_clicked.is_connected(_on_tile_clicked):
		board_view.tile_clicked.connect(_on_tile_clicked)
	if not board_view.direct_attack_clicked.is_connected(_on_direct_attack_clicked):
		board_view.direct_attack_clicked.connect(_on_direct_attack_clicked)
	if not board_view.hand_card_clicked.is_connected(_on_hand_card_clicked):
		board_view.hand_card_clicked.connect(_on_hand_card_clicked)
	if not board_view.hand_card_dropped.is_connected(_on_hand_card_dropped):
		board_view.hand_card_dropped.connect(_on_hand_card_dropped)
	if not board_view.card_inspected.is_connected(_on_card_inspected):
		board_view.card_inspected.connect(_on_card_inspected)
	if not board_view.card_inspect_cleared.is_connected(_on_card_inspect_cleared):
		board_view.card_inspect_cleared.connect(_on_card_inspect_cleared)
	if not board_view.response_option_selected.is_connected(_on_response_option_selected):
		board_view.response_option_selected.connect(_on_response_option_selected)
	if not board_view.chain_pass_requested.is_connected(_on_chain_pass_requested):
		board_view.chain_pass_requested.connect(_on_chain_pass_requested)
	if not board_view.controller_bound.is_connected(_on_board_controller_bound):
		board_view.controller_bound.connect(_on_board_controller_bound)

func _on_board_controller_bound(_ctrl: MatchController) -> void:
	_clear_selection()
	_refresh_highlights()

func _on_hand_card_clicked(card: CardTypes.CardInstance) -> void:
	if card == null or card.owner_id != viewer_player_id:
		return
	_selected_unit = null
	_selected_hand_card = null if _selected_hand_card == card else card
	_refresh_highlights()

func _on_hand_card_dropped(card: CardTypes.CardInstance, target_pos: Vector2i, target_player_id: int) -> void:
	if card == null or controller == null:
		return

	if target_player_id != -1 and card.data.card_type == CardTypes.CardType.SPELL:
		if controller.submit_play_card(card, BoardState.PLAYER_POS.get(target_player_id, Vector2i(-1, -1))):
			_clear_selection()
			_refresh_highlights()
		return

	if not BoardState.is_in_bounds(target_pos):
		return

	if card.data.card_type == CardTypes.CardType.TACTIC and card.data.spell_speed <= 1:
		if controller.submit_hard_cast_tactic(card, target_pos):
			_clear_selection()
			_refresh_highlights()
		return

	if controller.submit_play_card(card, target_pos):
		_clear_selection()
		_refresh_highlights()

func _on_tile_clicked(pos: Vector2i) -> void:
	if engine == null or controller == null:
		return

	# 1. If a hand card is selected, try playing it to this tile
	if _selected_hand_card != null:
		var card := _selected_hand_card
		if card.data.card_type == CardTypes.CardType.TACTIC and card.data.spell_speed <= 1:
			if controller.submit_hard_cast_tactic(card, pos):
				_clear_selection()
				_refresh_highlights()
				return
		if controller.submit_play_card(card, pos):
			_clear_selection()
			_refresh_highlights()
			return

	# 2. If a unit is already selected, try attacking an enemy on pos or moving to pos
	if _selected_unit != null and pos != _selected_unit.grid_pos:
		var target_unit := engine.board.get_unit_at(pos)
		if target_unit != null and target_unit.owner_id != viewer_player_id:
			var atk_res := controller.submit_unit_attack(_selected_unit, pos)
			if atk_res.get("ok", false):
				_clear_selection()
				_refresh_highlights()
				return
		if controller.submit_unit_move(_selected_unit, pos):
			_clear_selection()
			_refresh_highlights()
			return

	# 3. Otherwise select an acting friendly unit on pos
	var clicked_unit := engine.board.get_unit_at(pos)
	if clicked_unit != null and engine.can_unit_act(viewer_player_id, clicked_unit):
		_selected_hand_card = null
		_selected_unit = null if _selected_unit == clicked_unit else clicked_unit
	else:
		_clear_selection()

	_refresh_highlights()

func _on_direct_attack_clicked(target_player_id: int) -> void:
	if _selected_unit == null or controller == null:
		return
	var res := controller.submit_direct_attack(_selected_unit, target_player_id)
	if res.get("ok", false):
		_clear_selection()
		_refresh_highlights()

func _on_response_option_selected(card: CardTypes.CardInstance, mode: int, target_pos: Vector2i) -> void:
	if controller == null:
		return
	controller.submit_chain_response(card, mode, target_pos)
	_refresh_highlights()

func _on_chain_pass_requested() -> void:
	if controller == null:
		return
	controller.request_chain_pass(viewer_player_id)
	_refresh_highlights()

func _on_card_inspected(card: CardTypes.CardInstance) -> void:
	inspector_card_changed.emit(card)

func _on_card_inspect_cleared() -> void:
	inspector_cleared.emit()

func _on_controller_match_ended(winner_id: int) -> void:
	_clear_selection()
	match_finished.emit(winner_id)

func _clear_selection() -> void:
	_selected_unit = null
	_selected_hand_card = null

func _refresh_highlights() -> void:
	if board_view == null or engine == null or controller == null:
		return
	if controller.match_locked or controller.is_busy or not engine.chain.is_empty() or engine.active_player != viewer_player_id:
		board_view.clear_highlights()
		return

	var enemy_id := 1 - viewer_player_id
	var move_tiles: Array[Vector2i] = []
	var summon_tiles: Array[Vector2i] = []
	var attack_tiles: Array[Vector2i] = []
	var selected_pos := Vector2i(-1, -1)
	var can_direct := false

	if _selected_hand_card != null and _selected_hand_card.data.card_type == CardTypes.CardType.UNIT:
		for y in range(BoardState.ROWS):
			for x in range(BoardState.COLS):
				var p := Vector2i(x, y)
				if BoardState.is_in_player_half(p, viewer_player_id) and not engine.board.is_occupied(p):
					summon_tiles.append(p)
	elif _selected_unit != null and engine.can_unit_act(viewer_player_id, _selected_unit):
		selected_pos = _selected_unit.grid_pos
		move_tiles = engine.board.get_valid_moves(_selected_unit)
		can_direct = engine.board.can_attack_player(_selected_unit, enemy_id)
		for pos in engine.board.tiles.keys():
			var defender: CardTypes.CardInstance = engine.board.tiles[pos]
			if defender == null or defender.owner_id == viewer_player_id:
				continue
			if BoardState.chebyshev_dist(_selected_unit.grid_pos, pos) <= _selected_unit.data.attack_range:
				if not engine.board.is_blocked_by_ally(_selected_unit.grid_pos, pos, viewer_player_id):
					attack_tiles.append(pos)

	board_view.apply_highlights(
		selected_pos,
		move_tiles,
		summon_tiles,
		attack_tiles,
		can_direct,
		enemy_id,
		engine.board
	)
