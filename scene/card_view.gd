class_name CardView
extends Control

signal card_clicked(card_view: CardView, card: CardTypes.CardInstance)
signal card_hovered(card_view: CardView, card: CardTypes.CardInstance)
signal card_unhovered(card_view: CardView, card: CardTypes.CardInstance)
signal card_drag_started(card_view: CardView, card: CardTypes.CardInstance)
signal card_drag_dropped(card_view: CardView, card: CardTypes.CardInstance, global_pos: Vector2)

const MANA_COLORS := {
	CardTypes.ManaColor.EARTH: Color(0.56, 0.41, 0.24),
	CardTypes.ManaColor.WIND: Color(0.32, 0.78, 0.56),
	CardTypes.ManaColor.WATER: Color(0.24, 0.58, 0.92),
	CardTypes.ManaColor.DARK: Color(0.52, 0.25, 0.68),
	CardTypes.ManaColor.LIGHT: Color(0.96, 0.90, 0.55),
	CardTypes.ManaColor.FIRE: Color(0.92, 0.34, 0.22),
	CardTypes.ManaColor.COLORLESS: Color(0.65, 0.68, 0.74),
}

const MANA_SHORT := {
	CardTypes.ManaColor.EARTH: "E",
	CardTypes.ManaColor.WIND: "W",
	CardTypes.ManaColor.WATER: "U",
	CardTypes.ManaColor.DARK: "D",
	CardTypes.ManaColor.LIGHT: "L",
	CardTypes.ManaColor.FIRE: "F",
	CardTypes.ManaColor.COLORLESS: "C",
}

@export var art_lookup: Dictionary = {}
@export var hover_scale: float = 1.08
@export var enable_drag: bool = true

var card_instance: CardTypes.CardInstance = null
var face_down: bool = false
var is_selectable: bool = false
var is_ready_to_act: bool = false
var _base_scale: Vector2 = Vector2.ONE
var _is_dragging: bool = false
var _drag_offset: Vector2 = Vector2.ZERO
var _home_position: Vector2 = Vector2.ZERO

@onready var face_root: PanelContainer = $FaceRoot
@onready var card_back: PanelContainer = $CardBack
@onready var back_label: Label = $CardBack/BackLabel
@onready var name_label: Label = $FaceRoot/Margin/VBox/Header/NameLabel
@onready var speed_badge: Label = $FaceRoot/Margin/VBox/Header/SpeedBadge
@onready var cost_row: HBoxContainer = $FaceRoot/Margin/VBox/CostRow
@onready var art_rect: TextureRect = $FaceRoot/Margin/VBox/ArtPanel/ArtRect
@onready var type_label: Label = $FaceRoot/Margin/VBox/TypeRow/TypeLabel
@onready var resource_badge: Label = $FaceRoot/Margin/VBox/TypeRow/ResourceBadge
@onready var rules_label: RichTextLabel = $FaceRoot/Margin/VBox/RulesLabel
@onready var stats_row: HBoxContainer = $FaceRoot/Margin/VBox/StatsRow
@onready var atk_label: Label = $FaceRoot/Margin/VBox/StatsRow/AtkLabel
@onready var hp_label: Label = $FaceRoot/Margin/VBox/StatsRow/HpLabel
@onready var status_overlay: ColorRect = $StatusOverlay
@onready var highlight_border: ColorRect = $HighlightBorder
var _hover_exit_timer: float = 0.0
const HOVER_EXIT_GRACE_SEC := 0.06

func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	for child in find_children("*","Control",true,false):
		if child != null:
			child.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_base_scale = scale
	refresh()
	
func set_base_scale(p_scale: Vector2) -> void:
	_base_scale = p_scale
	if not _is_dragging:
		scale = _base_scale

func bind_card(instance: CardTypes.CardInstance, force_face_down: bool = false) -> void:
	card_instance = instance
	face_down = force_face_down
	refresh()

func set_highlight(active: bool, color: Color = Color(1.0, 0.85, 0.25, 0.22)) -> void:
	highlight_border.visible = active
	highlight_border.color = color

func set_action_state(selectable: bool, ready_to_act: bool = false) -> void:
	is_selectable = selectable
	is_ready_to_act = ready_to_act
	_update_status_overlay()

func refresh() -> void:
	if not is_node_ready():
		return
	if card_instance == null or card_instance.data == null:
		visible = false
		return
	visible = true

	var data: CardTypes.CardData = card_instance.data
	var should_hide := face_down or card_instance.zone == CardTypes.Zone.SET_TACTIC
	card_back.visible = should_hide
	face_root.visible = not should_hide

	if should_hide:
		back_label.text = "SET TACTIC" if card_instance.zone == CardTypes.Zone.SET_TACTIC else "CARD"
		_apply_owner_border(card_back)
		return

	name_label.text = data.name
	speed_badge.text = "SS%d" % data.spell_speed
	type_label.text = _card_type_name(data.card_type)

	_rebuild_cost_pips(data.mana_cost)
	_apply_art(data.id)
	_apply_owner_border(face_root)
	_update_resource_badge()
	_update_rules_text(data)
	_update_stats(data)
	_update_status_overlay()

func _card_type_name(t: CardTypes.CardType) -> String:
	match t:
		CardTypes.CardType.UNIT:
			return "UNIT"
		CardTypes.CardType.SPELL:
			return "SPELL"
		CardTypes.CardType.TACTIC:
			return "TACTIC"
		_:
			return "CARD"

func _apply_owner_border(panel: PanelContainer) -> void:
	if card_instance == null:
		return
	var style := panel.get_theme_stylebox("panel")
	if style is StyleBoxFlat:
		var copy := style.duplicate() as StyleBoxFlat
		copy.border_color = Color(0.28, 0.72, 0.95, 1.0) if card_instance.owner_id == 0 else Color(0.92, 0.36, 0.36, 1.0)
		panel.add_theme_stylebox_override("panel", copy)

func _rebuild_cost_pips(cost: Dictionary) -> void:
	for child in cost_row.get_children():
		child.queue_free()
	for color_key in cost.keys():
		var amount := int(cost[color_key])
		if amount <= 0:
			continue
		var pip := Label.new()
		pip.text = "%s%d" % [MANA_SHORT.get(color_key, "?"), amount]
		pip.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
		pip.custom_minimum_size = Vector2(24, 18)
		pip.modulate = MANA_COLORS.get(color_key, Color.WHITE)
		cost_row.add_child(pip)

func _apply_art(card_id: String) -> void:
	if art_lookup.has(card_id) and art_lookup[card_id] is Texture2D:
		art_rect.texture = art_lookup[card_id]
	else:
		art_rect.texture = null

func _update_resource_badge() -> void:
	var prod := _format_mana_dict(card_instance.data.mana_production)
	if card_instance.zone == CardTypes.Zone.RESOURCE_ROW:
		var rem := card_instance.resource_turns_remaining
		resource_badge.text = "R:%d %s" % [rem, prod]
	elif card_instance.data.resourceful_turns > 0:
		resource_badge.text = "Res %d" % card_instance.data.resourceful_turns
	else:
		resource_badge.text = prod

func _update_rules_text(data: CardTypes.CardData) -> void:
	var lines: PackedStringArray = []
	if not data.keywords.is_empty():
		lines.append(", ".join(data.keywords))
	var trigger_ev: String = str(data.get_meta("trigger_event", ""))
	if trigger_ev != "":
		lines.append("Trig: " + trigger_ev)
	var effects: Array = data.get_meta("effects", [])
	for eff in effects:
		if typeof(eff) == TYPE_DICTIONARY:
			var op := str(eff.get("op", ""))
			var amt := int(eff.get("amount", 0))
			lines.append("%s %d" % [op, amt] if amt > 0 else op)
	rules_label.text = "\n".join(lines)

func _update_stats(data: CardTypes.CardData) -> void:
	var is_unit := data.card_type == CardTypes.CardType.UNIT
	stats_row.visible = is_unit
	if not is_unit:
		return
	var atk := card_instance.current_atk if card_instance.zone == CardTypes.Zone.BOARD else data.attack
	var hp := card_instance.current_hp if card_instance.zone == CardTypes.Zone.BOARD else data.max_hp
	atk_label.text = "ATK %d" % atk
	hp_label.text = "HP %d " % [hp]
	hp_label.modulate = Color(1.0, 0.45, 0.45) if hp <= 1 else Color.WHITE

func _update_status_overlay() -> void:
	if card_instance == null:
		status_overlay.visible = false
		return
	if card_instance.zone == CardTypes.Zone.BOARD and card_instance.data.card_type == CardTypes.CardType.UNIT:
		var exhausted := card_instance.summoned_this_turn or card_instance.has_acted_this_round
		status_overlay.visible = exhausted and not is_selectable
	else:
		status_overlay.visible = false

func _format_mana_dict(d: Dictionary) -> String:
	var parts: PackedStringArray = []
	for k in d.keys():
		var amt := int(d[k])
		if amt > 0:
			parts.append("%s%d" % [MANA_SHORT.get(k, "?"), amt])
	return " ".join(parts)

func _gui_input(event: InputEvent) -> void:
	if card_instance == null:
		return
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		if event.pressed:
			_home_position = position
			if enable_drag and card_instance.zone == CardTypes.Zone.HAND:
				_is_dragging = true
				_drag_offset = get_global_mouse_position() - global_position
				z_index = 100
				card_drag_started.emit(self, card_instance)
			card_clicked.emit(self, card_instance)
		elif _is_dragging:
			_is_dragging = false
			z_index = 0
			position = _home_position
			card_drag_dropped.emit(self, card_instance, get_global_mouse_position())

func _process(delta: float) -> void:
	if _is_dragging:
		global_position = get_global_mouse_position() - _drag_offset
		return

	if _hover_exit_timer > 0.0:
		_hover_exit_timer -= delta
		if _hover_exit_timer <= 0.0 and not _is_mouse_over_self():
			scale = _base_scale
			z_index = 0
			card_unhovered.emit(self, card_instance)

func _is_mouse_over_self() -> bool:
	if card_instance == null or not is_visible_in_tree():
		return false
	return get_global_rect().has_point(get_global_mouse_position())

func _on_mouse_entered() -> void:
	if card_instance == null or _is_dragging:
		return
	_hover_exit_timer = 0.0
	z_index = 50
	scale = _base_scale * hover_scale
	card_hovered.emit(self, card_instance)

func _on_mouse_exited() -> void:
	if card_instance == null or _is_dragging:
		return
	_hover_exit_timer = HOVER_EXIT_GRACE_SEC
