class_name CardDatabase
extends RefCounted

const COLOR_MAP := {
	"EARTH": CardTypes.ManaColor.EARTH,
	"WIND": CardTypes.ManaColor.WIND,
	"WATER": CardTypes.ManaColor.WATER,
	"DARK": CardTypes.ManaColor.DARK,
	"LIGHT": CardTypes.ManaColor.LIGHT,
	"FIRE": CardTypes.ManaColor.FIRE,
	"COLORLESS": CardTypes.ManaColor.COLORLESS
}

const TYPE_MAP := {
	"UNIT": CardTypes.CardType.UNIT,
	"SPELL": CardTypes.CardType.SPELL,
	"TACTIC": CardTypes.CardType.TACTIC
}

var _cards_by_id: Dictionary = {}

func load_from_file(path: String) -> bool:
	if not FileAccess.file_exists(path):
		push_error("CardDatabase: file not found at %s" % path)
		return false
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		push_error("CardDatabase: failed to open %s" % path)
		return false
	var parsed = JSON.parse_string(file.get_as_text())
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("cards"):
		push_error("CardDatabase: invalid JSON structure in %s" % path)
		return false
	return load_from_array(parsed["cards"])

func load_from_array(entries: Array) -> bool:
	_cards_by_id.clear()
	for entry in entries:
		if typeof(entry) != TYPE_DICTIONARY:
			continue
		var data := CardTypes.CardData.new()
		data.id = str(entry.get("id", ""))
		data.name = str(entry.get("name", data.id))
		data.card_type = TYPE_MAP.get(str(entry.get("type", "UNIT")).to_upper(), CardTypes.CardType.UNIT)
		data.spell_speed = int(entry.get("spell_speed", 1))
		data.mana_cost = _parse_mana_dict(entry.get("mana_cost", {}))
		data.mana_production = _parse_mana_dict(entry.get("mana_production", {}))
		data.attack = int(entry.get("attack", 0))
		data.set_meta("trigger_event", str(entry.get("trigger_event", "")))
		var params = entry.get("trigger_params", {})
		data.set_meta("trigger_params", params if typeof(params) == TYPE_DICTIONARY else {})
		data.max_hp = int(entry.get("max_hp", 0))
		data.move_range = int(entry.get("move_range", 0))
		data.attack_range = int(entry.get("attack_range", 0))
		data.resourceful_turns = int(entry.get("resourceful_turns", 0))
		
		var kw_list: Array[String] = []
		for kw in entry.get("keywords", []):
			kw_list.append(str(kw))
		data.keywords = kw_list
		
		# Store raw effect definitions for RuleEngine execution
		data.set_meta("effects", entry.get("effects", []))
		
		if data.id != "":
			_cards_by_id[data.id] = data
	return true

func get_card_data(id: String) -> CardTypes.CardData:
	return _cards_by_id.get(id, null)

func create_instance(id: String, owner_id: int, uid: int) -> CardTypes.CardInstance:
	var data := get_card_data(id)
	if data == null:
		push_error("CardDatabase: unknown card id '%s'" % id)
		return null
	return CardTypes.CardInstance.new(uid, data, owner_id)

static func _parse_mana_dict(raw: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key in raw.keys():
		var upper_key := str(key).to_upper()
		if COLOR_MAP.has(upper_key):
			var amount := int(raw[key])
			if amount > 0:
				out[COLOR_MAP[upper_key]] = amount
	return out
