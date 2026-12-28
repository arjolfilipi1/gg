class_name CardTypes
extends RefCounted

enum ManaColor { EARTH, WIND, WATER, DARK, LIGHT, FIRE, COLORLESS }
enum CardType { UNIT, SPELL, TACTIC }
enum Zone { DECK, HAND, RESOURCE_ROW, SET_TACTIC, BOARD, GRAVEYARD, BANISHED }

class CardData extends RefCounted:
	var id: String
	var name: String
	var card_type: CardType
	var spell_speed: int = 1 # 1 = normal, 2 = fast/response, 3 = counter/tactic
	var trigger_event: String = ""
	# Dictionaries mapping ManaColor (int) -> amount (int)
	var mana_cost: Dictionary = {}
	var mana_production: Dictionary = {} # Supports up to 2+ types
	var trigger_params: Dictionary = {}
	# Unit stats
	var attack: int = 0
	var max_hp: int = 0
	var move_range: int = 0
	var attack_range: int = 0
	
	# Keywords
	var resourceful_turns: int = 0 # 0 = discarded at end of turn; >0 stays X turns
	var keywords: Array[String] = [] # e.g., ["haste", "ranged_pierce"]

class CardInstance extends RefCounted:
	var uid: int
	var data: CardData
	var owner_id: int # 0 = bottom player, 1 = top player
	var zone: Zone = Zone.DECK
	
	# Board state
	var grid_pos: Vector2i = Vector2i(-1, -1)
	var current_hp: int = 0
	var current_atk: int = 0
	var summoned_this_turn: bool = true
	var has_acted_this_round: bool = false
	
	# Resource Row state
	var resource_turns_remaining: int = 0
	var mana_produced_this_turn: bool = false
	
	func _init(p_uid: int, p_data: CardData, p_owner: int) -> void:
		uid = p_uid
		data = p_data
		owner_id = p_owner
		current_hp = p_data.max_hp
		current_atk = p_data.attack
