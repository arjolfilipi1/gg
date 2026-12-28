class_name BoardView
extends Control

signal tile_clicked(pos: Vector2i)
signal direct_attack_clicked(target_player_id: int)
signal hand_card_clicked(card: CardTypes.CardInstance)
signal hand_card_dropped(card: CardTypes.CardInstance, target_pos: Vector2i, target_player_id: int)
signal card_inspected(card: CardTypes.CardInstance)
signal card_inspect_cleared()

@export var card_view_scene: PackedScene
@export var board_unit_scale: Vector2 = Vector2(0.72, 0.72)
@export var hand_card_scale: float = 0.95
@export var hand_fan_angle_deg: float = 10.0
@export var hand_fan_lift_px: float = 14.0

const COLOR_MOVE := Color(0.22, 0.78, 0.48, 0.35)
const COLOR_SUMMON := Color(0.25, 0.62, 0.95, 0.28)
const COLOR_ATTACK := Color(0.92, 0.28, 0.28, 0.40)
const COLOR_SELECTED := Color(1.0, 0.85, 0.25, 0.42)

var _tile_buttons: Dictionary = {} # Vector2i -> Button
var _tile_overlays: Dictionary = {} # Vector2i -> ColorRect
var _unit_views: Dictionary = {} # int (uid) -> CardView
var _hand_views: Array[CardView] = []
var _selected_tile: Vector2i = Vector2i(-1, -1)

@onready var top_player_target: Button = $BoardPanel/BoardMargin/BoardVBox/TopPlayerTarget
@onready var bottom_player_target: Button = $BoardPanel/BoardMargin/BoardVBox/BottomPlayerTarget
@onready var grid_stage: Control = $BoardPanel/BoardMargin/BoardVBox/GridStage
@onready var tiles_grid: GridContainer = $BoardPanel/BoardMargin/BoardVBox/GridStage/TilesGrid
@onready var unit_layer: Control = $BoardPanel/BoardMargin/BoardVBox/GridStage/UnitLayer
@onready var hand_container: HBoxContainer = $HandPanel/HandMargin/HandScroll/HandContainer

func _ready() -> void:
	_build_grid_tiles()
	top_player_target.pressed.connect(func() -> void: direct_attack_clicked.emit(1))
	bottom_player_target.pressed.connect(func() -> void: direct_attack_clicked.emit(0))
	grid_stage.resized.connect(_reposition_all_units)

func sync_from_engine(engine: RuleEngine, viewer_player_id: int = 0, ready_uids: Dictionary = {}) -> void:
	if engine == null:
		return
	_sync_board_units(engine.board, ready_uids)
	_sync_hand(engine.hands.get(viewer_player_id ) or [])
	_reposition_all_units()

func clear_highlights() -> void:
	_selected_tile = Vector2i(-1, -1)
	for pos in _tile_overlays.keys():
		var overlay: ColorRect = _tile_overlays[pos]
		overlay.visible = false
	top_player_target.modulate = Color.WHITE
	bottom_player_target.modulate = Color.WHITE
	for view in _unit_views.values():
		view.set_highlight(false)

func apply_highlights(
	selected_pos: Vector2i = Vector2i(-1, -1),
	move_tiles: Array[Vector2i] = [],
	summon_tiles: Array[Vector2i] = [],
	attack_tiles: Array[Vector2i] = [],
	can_direct_attack_enemy: bool = false,
	enemy_player_id: int = 1
) -> void:
	clear_highlights()
	_selected_tile = selected_pos

	for pos in summon_tiles:
		_set_tile_overlay(pos, COLOR_SUMMON)
	for pos in move_tiles:
		_set_tile_overlay(pos, COLOR_MOVE)
	for pos in attack_tiles:
		_set_tile_overlay(pos, COLOR_ATTACK)
		if _unit_views.has(pos):
			pass
	if BoardState.is_in_bounds(selected_pos):
		_set_tile_overlay(selected_pos, COLOR_SELECTED)

	if can_direct_attack_enemy:
		var target_btn := top_player_target if enemy_player_id == 1 else bottom_player_target
		target_btn.modulate = Color(1.0, 0.52, 0.52, 1.0)

func set_direct_target_enabled(player_id: int, enabled: bool) -> void:
	if player_id == 1:
		top_player_target.disabled = not enabled
	else:
		bottom_player_target.disabled = not enabled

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

			btn.pressed.connect(func() -> void: tile_clicked.emit(pos))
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
			view.mouse_filter = Control.MOUSE_FILTER_IGNORE # Let tile button handle clicks
			unit_layer.add_child(view)
			_unit_views[unit.uid] = view

		view.bind_card(unit, false)
		view.scale = board_unit_scale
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
	for uid in _unit_views.keys():
		var view: CardView = _unit_views[uid]
		if view.card_instance == null:
			continue
		var pos: Vector2i = view.card_instance.grid_pos
		if not _tile_buttons.has(pos):
			continue
		var tile_btn: Button = _tile_buttons[pos]
		var tile_rect := Rect2(tile_btn.global_position - unit_layer.global_position, tile_btn.size)
		var scaled_size := view.custom_minimum_size * view.scale
		view.position = tile_rect.position + (tile_rect.size - scaled_size) * 0.5

func _sync_hand(hand_cards: Array) -> void:
	for view in _hand_views:
		view.queue_free()
	_hand_views.clear()

	var count := hand_cards.size()
	for i in range(count):
		var card: CardTypes.CardInstance = hand_cards[i]
		var view := _create_card_view()
		view.enable_drag = true
		view.hover_scale = 1.12
		view.scale = Vector2.ONE * hand_card_scale
		hand_container.add_child(view)
		view.bind_card(card, false)
		_apply_hand_fan_offset(view, i, count)

		view.card_clicked.connect(func(_v: CardView, c: CardTypes.CardInstance) -> void:
			hand_card_clicked.emit(c)
		)
		view.card_hovered.connect(func(_v: CardView, c: CardTypes.CardInstance) -> void:
			card_inspected.emit(c)
		)
		view.card_unhovered.connect(func(_v: CardView, _c: CardTypes.CardInstance) -> void:
			card_inspect_cleared.emit()
		)
		view.card_drag_dropped.connect(_on_hand_card_drag_dropped)
		_hand_views.append(view)

func _apply_hand_fan_offset(view: CardView, index: int, total: int) -> void:
	if total <= 1:
		view.rotation_degrees = 0.0
		view.position.y = 0.0
		return
	var norm := (float(index) / float(total - 1)) * 2.0 - 1.0 # -1.0 .. 1.0
	view.rotation_degrees = norm * hand_fan_angle_deg
	view.position.y = abs(norm) * hand_fan_lift_px

func _on_hand_card_drag_dropped(_view: CardView, card: CardTypes.CardInstance, drop_global_pos: Vector2) -> void:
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
	var fallback := CardView.new()
	return fallback
