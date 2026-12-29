class_name CardActionPanel
extends PanelContainer

signal action_requested(action_id: String, card: CardTypes.CardInstance)
signal panel_hovered(active: bool)

@export var follow_offset: Vector2 = Vector2(12, -16)
@export var edge_padding: float = 12.0
@export var hide_grace_sec: float = 0.14

var current_card: CardTypes.CardInstance = null
var _hide_timer: float = 0.0
var _pointer_inside: bool = false

@onready var header_label: Label = $Margin/VBox/HeaderLabel
@onready var mana_button: Button = $Margin/VBox/ButtonsVBox/ManaButton
@onready var play_button: Button = $Margin/VBox/ButtonsVBox/PlayButton
@onready var set_tactic_button: Button = $Margin/VBox/ButtonsVBox/SetTacticButton

@onready var move_button: Button = $Margin/VBox/ButtonsVBox/MoveButton
@onready var attack_button: Button = $Margin/VBox/ButtonsVBox/AttackButton
@onready var direct_attack_button: Button = $Margin/VBox/ButtonsVBox/DirectAttackButton

func _ready() -> void:
	visible = false
	mouse_entered.connect(_on_mouse_entered)
	mouse_exited.connect(_on_mouse_exited)

	mana_button.pressed.connect(func() -> void: _emit_action("TO_MANA"))
	play_button.pressed.connect(func() -> void: _emit_action("PLAY"))
	set_tactic_button.pressed.connect(func() -> void: _emit_action("SET_TACTIC"))
	move_button.pressed.connect(func() -> void: _emit_action("MOVE"))
	attack_button.pressed.connect(func() -> void: _emit_action("ATTACK_UNIT"))
	direct_attack_button.pressed.connect(func() -> void: _emit_action("DIRECT_ATTACK"))

func _process(delta: float) -> void:
	if not visible:
		return
	if _pointer_inside:
		_hide_timer = 0.0
		return
	if _hide_timer > 0.0:
		_hide_timer -= delta
		if _hide_timer <= 0.0 and not get_global_rect().has_point(get_global_mouse_position()):
			hide_panel()

func show_for_card(
	card: CardTypes.CardInstance,
	anchor_global_rect: Rect2,
	options: Dictionary
) -> void:
	if card == null or card.data == null:
		hide_panel()
		return

	current_card = card
	_hide_timer = 0.0
	header_label.text = "%s (SS%d)" % [card.data.name, card.data.spell_speed]

	_configure_button(mana_button, options.get("can_mana", false), options.get("mana_enabled", false))
	_configure_button(play_button, options.get("can_play", false), options.get("play_enabled", false))
	_configure_button(set_tactic_button, options.get("can_set_tactic", false), options.get("set_tactic_enabled", false))
	_configure_button(move_button, options.get("can_move", false), options.get("move_enabled", false))
	_configure_button(attack_button, options.get("can_attack", false), options.get("attack_enabled", false))
	_configure_button(direct_attack_button, options.get("can_direct_attack", false), options.get("direct_attack_enabled", false))

	visible = true
	reset_size()
	_position_near_rect(anchor_global_rect)

func schedule_hide() -> void:
	if not visible:
		return
	_hide_timer = hide_grace_sec

func hide_panel() -> void:
	_hide_timer = 0.0
	_pointer_inside = false
	current_card = null
	visible = false
	panel_hovered.emit(false)

func is_pointer_over() -> bool:
	return visible and (_pointer_inside or get_global_rect().has_point(get_global_mouse_position()))

func _configure_button(btn: Button, show_btn: bool, enabled: bool) -> void:
	btn.visible = show_btn
	btn.disabled = not enabled

func _emit_action(action_id: String) -> void:
	if current_card == null:
		return
	var card := current_card
	hide_panel()
	action_requested.emit(action_id, card)

func _position_near_rect(anchor_rect: Rect2) -> void:
	var parent_control := get_parent() as Control
	var bounds := parent_control.get_global_rect() if parent_control != null else get_viewport_rect()
	var panel_size := get_combined_minimum_size()

	# Prefer right side of the card; flip left if it would clip off-screen
	var target_x := anchor_rect.end.x + follow_offset.x
	if target_x + panel_size.x > bounds.end.x - edge_padding:
		target_x = anchor_rect.position.x - panel_size.x - follow_offset.x

	var target_y := anchor_rect.position.y + follow_offset.y
	if target_y + panel_size.y > bounds.end.y - edge_padding:
		target_y = bounds.end.y - panel_size.y - edge_padding
	target_y = maxf(bounds.position.y + edge_padding, target_y)

	target_x = clampf(target_x, bounds.position.x + edge_padding, maxf(bounds.position.x + edge_padding, bounds.end.x - panel_size.x - edge_padding))
	global_position = Vector2(target_x, target_y)

func _on_mouse_entered() -> void:
	_pointer_inside = true
	_hide_timer = 0.0
	panel_hovered.emit(true)

func _on_mouse_exited() -> void:
	_pointer_inside = false
	_hide_timer = hide_grace_sec
	panel_hovered.emit(false)
