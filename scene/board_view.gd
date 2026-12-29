class_name BoardView
extends Control

signal tile_clicked(pos: Vector2i)
signal direct_attack_clicked(target_player_id: int)
signal hand_card_clicked(card: CardTypes.CardInstance)
signal hand_card_dropped(card: CardTypes.CardInstance, target_pos: Vector2i, target_player_id: int)
signal card_inspected(card: CardTypes.CardInstance)
signal card_inspect_cleared()

signal controller_bound(controller: MatchController)
signal response_prompt_updated(player_id: int, options: Array)
signal response_option_selected(card: CardTypes.CardInstance, mode: int, target_pos: Vector2i)
signal chain_pass_requested()
signal match_end_displayed(winner_id: int)
signal deck_out_notified(player_id: int)
signal card_action_requested(action_id: String, card: CardTypes.CardInstance)

@export var card_view_scene: PackedScene
@export var board_unit_scale: Vector2 = Vector2(0.72, 0.72)
@export var hand_card_scale: float = 0.95
@export var hand_fan_angle_deg: float = 10.0
@export var hand_fan_lift_px: float = 14.0

const COLOR_MOVE := Color(0.22, 0.78, 0.48, 0.35)
const COLOR_SUMMON := Color(0.25, 0.62, 0.95, 0.28)
const COLOR_ATTACK := Color(0.92, 0.28, 0.28, 0.40)
const COLOR_SELECTED := Color(1.0, 0.85, 0.25, 0.42)

var controller: MatchController
var viewer_player_id: int = 0
var latest_snapshot: Dictionary = {}
var pending_response_options: Array = []

var _tile_buttons: Dictionary = {} # Vector2i -> Button
var _tile_overlays: Dictionary = {} # Vector2i -> ColorRect
var _unit_views: Dictionary = {} # int (uid) -> CardView
var _hand_views: Array[CardView] = []
var _selected_tile: Vector2i = Vector2i(-1, -1)
var _input_locked: bool = false

@onready var top_player_target: Button = $BoardPanel/BoardMargin/BoardVBox/TopPlayerTarget
@onready var bottom_player_target: Button = $BoardPanel/BoardMargin/BoardVBox/BottomPlayerTarget
@onready var grid_stage: Control = $BoardPanel/BoardMargin/BoardVBox/GridStage
@onready var tiles_grid: GridContainer = $BoardPanel/BoardMargin/BoardVBox/GridStage/TilesGrid
@onready var unit_layer: Control = $BoardPanel/BoardMargin/BoardVBox/GridStage/UnitLayer
@onready var hand_container: HBoxContainer = $HandPanel/HandMargin/HandScroll/HandContainer
@onready var hand_panel: PanelContainer = $HandPanel
@onready var pass_priority_button: Button = get_node_or_null("ButtonContainer/PassPriorityButton")
@onready var end_turn_button: Button = get_node_or_null("ButtonContainer/EndTurnButton")
@onready var turn_label: Label = get_node_or_null("StatusVBox/TurnLabel")
@onready var priority_label: Label = get_node_or_null("StatusVBox/PriorityLabel")
@onready var chain_label: Label = get_node_or_null("StatusVBox/ChainLabel")
@onready var action_panel: CardActionPanel = get_node_or_null("CardActionPanel")

func _ready() -> void:
	_build_grid_tiles()
	top_player_target.pressed.connect(func() -> void:
		if _can_human_interact():
			direct_attack_clicked.emit(1)
	)
	bottom_player_target.pressed.connect(func() -> void:
		if _can_human_interact():
			direct_attack_clicked.emit(0)
	)
	grid_stage.resized.connect(_reposition_all_units)
	if action_panel != null:
		action_panel.action_requested.connect(func(action_id: String, card: CardTypes.CardInstance) -> void:
			card_action_requested.emit(action_id, card)
		)
		action_panel.panel_hovered.connect(func(active: bool) -> void:
			if not active:
				action_panel.schedule_hide()
		)
	if pass_priority_button != null:
		pass_priority_button.pressed.connect(func() -> void:
			if controller == null or controller.engine == null or controller.match_locked or controller.is_busy:
				return
			if not controller.engine.chain.is_empty():
				request_response_pass()
			else:
				controller.request_pass_activation(viewer_player_id)
		)
func bind_controller(p_controller: MatchController, p_viewer_player_id: int = 0) -> void:
	_disconnect_controller()
	controller = p_controller
	viewer_player_id = p_viewer_player_id
	pending_response_options.clear()

	if controller == null:
		_set_input_locked(false)
		return

	if not controller.state_changed.is_connected(_on_controller_state_changed):
		controller.state_changed.connect(_on_controller_state_changed)
	if not controller.prompt_response.is_connected(_on_controller_prompt_response):
		controller.prompt_response.connect(_on_controller_prompt_response)
	if not controller.match_ended.is_connected(_on_controller_match_ended):
		controller.match_ended.connect(_on_controller_match_ended)
	if not controller.deck_out_occurred.is_connected(_on_controller_deck_out_occurred):
		controller.deck_out_occurred.connect(_on_controller_deck_out_occurred)

	controller_bound.emit(controller)

	if controller.engine != null:
		sync_from_engine(controller.engine, viewer_player_id)
	_apply_controller_phase_lock()

func submit_response_option(card: CardTypes.CardInstance, mode: int, target_pos: Vector2i) -> bool:
	if controller == null or not _can_human_respond():
		return false
	response_option_selected.emit(card, mode, target_pos)
	return controller.submit_chain_response(card, mode, target_pos)

func request_response_pass() -> void:
	if controller == null or not _can_human_respond():
		return
	chain_pass_requested.emit()
	controller.request_chain_pass(viewer_player_id)

func sync_from_engine(engine: RuleEngine, p_viewer_player_id: int = 0, ready_uids: Dictionary = {}) -> void:
	if engine == null:
		return
	viewer_player_id = p_viewer_player_id
	_sync_board_units(engine.board, ready_uids)
	var viewer_player_hand = engine.hands.get(viewer_player_id)
	_sync_hand( viewer_player_hand)
	call_deferred("_reposition_all_units")

func clear_highlights() -> void:
	_selected_tile = Vector2i(-1, -1)
	for pos in _tile_overlays.keys():
		var overlay: ColorRect = _tile_overlays[pos]
		overlay.visible = false
	top_player_target.modulate = Color.WHITE
	bottom_player_target.modulate = Color.WHITE
	for view in _unit_views.values():
		view.set_highlight(false)
	action_panel.hide_panel()
func apply_highlights(
	selected_pos: Vector2i = Vector2i(-1, -1),
	move_tiles: Array[Vector2i] = [],
	summon_tiles: Array[Vector2i] = [],
	attack_tiles: Array[Vector2i] = [],
	can_direct_attack_enemy: bool = false,
	enemy_player_id: int = 1,
	board: BoardState = null
) -> void:
	clear_highlights()
	_selected_tile = selected_pos

	for pos in summon_tiles:
		_set_tile_overlay(pos, COLOR_SUMMON)
	for pos in move_tiles:
		_set_tile_overlay(pos, COLOR_MOVE)
	for pos in attack_tiles:
		_set_tile_overlay(pos, COLOR_ATTACK)
		var target_unit := _resolve_unit_at_pos(pos, board)
		if target_unit != null and _unit_views.has(target_unit.uid):
			var unit_view: CardView = _unit_views[target_unit.uid]
			unit_view.set_highlight(true, COLOR_ATTACK)
	if BoardState.is_in_bounds(selected_pos):
		_set_tile_overlay(selected_pos, COLOR_SELECTED)

	if can_direct_attack_enemy:
		var target_btn := top_player_target if enemy_player_id == 1 else bottom_player_target
		target_btn.modulate = Color(1.0, 0.52, 0.52, 1.0)

func set_direct_target_enabled(player_id: int, enabled: bool) -> void:
	var allow := enabled and not _input_locked
	if player_id == 1:
		top_player_target.disabled = not allow
	else:
		bottom_player_target.disabled = not allow

func _disconnect_controller() -> void:
	if controller == null:
		return
	if controller.state_changed.is_connected(_on_controller_state_changed):
		controller.state_changed.disconnect(_on_controller_state_changed)
	if controller.prompt_response.is_connected(_on_controller_prompt_response):
		controller.prompt_response.disconnect(_on_controller_prompt_response)
	if controller.match_ended.is_connected(_on_controller_match_ended):
		controller.match_ended.disconnect(_on_controller_match_ended)
	if controller.deck_out_occurred.is_connected(_on_controller_deck_out_occurred):
		controller.deck_out_occurred.disconnect(_on_controller_deck_out_occurred)

func _on_controller_state_changed(snapshot: Dictionary) -> void:
	latest_snapshot = snapshot.duplicate(true)
	_apply_snapshot_to_targets(latest_snapshot)
	print("snapshot:",snapshot)
	if controller != null and controller.engine != null:
		var ready_uids := _collect_ready_unit_uids(controller.engine, viewer_player_id)
		sync_from_engine(controller.engine, viewer_player_id, ready_uids)

	_apply_controller_phase_lock()

func _on_controller_prompt_response(player_id: int, options: Array) -> void:
	if player_id != viewer_player_id:
		return
	pending_response_options = options.duplicate(true)
	_set_input_locked(false)
	response_prompt_updated.emit(player_id, pending_response_options)

func _on_controller_match_ended(winner_id: int) -> void:
	pending_response_options.clear()
	clear_highlights()
	_set_input_locked(true)
	top_player_target.disabled = true
	bottom_player_target.disabled = true
	match_end_displayed.emit(winner_id)

func _on_controller_deck_out_occurred(player_id: int) -> void:
	deck_out_notified.emit(player_id)

func _apply_snapshot_to_targets(snapshot: Dictionary) -> void:
	var hp: Array = snapshot.get("hp", [20, 20])
	var decks: Array = snapshot.get("deck_counts", [0, 0])
	var p0_hp := int(hp[0]) if hp.size() > 0 else 20
	var p1_hp := int(hp[1]) if hp.size() > 1 else 20
	var p0_deck := int(decks[0]) if decks.size() > 0 else 0
	var p1_deck := int(decks[1]) if decks.size() > 1 else 0
	if turn_label != null:
		turn_label.text = "Round %d | P%d" % [int(snapshot.get("round", 1)), int(snapshot.get("active_player", 0))]
	if priority_label != null:
		priority_label.text = "Priority: %s" % str(snapshot.get("priority_player", -1))
	if chain_label != null:
		chain_label.text = "Chain: %d" % int(snapshot.get("chain_depth", 0))
	top_player_target.text = "Player 1 (Top) — HP %d | Deck %d" % [p1_hp, p1_deck]
	bottom_player_target.text = "Player 0 (Bottom) — HP %d | Deck %d" % [p0_hp, p0_deck]

func _apply_controller_phase_lock() -> void:
	if controller == null:
		_set_input_locked(false)
		return

	var locked := controller.match_locked or controller.is_busy
	if not locked and controller.engine != null:
		match controller.phase:
			MatchController.Phase.PLAYER_ACTION:
				locked = controller.engine.active_player != viewer_player_id or not controller.engine.chain.is_empty()
			MatchController.Phase.CHAIN_PRIORITY:
				locked = controller.engine.chain_resolver == null or controller.engine.chain_resolver.priority_player != viewer_player_id
			MatchController.Phase.AI_THINKING, MatchController.Phase.ROUND_END, MatchController.Phase.GAME_OVER, MatchController.Phase.BOOT:
				locked = true

	_set_input_locked(locked)

func _set_input_locked(locked: bool) -> void:
	_input_locked = locked
	for pos in _tile_buttons.keys():
		var btn: Button = _tile_buttons[pos]
		btn.disabled = locked
	for view in _hand_views:
		view.enable_drag = not locked

func _can_human_interact() -> bool:
	if _input_locked or controller == null or controller.match_locked or controller.is_busy or controller.engine == null:
		return false
	return controller.phase == MatchController.Phase.PLAYER_ACTION and controller.engine.active_player == viewer_player_id and controller.engine.chain.is_empty()

func _can_human_respond() -> bool:
	if controller == null or controller.match_locked or controller.is_busy or controller.engine == null:
		return false
	if controller.phase != MatchController.Phase.CHAIN_PRIORITY or controller.engine.chain.is_empty():
		return false
	return controller.engine.chain_resolver != null and controller.engine.chain_resolver.priority_player == viewer_player_id

func _collect_ready_unit_uids(engine: RuleEngine, player_id: int) -> Dictionary:
	var ready := {}
	for unit in engine.board.tiles.values():
		if unit != null and engine.can_unit_act(player_id, unit):
			ready[unit.uid] = true
	return ready

func _resolve_unit_at_pos(pos: Vector2i, board: BoardState) -> CardTypes.CardInstance:
	if board != null:
		return board.get_unit_at(pos)
	if controller != null and controller.engine != null and controller.engine.board != null:
		return controller.engine.board.get_unit_at(pos)
	return null

func _build_grid_tiles() -> void:
	for child in tiles_grid.get_children():
		child.queue_free()
	_tile_buttons.clear()
	_tile_overlays.clear()
	tiles_grid.columns = BoardState.COLS

	# Render y from top (3) down to bottom (0) so Player 1 sits at top and Player 0 at bottom
	for y in range(BoardState.ROWS - 1, -1, -1):
		for x in range(BoardState.COLS):
			var pos := Vector2i(x, y)
			var btn := Button.new()
			btn.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			btn.size_flags_vertical = Control.SIZE_EXPAND_FILL
			btn.text = "(%d,%d)" % [x, y]
			btn.alignment = HORIZONTAL_ALIGNMENT_LEFT
			btn.vertical_icon_alignment = VERTICAL_ALIGNMENT_TOP

			var is_p0_half := y <= 1
			btn.modulate = Color(0.76, 0.90, 1.0, 1.0) if is_p0_half else Color(1.0, 0.80, 0.80, 1.0)

			var overlay := ColorRect.new()
			overlay.visible = false
			overlay.mouse_filter = Control.MOUSE_FILTER_IGNORE
			overlay.set_anchors_preset(Control.PRESET_FULL_RECT)
			btn.add_child(overlay)

			btn.pressed.connect(func() -> void:
				if _can_human_interact():
					tile_clicked.emit(pos)
			)
			tiles_grid.add_child(btn)
			_tile_buttons[pos] = btn
			_tile_overlays[pos] = overlay

func _set_tile_overlay(pos: Vector2i, color: Color) -> void:
	if not _tile_overlays.has(pos):
		return
	var overlay: ColorRect = _tile_overlays[pos]
	overlay.color = color
	overlay.visible = true

func _sync_board_units(board: BoardState, ready_uids: Dictionary) -> void:
	var active_uids: Dictionary = {}
	for pos in board.tiles.keys():
		var unit: CardTypes.CardInstance = board.tiles[pos]
		if unit == null:
			continue
		active_uids[unit.uid] = true

		var view: CardView = _unit_views.get(unit.uid, null)
		if view == null:
			view = _create_card_view()
			view.enable_drag = false
			view.hover_scale = 1.05
			view.mouse_filter = Control.MOUSE_FILTER_IGNORE
			unit_layer.add_child(view)
			_unit_views[unit.uid] = view

		view.bind_card(unit, false)
		view.set_base_scale(board_unit_scale)
		view.set_action_state(ready_uids.has(unit.uid), ready_uids.has(unit.uid))

	var stale_uids: Array = []
	for uid in _unit_views.keys():
		if not active_uids.has(uid):
			stale_uids.append(uid)
	for uid in stale_uids:
		var old_view: CardView = _unit_views[uid]
		_unit_views.erase(uid)
		old_view.queue_free()

func _reposition_all_units() -> void:
	if not is_node_ready() or unit_layer == null:
		return
	unit_layer.queue_redraw()
	for uid in _unit_views.keys():
		var view: CardView = _unit_views[uid]
		if view == null or view.card_instance == null:
			continue
		var pos: Vector2i = view.card_instance.grid_pos
		if not _tile_buttons.has(pos):
			continue
		var tile_btn: Button = _tile_buttons[pos]
		if tile_btn.size.x <= 0.0 or tile_btn.size.y <= 0.0:
			continue

		# Convert tile center from global space into unit_layer local space
		var tile_center_global := tile_btn.get_global_rect().get_center()
		var tile_center_local := unit_layer.get_global_transform().affine_inverse() * tile_center_global

		var effective_scale: Vector2 = view.scale
		var card_size: Vector2 = view.size if view.size != Vector2.ZERO else view.custom_minimum_size
		var scaled_size: Vector2 = card_size * effective_scale

		view.pivot_offset = Vector2.ZERO
		view.rotation = 0.0
		view.position = tile_center_local - scaled_size * 0.5

func _sync_hand(hand_cards: Array) -> void:
	for view in _hand_views:
		view.queue_free()
	_hand_views.clear()

	var count := hand_cards.size()
	for i in range(count):
		var card: CardTypes.CardInstance = hand_cards[i]
		var view := _create_card_view()
		view.enable_drag = not _input_locked
		view.hover_scale = 1.12
		view.set_base_scale(Vector2.ONE * hand_card_scale)
		hand_container.add_child(view)
		view.bind_card(card, false)
		_apply_hand_fan_offset(view, i, count)

		view.card_clicked.connect(func(_v: CardView, c: CardTypes.CardInstance) -> void:
			if _can_human_interact():
				hand_card_clicked.emit(c)
		)
		view.card_hovered.connect(func(_v: CardView, c: CardTypes.CardInstance) -> void:
			card_inspected.emit(c)
			_show_action_panel_for_card(_v, c)
		)
		view.card_unhovered.connect(func(_v: CardView, _c: CardTypes.CardInstance) -> void:
			card_inspect_cleared.emit()
			#_on_card_hover_exit()
		)
		view.card_drag_dropped.connect(_on_hand_card_drag_dropped)
		_hand_views.append(view)

func _apply_hand_fan_offset(view: CardView, index: int, total: int) -> void:
	if total <= 1:
		view.rotation_degrees = 0.0
		view.position.y = 0.0
		return
	var norm := (float(index) / float(total - 1)) * 2.0 - 1.0
	view.rotation_degrees = norm * hand_fan_angle_deg
	view.position.y = abs(norm) * hand_fan_lift_px

func _on_hand_card_drag_dropped(_view: CardView, card: CardTypes.CardInstance, drop_global_pos: Vector2) -> void:
	if not _can_human_interact():
		return
	if top_player_target.get_global_rect().has_point(drop_global_pos):
		hand_card_dropped.emit(card, Vector2i(-1, -1), 1)
		return
	if bottom_player_target.get_global_rect().has_point(drop_global_pos):
		hand_card_dropped.emit(card, Vector2i(-1, -1), 0)
		return

	for pos in _tile_buttons.keys():
		var btn: Button = _tile_buttons[pos]
		if btn.get_global_rect().has_point(drop_global_pos):
			hand_card_dropped.emit(card, pos, -1)
			return

	hand_card_dropped.emit(card, Vector2i(-1, -1), -1)

func _create_card_view() -> CardView:
	if card_view_scene != null:
		return card_view_scene.instantiate() as CardView
	return CardView.new()
func _unhandled_input(event: InputEvent) -> void:
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_P:
		_debug_print_hand()
	if event is InputEventKey and event.pressed and not event.echo and event.keycode == KEY_H:
		hand_panel.visible = not hand_panel.visible
func _debug_print_hand() -> void:
	var engine: RuleEngine = controller.engine if controller != null else null
	
	if engine == null:
		print("[HAND DEBUG] controller/engine is null")
		return
	var hand_array = engine.hands.get(viewer_player_id)
	if hand_array == null:
		hand_array = []
	var hand: Array = hand_array
	var names: Array[String] = []
	for card in hand:
		if card == null:
			names.append("<null card>")
		elif card.data == null:
			names.append("uid=%d:<null data>" % card.uid)
		else:
			names.append("%s (uid=%d, zone=%s)" % [card.data.name, card.uid, str(card.zone)])
	print("_input_locked == %s, controller.is_busy == %s, and controller.match_locked == %s."
	%[
		str(_input_locked),str(controller.is_busy),str(controller.match_locked)
	])
	print(
		"[HAND DEBUG] p%d count=%d | hand_views=%d | container_children=%d | hand_panel_rect=%s | hand_scroll_rect=%s | cards=%s"
		% [
			viewer_player_id,
			hand.size(),
			_hand_views.size(),
			hand_container.get_child_count(),
			str(hand_container.get_global_rect()) if has_node("HandPanel") else "n/a",
			str(hand_container.get_parent().get_global_rect()) if hand_container != null else "n/a",
			", ".join(names)
		]
	)
func _show_action_panel_for_card(view: CardView, card: CardTypes.CardInstance) -> void:
	if action_panel == null or card == null or card.data == null:
		return
	var engine: RuleEngine = controller.engine if controller != null else null
	var can_act := _can_human_interact() and engine != null
	var opts := _build_card_action_options(engine, card, can_act)
	action_panel.show_for_card(card, view.get_global_rect(), opts)

func _on_card_hover_exit() -> void:
	if action_panel != null:
		action_panel.schedule_hide()

func _build_card_action_options(engine: RuleEngine, card: CardTypes.CardInstance, can_act: bool) -> Dictionary:
	var is_hand := card.zone == CardTypes.Zone.HAND
	var is_board_unit := card.zone == CardTypes.Zone.BOARD and card.data.card_type == CardTypes.CardType.UNIT
	var is_tactic := card.data.card_type == CardTypes.CardType.TACTIC
	var affordable := false
	if engine != null:
		affordable = ManaResolver.try_pay_cost(engine.mana_pools[viewer_player_id], card.data.mana_cost) != null

	var can_move := false
	var can_attack := false
	var can_direct := false
	if is_board_unit and engine != null:
		var ready := engine.can_unit_act(viewer_player_id, card)
		can_move = ready and not engine.board.get_valid_moves(card).is_empty()
		can_direct = ready and engine.board.can_attack_player(card, 1 - viewer_player_id)
		for pos in engine.board.tiles.keys():
			var defender: CardTypes.CardInstance = engine.board.tiles[pos]
			if defender != null and defender.owner_id != viewer_player_id:
				if BoardState.chebyshev_dist(card.grid_pos, pos) <= card.data.attack_range and not engine.board.is_blocked_by_ally(card.grid_pos, pos, viewer_player_id):
					can_attack = true
					break

	return {
		"can_mana": is_hand,
		"mana_enabled": can_act and is_hand,
		"can_play": is_hand,
		"play_enabled": can_act and is_hand and affordable,
		"can_set_tactic": is_hand and is_tactic,
		"set_tactic_enabled": can_act and is_hand and is_tactic and affordable,
		"can_move": is_board_unit,
		"move_enabled": can_act and can_move,
		"can_attack": is_board_unit,
		"attack_enabled": can_act and can_attack,
		"can_direct_attack": is_board_unit,
		"direct_attack_enabled": can_act and can_direct,
	}
